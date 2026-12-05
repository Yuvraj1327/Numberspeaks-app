import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/testing.dart' as http_testing;
import 'package:numberspeaks_app/core/api_client.dart';
import 'package:numberspeaks_app/core/api_exception.dart';
import 'package:numberspeaks_app/repositories/auth_repository.dart';
import 'package:numberspeaks_app/services/auth_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as supa;

/// Startup / refresh / retry behaviour of authentication.
///
/// The root cause being guarded here: after a cold start Supabase restores
/// the saved session from disk with `currentSession`, even when its access
/// token has already expired. The app copied that stale token into the Dio
/// headers once, so the very first API calls got a 401 ("You are not
/// authorized…") and only "Try Again" — by which time Supabase had refreshed
/// the token in the background — worked.

// --- Fake FastAPI backend --------------------------------------------------

String _name(String token) {
  final parts = token.split('.');
  if (parts.length != 3) return token; // plain test tokens used by ApiClient-only tests
  final payload = utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
  return (jsonDecode(payload) as Map)['sub'] as String;
}

/// Accepts only tokens in [valid]; everything else is a 401, exactly like the
/// real backend does after Supabase rejects the token.
class _Backend implements HttpClientAdapter {
  _Backend(this.valid);
  final Set<String> valid;
  final List<String?> seenTokens = [];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final raw = options.headers['Authorization'] as String?;
    // Readable name of the token (JWT `sub`) so tests can assert on it.
    final auth = raw == null ? null : 'Bearer ${_name(raw.replaceFirst('Bearer ', ''))}';
    seenTokens.add(auth);
    // FormData bodies must be consumed like a real adapter would.
    if (requestStream != null) await requestStream.drain<void>();
    final ok = auth != null && valid.contains(auth.replaceFirst('Bearer ', ''));
    final body = ok ? {'ok': true} : {'detail': 'Your session is invalid or has expired. Please log in again.'};
    return ResponseBody.fromString(jsonEncode(body), ok ? 200 : 401, headers: {
      Headers.contentTypeHeader: ['application/json'],
    });
  }

  @override
  void close({bool force = false}) {}
}

ApiClient _client(_Backend backend) =>
    ApiClient(dio: Dio(BaseOptions(baseUrl: 'http://fake/api/v1'))..httpClientAdapter = backend);

// --- Fake Supabase Auth server (real gotrue client on a mock transport) ----

int _nowSecs() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

/// gotrue derives a session's expiry from the access token's own `exp` claim
/// (as real Supabase tokens are JWTs), so the fake tokens must be JWT-shaped.
/// The readable name goes in `sub` and is what [_name] pulls back out.
String _jwt(String name, int expiresInSecs) {
  String enc(Map<String, dynamic> m) => base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc({'sub': name, 'exp': _nowSecs() + expiresInSecs})}.sig';
}

Map<String, dynamic> _sessionJson(String access, String refresh, {required int expiresInSecs}) => {
      'access_token': _jwt(access, expiresInSecs),
      'refresh_token': refresh,
      'token_type': 'bearer',
      'expires_in': 3600,
            'user': {
        'id': 'user-1',
        'aud': 'authenticated',
        'email': 'admin@example.com',
        'app_metadata': <String, dynamic>{},
        'user_metadata': <String, dynamic>{},
        'created_at': '2026-01-01T00:00:00Z',
      },
    };

enum _RefreshMode { ok, rejected, offline }

class _SupabaseHarness {
  _SupabaseHarness({this.refreshMode = _RefreshMode.ok});
  _RefreshMode refreshMode;
  int refreshCalls = 0;
  final List<String> refreshTokensUsed = [];
  int _n = 0;

