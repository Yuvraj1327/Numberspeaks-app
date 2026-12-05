import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as supa;

import '../core/api_client.dart';
import '../core/api_exception.dart';
import '../services/auth_service.dart';

/// Holds the app's current auth/session state and keeps [ApiClient] in sync
/// with it. Screens/routing read [isLoggedIn] instead of talking to
/// Supabase or the API client directly.
class AuthRepository extends ChangeNotifier {
  AuthRepository({required AuthService authService, required ApiClient apiClient})
      : _authService = authService,
        _apiClient = apiClient {
    // Every API request asks AuthService for a token that is valid at that
    // moment (refreshing an expired one) and replays once after a 401 — see
    // ApiClient.configureAuth. Nothing is copied into headers by hand.
    _apiClient.configureAuth(
      provider: _authService.validAccessToken,
      onSessionExpired: _handleSessionExpired,
    );
    _session = _authService.currentSession;
    _authStateSubscription = _authService.authStateChanges.listen(
      (state) {
        final hadSession = _session != null;
        _session = state.session;
        // Supabase ended the session by itself (refresh token rejected /
        // revoked). Our own logout and drop paths clear [_session] first, so
        // they never reach this branch.
        if (hadSession && _session == null && !isInitializing) _announceSessionLost();
        notifyListeners();
      },
      // gotrue reports a failed background refresh (e.g. offline) as a
      // stream error. Not fatal — the session is kept and retried on the
      // next request — and must not become an unhandled zone error.
      onError: (Object _) {},
    );
    initialize();
  }

  final AuthService _authService;
  final ApiClient _apiClient;
  late final StreamSubscription<supa.AuthState> _authStateSubscription;

  supa.Session? _session;
  bool isLoading = false;
  String? lastError;

  /// True from app start until the restored session (if any) has been
  /// checked and, if its access token had expired, refreshed. The auth gate
  /// shows a loading screen meanwhile, so no screen fires API calls with a
  /// stale token and no false "not authorized" error is ever shown.
  bool isInitializing = true;

  /// Called when a logged-in user's session ended without them asking for it
  /// (refresh token rejected / revoked). The app uses it to return to Login.
  VoidCallback? onSessionLost;

  /// Restores the saved session and makes sure its access token is usable.
  ///
  ///  * no saved session            -> Login;
  ///  * token valid                 -> straight to the app, session kept;
  ///  * token expired, refresh OK   -> straight to the app with the new token;
  ///  * refresh token rejected      -> session cleared, Login (genuinely over);
  ///  * offline during the check    -> session KEPT (being offline is not a
  ///    logout); requests refresh it again once the network is back.
  Future<void> initialize() async {
    try {
      if (_authService.currentSession != null) {
        // Supabase retries a refresh for several seconds when offline; don't
        // hold the loading screen for the whole of it. On timeout the saved
        // session is kept and the in-flight refresh is simply awaited again
        // by the first request.
        await _authService.validAccessToken().timeout(const Duration(seconds: 8));
      }
    } on ApiException catch (e) {
      if (e.kind == ApiErrorKind.unauthorized) {
        await _dropSession();
      }
    } catch (_) {
      // Unexpected: keep the saved session; the first request re-validates.
    } finally {
      _session = _authService.currentSession;
      isInitializing = false;
      notifyListeners();
    }
  }

  Future<void> _dropSession() async {
    _session = null; // first, so the auth-state listener doesn't announce it again
    try {
      await _authService.signOut();
    } catch (_) {}
  }

  void _handleSessionExpired() {
    if (_session == null || isInitializing) return;
    // gotrue clears the stored session itself when the refresh token is
    // rejected; if the backend refused a fresh token instead, clear it here.
    _announceSessionLost();
    notifyListeners();
    _dropSession();
  }

  void _announceSessionLost() {
    onSessionLost?.call();
  }

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _authStateSubscription.cancel();
    super.dispose();
  }

  bool get isLoggedIn => _session != null;
  String? get userEmail => _session?.user.email;

  /// The Supabase Auth user id for the current session — real session
  /// data, shown on the Account tab alongside the email. Null when logged
  /// out, same as [userEmail].
  String? get userId => _session?.user.id;

  /// When the current session's access token expires, if known — shown on
  /// the Account tab as basic session info. Supabase issues this as a Unix
  /// timestamp (seconds); null if there is no session or it didn't supply
  /// an expiry.
  DateTime? get sessionExpiresAt {
    final expiresAt = _session?.expiresAt;
    if (expiresAt == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000);
  }

  Future<bool> login({required String email, required String password}) async {
    isLoading = true;
    lastError = null;
    notifyListeners();

    try {
      final session = await _authService.signInWithPassword(email: email, password: password);
      _session = session;
      return true;
    } catch (e) {
      lastError = e.toString();
      return false;
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  Future<void> logout() async {
    _session = null; // first, so the auth-state listener doesn't treat it as a lost session
    try {
      await _authService.signOut();
    } catch (_) {
      // Server-side sign-out can fail (offline, expired token). The user
      // still asked to log out, so clear the local session regardless.
    }
    _apiClient.setAuthToken(null);
    notifyListeners();
  }
}
