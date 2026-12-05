import 'package:supabase_flutter/supabase_flutter.dart' as supa;

import '../core/api_exception.dart';

/// Wraps Supabase Auth directly for login/session — the FastAPI backend has
/// no `/auth/login` endpoint of its own (Step 8 gap, disclosed in the
/// README), so this is the "existing authentication/access mechanism"
/// referred to by the spec: Supabase Auth, which the project already uses
/// for the database (Step 2).
///
/// The access token is attached to every backend request (via
/// ApiClient.setAuthToken); the FastAPI backend verifies it with Supabase
/// Auth and scopes every report to the account that uploaded it.
class AuthService {
  AuthService({supa.SupabaseClient? client})
      : _client = client ?? supa.Supabase.instance.client;

  final supa.SupabaseClient _client;

  supa.Session? get currentSession => _client.auth.currentSession;

  Stream<supa.AuthState> get authStateChanges => _client.auth.onAuthStateChange;

  /// An access token that is valid *right now*, or null when nobody is
  /// logged in.
  ///
  /// `currentSession` is a plain synchronous getter: after a cold start it
  /// returns the session read from disk **even when its access token has
  /// already expired** (Supabase only refreshes it in the background, later).
  /// Attaching that token to the first API calls is what produced a bogus
  /// "not authorized" error on launch. This method closes that gap:
  ///
  ///  * token still valid (with Supabase's expiry safety margin) -> returned as-is;
  ///  * token expired / about to expire -> refreshed first. Concurrent callers
  ///    share ONE refresh (gotrue de-duplicates by refresh token), so a burst
  ///    of parallel requests can never spend the single-use refresh token twice;
  ///  * [rejectedToken] is the token the backend just answered 401 to. If the
  ///    session already holds a *different*, valid token (someone else
  ///    refreshed meanwhile) that one is returned without another refresh;
  ///    otherwise a refresh is forced even if the clock says it is valid
  ///    (revoked / clock skew).
  ///
  /// Failure modes are mapped, never swallowed:
  ///  * refresh token genuinely rejected -> [ApiErrorKind.unauthorized]
  ///    (gotrue has already cleared the stored session and emitted signedOut);
  ///  * offline / Supabase unreachable -> [ApiErrorKind.network]; the stored
  ///    session is deliberately kept so the user is NOT logged out for being
  ///    offline.
  Future<String?> validAccessToken({String? rejectedToken}) async {
    final session = _client.auth.currentSession;
    if (session == null) return null;

    final rejected = rejectedToken != null && rejectedToken == session.accessToken;
    if (!rejected && !session.isExpired) return session.accessToken;

    try {
      final response = await _client.auth.refreshSession();
      final fresh = response.session ?? _client.auth.currentSession;
      if (fresh == null) {
        throw const ApiException(
          kind: ApiErrorKind.unauthorized,
          message: 'Your session has expired. Please log in again.',
        );
      }
      return fresh.accessToken;
    } on ApiException {
      rethrow;
    } on supa.AuthRetryableFetchException {
      throw const ApiException(
        kind: ApiErrorKind.network,
        message: 'Could not reach the login service.',
      );
    } on supa.AuthException {
      throw const ApiException(
        kind: ApiErrorKind.unauthorized,
        message: 'Your session has expired. Please log in again.',
      );
    } catch (_) {
      throw const ApiException(
        kind: ApiErrorKind.network,
        message: 'Could not reach the login service.',
      );
    }
  }

  Future<supa.Session> signInWithPassword({
    required String email,
    required String password,
  }) async {
    try {
      final response = await _client.auth.signInWithPassword(
        email: email,
        password: password,
      );
      final session = response.session;
      if (session == null) {
        throw const ApiException(
          kind: ApiErrorKind.unauthorized,
          message: 'Invalid email or password.',
        );
      }
      return session;
    } on supa.AuthException catch (e) {
      throw ApiException(
        kind: ApiErrorKind.unauthorized,
        message: e.message.isNotEmpty ? e.message : 'Invalid email or password.',
      );
    } catch (e) {
      throw const ApiException(
        kind: ApiErrorKind.network,
        message: 'Could not reach the login service.',
      );
    }
  }

  Future<void> signOut() async {
    try {
      await _client.auth.signOut();
    } catch (_) {
      // The server call failed (offline / expired token) and Supabase keeps
      // the persisted session in that case — drop it locally so the user
      // isn't silently logged back in on next launch.
      await _client.auth.signOut(scope: supa.SignOutScope.local);
    }
  }
}