  late final supa.SupabaseClient client = supa.SupabaseClient(
    'http://supabase.test',
    'anon-key',
    httpClient: http_testing.MockClient((request) async {
      if (request.url.path.endsWith('/auth/v1/token')) {
        refreshCalls++;
        final sent = (jsonDecode(request.body) as Map)['refresh_token'] as String;
        refreshTokensUsed.add(sent);
        switch (refreshMode) {
          case _RefreshMode.offline:
            throw http.ClientException('no network');
          case _RefreshMode.rejected:
            return http.Response(
              jsonEncode({'code': 'refresh_token_not_found', 'error_code': 'refresh_token_not_found', 'msg': 'Invalid Refresh Token'}),
              400,
              headers: {'content-type': 'application/json'},
            );
          case _RefreshMode.ok:
            await Future<void>.delayed(const Duration(milliseconds: 20));
            _n++;
            return http.Response(
              jsonEncode(_sessionJson('fresh-$_n', 'refresh-$_n', expiresInSecs: 3600)),
              200,
              headers: {'content-type': 'application/json'},
            );
        }
      }
      return http.Response('{}', 200, headers: {'content-type': 'application/json'});
    }),
    authOptions: const supa.AuthClientOptions(autoRefreshToken: false),
  );

  /// Puts a "saved session" in the client, as a cold start does.
  Future<void> restore(String access, {required int expiresInSecs}) async {
    await client.auth.setInitialSession(jsonEncode(_sessionJson(access, 'refresh-0', expiresInSecs: expiresInSecs)));
  }

  AuthService get service => AuthService(client: client);
}

void main() {
  group('ApiClient auth interceptor', () {
    test('attaches the LATEST token on every request, not the one from login', () async {
      final backend = _Backend({'t1', 't2'});
      final api = _client(backend);
      var current = 't1';
      api.configureAuth(provider: ({String? rejectedToken}) async => current);

      await api.get('/reports');
      current = 't2'; // Supabase rotated it
      await api.get('/reports');

      expect(backend.seenTokens, ['Bearer t1', 'Bearer t2']);
    });

    test('a 401 refreshes the token once and replays the request once', () async {
      final backend = _Backend({'fresh'});
      final api = _client(backend);
      final rejected = <String?>[];
      var expired = 0;
      api.configureAuth(
        provider: ({String? rejectedToken}) async {
          rejected.add(rejectedToken);
          return rejectedToken == null ? 'stale' : 'fresh';
        },
        onSessionExpired: () => expired++,
      );

      final result = await api.get('/dashboard');

      expect(result, {'ok': true});
      expect(backend.seenTokens, ['Bearer stale', 'Bearer fresh']);
      expect(rejected, contains('stale'));
      expect(expired, 0, reason: 'a recoverable 401 must not log the user out');
    });

    test('a 401 that persists after refresh is reported once and ends the session', () async {
      final backend = _Backend({}); // refuses every token
      final api = _client(backend);
      var expired = 0;
      api.configureAuth(
        provider: ({String? rejectedToken}) async => rejectedToken == null ? 'a' : 'b',
        onSessionExpired: () => expired++,
      );

      await expectLater(
        api.get('/dashboard'),
        throwsA(isA<ApiException>().having((e) => e.kind, 'kind', ApiErrorKind.unauthorized)),
      );

      expect(backend.seenTokens.length, 2, reason: 'exactly one retry, no loop');
      expect(expired, greaterThanOrEqualTo(1));
    });

    test('refresh token rejected -> session expired, request not sent', () async {
      final backend = _Backend({'x'});
      final api = _client(backend);
      var expired = 0;
      api.configureAuth(
        provider: ({String? rejectedToken}) async =>
            throw const ApiException(kind: ApiErrorKind.unauthorized, message: 'expired'),
        onSessionExpired: () => expired++,
      );

      await expectLater(
        api.get('/dashboard'),
        throwsA(isA<ApiException>().having((e) => e.kind, 'kind', ApiErrorKind.unauthorized)),
      );
      expect(backend.seenTokens, isEmpty);
      expect(expired, 1);
    });

    test('offline during refresh is a network error and does NOT log out', () async {
      final backend = _Backend({'x'});
      final api = _client(backend);
      var expired = 0;
      api.configureAuth(
        provider: ({String? rejectedToken}) async =>
            throw const ApiException(kind: ApiErrorKind.network, message: 'offline'),
        onSessionExpired: () => expired++,
      );

      await expectLater(
        api.get('/dashboard'),
        throwsA(isA<ApiException>().having((e) => e.kind, 'kind', ApiErrorKind.network)),
      );
      expect(expired, 0);
    });

    test('a 401 followed by an offline refresh surfaces a network error, not a logout', () async {
      final backend = _Backend({});
      final api = _client(backend);
      var expired = 0;
      api.configureAuth(
        provider: ({String? rejectedToken}) async {
          if (rejectedToken != null) throw const ApiException(kind: ApiErrorKind.network, message: 'offline');
          return 'stale';
        },
        onSessionExpired: () => expired++,
      );

      await expectLater(
        api.get('/dashboard'),
        throwsA(isA<ApiException>().having((e) => e.kind, 'kind', ApiErrorKind.network)),
      );
      expect(expired, 0);
    });

    test('a multipart upload can be replayed after a 401', () async {
      final backend = _Backend({'fresh'});
      final api = _client(backend);
      api.configureAuth(provider: ({String? rejectedToken}) async => rejectedToken == null ? 'stale' : 'fresh');

      final result = await api.uploadPdf('/reports/upload', fileBytes: [1, 2, 3], fileName: 'a.pdf');

      expect(result, {'ok': true});
      expect(backend.seenTokens, ['Bearer stale', 'Bearer fresh']);
    });

    test('logged out (no token) sends no Authorization header and does not retry', () async {
      final backend = _Backend({});
      final api = _client(backend);
      api.configureAuth(provider: ({String? rejectedToken}) async => null);

      await expectLater(api.get('/x'), throwsA(isA<ApiException>()));
      expect(backend.seenTokens, [null]);
    });
  });

  group('AuthService.validAccessToken (real gotrue, mock Supabase server)', () {
    test('a valid token is returned without any network call', () async {
      final h = _SupabaseHarness();
      await h.restore('saved', expiresInSecs: 3000);

      expect(_name((await h.service.validAccessToken())!), 'saved');
      expect(h.refreshCalls, 0);
    });

    test('no session -> null', () async {
      final h = _SupabaseHarness();
      expect(await h.service.validAccessToken(), isNull);
    });

    test('an EXPIRED saved token is refreshed before it is handed out (the startup bug)', () async {
      final h = _SupabaseHarness();
      await h.restore('expired-on-disk', expiresInSecs: -600);

      // This is what the old code attached to the first request:
      expect(_name(h.client.auth.currentSession!.accessToken), 'expired-on-disk');
      expect(h.client.auth.currentSession!.isExpired, isTrue);

      expect(_name((await h.service.validAccessToken())!), 'fresh-1');
      expect(_name(h.client.auth.currentSession!.accessToken), 'fresh-1');
    });

    test('a token about to expire (inside the safety margin) is refreshed too', () async {
      final h = _SupabaseHarness();
      await h.restore('almost', expiresInSecs: 5);
      expect(_name((await h.service.validAccessToken())!), 'fresh-1');
    });

    test('many concurrent callers share ONE refresh (single-use refresh token is not spent twice)', () async {
      final h = _SupabaseHarness();
      await h.restore('expired-on-disk', expiresInSecs: -600);

      final tokens = await Future.wait(List.generate(8, (_) => h.service.validAccessToken()));

      expect(tokens.map((t) => _name(t!)).toSet(), {'fresh-1'});
      expect(h.refreshCalls, 1);
    });

    test('rejected token is force-refreshed even though it looks valid', () async {
      final h = _SupabaseHarness();
      await h.restore('revoked', expiresInSecs: 3000);

      expect(_name((await h.service.validAccessToken(rejectedToken: h.client.auth.currentSession!.accessToken))!), 'fresh-1');
      expect(h.refreshCalls, 1);
    });

    test('a 401 for an OLD token reuses the already-refreshed one instead of refreshing again', () async {
      final h = _SupabaseHarness();
      await h.restore('expired-on-disk', expiresInSecs: -600);
      final oldToken = h.client.auth.currentSession!.accessToken;
      await h.service.validAccessToken(); // someone else refreshed -> fresh-1

      expect(_name((await h.service.validAccessToken(rejectedToken: oldToken))!), 'fresh-1');
      expect(h.refreshCalls, 1);
    });

    test('refresh token rejected -> unauthorized, and the saved session is cleared', () async {
      final h = _SupabaseHarness(refreshMode: _RefreshMode.rejected);
      await h.restore('expired-on-disk', expiresInSecs: -600);

      await expectLater(
        h.service.validAccessToken(),
        throwsA(isA<ApiException>().having((e) => e.kind, 'kind', ApiErrorKind.unauthorized)),
      );
      expect(h.client.auth.currentSession, isNull);
    });

    test('offline -> network error, and the saved session is KEPT', () async {
      final h = _SupabaseHarness(refreshMode: _RefreshMode.offline);
      await h.restore('expired-on-disk', expiresInSecs: -600);

      await expectLater(
        h.service.validAccessToken(),
        throwsA(isA<ApiException>().having((e) => e.kind, 'kind', ApiErrorKind.network)),
      );
      expect(h.client.auth.currentSession, isNotNull);
    });
  });

  group('AuthRepository startup, expiry and logout flows', () {
    Future<AuthRepository> boot(_SupabaseHarness h, ApiClient api) async {
      final repo = AuthRepository(authService: h.service, apiClient: api);
      // initialize() resolves on its own; wait for it.
      final done = Completer<void>();
      void listener() {
        if (!repo.isInitializing && !done.isCompleted) done.complete();
      }

      repo.addListener(listener);
      listener();
      await done.future;
      repo.removeListener(listener);
      return repo;
    }

    test('fresh launch, no saved session -> Login, no network call', () async {
      final h = _SupabaseHarness();
      final repo = await boot(h, _client(_Backend({})));
      expect(repo.isLoggedIn, isFalse);
      expect(h.refreshCalls, 0);
      repo.dispose();
    });

    test('force-close + reopen with a still-valid session -> straight in, session preserved', () async {
      final h = _SupabaseHarness();
      await h.restore('saved', expiresInSecs: 3000);
      final backend = _Backend({'saved'});
      final api = _client(backend);
      final repo = await boot(h, api);

      expect(repo.isLoggedIn, isTrue);
      expect(repo.userEmail, 'admin@example.com');
      expect(h.refreshCalls, 0);

      await api.get('/dashboard');
      expect(backend.seenTokens, ['Bearer saved']);
      repo.dispose();
    });

    test('reopen with an EXPIRED token -> refreshed during loading; first API call succeeds (no false 401)', () async {
      final h = _SupabaseHarness();
      await h.restore('expired-on-disk', expiresInSecs: -600);
      final backend = _Backend({'fresh-1'}); // the old token would be a 401
      final api = _client(backend);
      final repo = await boot(h, api);

      expect(repo.isLoggedIn, isTrue);
      await api.get('/dashboard');
      await api.get('/reports');

      expect(backend.seenTokens, ['Bearer fresh-1', 'Bearer fresh-1']);
      expect(backend.seenTokens, isNot(contains('Bearer expired-on-disk')));
      expect(h.refreshCalls, 1);
      repo.dispose();
    });

    test('reopen with an expired session whose refresh token is dead -> Login', () async {
      final h = _SupabaseHarness(refreshMode: _RefreshMode.rejected);
      await h.restore('expired-on-disk', expiresInSecs: -600);
      var lost = 0;
      final api = _client(_Backend({}));
      final repo = AuthRepository(authService: h.service, apiClient: api)..onSessionLost = () => lost++;
      await _waitInitialised(repo);

      expect(repo.isLoggedIn, isFalse);
      expect(lost, 0, reason: 'startup shows Login directly; no redirect/snackbar needed');
      repo.dispose();
    });

    test('reopen while offline -> the saved session is NOT discarded', () async {
      final h = _SupabaseHarness(refreshMode: _RefreshMode.offline);
      await h.restore('expired-on-disk', expiresInSecs: -600);
      final repo = AuthRepository(authService: h.service, apiClient: _client(_Backend({})));
      await _waitInitialised(repo);

      expect(repo.isLoggedIn, isTrue);
      repo.dispose();
    });

    test('token expires while the app is open -> next request silently refreshes, user stays in', () async {
      final h = _SupabaseHarness();
      await h.restore('saved', expiresInSecs: 3000);
      final backend = _Backend({'saved', 'fresh-1'});
      final api = _client(backend);
      final repo = await boot(h, api);
      await api.get('/dashboard');

      // Time passes: the stored session's token is now expired.
      await h.client.auth.setInitialSession(jsonEncode(_sessionJson('saved', 'refresh-0', expiresInSecs: -1)));
      await api.get('/reports');

      expect(backend.seenTokens, ['Bearer saved', 'Bearer fresh-1']);
      expect(repo.isLoggedIn, isTrue);
      repo.dispose();
    });

    test('server revokes the session -> 401 twice -> logged out and onSessionLost fires once', () async {
      final h = _SupabaseHarness();
      await h.restore('saved', expiresInSecs: 3000);
      final backend = _Backend({}); // backend now refuses everything
      final api = _client(backend);
      var lost = 0;
      final repo = AuthRepository(authService: h.service, apiClient: api)..onSessionLost = () => lost++;
      await _waitInitialised(repo);

      await expectLater(api.get('/dashboard'), throwsA(isA<ApiException>()));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(repo.isLoggedIn, isFalse);
      expect(lost, 1);
      repo.dispose();
    });

    test('refresh token revoked while open -> logged out and onSessionLost fires once', () async {
      final h = _SupabaseHarness();
      await h.restore('saved', expiresInSecs: 3000);
      final api = _client(_Backend({'saved'}));
      var lost = 0;
      final repo = AuthRepository(authService: h.service, apiClient: api)..onSessionLost = () => lost++;
      await _waitInitialised(repo);

      h.refreshMode = _RefreshMode.rejected;
      await h.client.auth.setInitialSession(jsonEncode(_sessionJson('saved', 'refresh-0', expiresInSecs: -1)));
      await expectLater(api.get('/dashboard'), throwsA(isA<ApiException>()));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(repo.isLoggedIn, isFalse);
      expect(lost, 1);
      repo.dispose();
    });

    test('user logout -> logged out, no "session expired" redirect, and no token is sent afterwards', () async {
      final h = _SupabaseHarness();
      await h.restore('saved', expiresInSecs: 3000);
      final backend = _Backend({'saved'});
      final api = _client(backend);
      var lost = 0;
      final repo = AuthRepository(authService: h.service, apiClient: api)..onSessionLost = () => lost++;
      await _waitInitialised(repo);

      await repo.logout();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(repo.isLoggedIn, isFalse);
      expect(lost, 0);
      await expectLater(api.get('/dashboard'), throwsA(isA<ApiException>()));
      expect(backend.seenTokens.last, isNull);
      repo.dispose();
    });
  });
}

Future<void> _waitInitialised(AuthRepository repo) async {
  final done = Completer<void>();
  void listener() {
    if (!repo.isInitializing && !done.isCompleted) done.complete();
  }

  repo.addListener(listener);
  listener();
  await done.future;
  repo.removeListener(listener);
}
