import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as supa;

import 'core/api_client.dart';
import 'core/app_config.dart';
import 'core/app_theme.dart';
import 'repositories/auth_repository.dart';
import 'repositories/report_repository.dart';
import 'routing/app_router.dart';
import 'routing/app_routes.dart';
import 'screens/login_screen.dart';
import 'screens/main_shell.dart';
import 'services/auth_service.dart';
import 'services/bonus_api_service.dart';
import 'services/referrals_api_service.dart';
import 'services/reports_api_service.dart';
import 'services/settings_api_service.dart';
import 'services/users_api_service.dart';
import 'services/whatsapp_api_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    // Requires a real .env next to pubspec.yaml — copy it from
    // .env.example first (see README). If it's missing, the app still
    // starts and shows the "Missing configuration" screen below, instead
    // of crashing on launch.
    await dotenv.load(fileName: '.env');
  } catch (_) {
    // No .env present — AppConfig's getters fall back to empty/default
    // values, which _ConfigurationMissingScreen below handles cleanly.
  }

  if (AppConfig.isSupabaseConfigured) {
    await supa.Supabase.initialize(
      url: AppConfig.supabaseUrl,
      publishableKey: AppConfig.supabaseAnonKey,
    );
  }

  runApp(const NumberspeaksApp());
}

class NumberspeaksApp extends StatefulWidget {
  const NumberspeaksApp({super.key});

  @override
  State<NumberspeaksApp> createState() => _NumberspeaksAppState();
}

class _NumberspeaksAppState extends State<NumberspeaksApp> {
  // Created once — a rebuild of this widget must never swap the client that
  // the repositories (and the auth interceptor) were wired to.
  final ApiClient _apiClient = ApiClient();
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  final GlobalKey<ScaffoldMessengerState> _messengerKey = GlobalKey<ScaffoldMessengerState>();

  /// The session ended on its own (refresh token rejected or revoked): the
  /// admin is on some pushed screen, not on the auth gate, so send them to
  /// Login explicitly and say why.
  void _onSessionLost() {
    _navigatorKey.currentState?.pushNamedAndRemoveUntil(AppRoutes.login, (route) => false);
    _messengerKey.currentState
      ?..clearSnackBars()
      ..showSnackBar(const SnackBar(content: Text('Your session has expired. Please log in again.')));
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<ApiClient>.value(value: _apiClient),
        ChangeNotifierProvider<AuthRepository>(
          create: (_) => AuthRepository(
            authService: AuthService(),
            apiClient: _apiClient,
          )..onSessionLost = _onSessionLost,
        ),
        ChangeNotifierProvider<ReportRepository>(
          create: (_) => ReportRepository(
            reportsApi: ReportsApiService(_apiClient),
            bonusApi: BonusApiService(_apiClient),
            referralsApi: ReferralsApiService(_apiClient),
            usersApi: UsersApiService(_apiClient),
            settingsApi: SettingsApiService(_apiClient),
            whatsappApi: WhatsAppApiService(_apiClient),
          ),
        ),
      ],
      child: MaterialApp(
        title: 'Numberspeaks',
        debugShowCheckedModeBanner: false,
        navigatorKey: _navigatorKey,
        scaffoldMessengerKey: _messengerKey,
        theme: AppTheme.light,
        onGenerateRoute: AppRouter.onGenerateRoute,
        home: const AuthGate(),
      ),
    );
  }
}

/// Decides the first screen: a loading screen while the saved session is
/// being restored and validated, then the Dashboard (valid session) or
/// Login (none / genuinely expired). Nothing authenticated is built — and so
/// no API call is made — until that check has finished.
class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) {
    if (!AppConfig.isSupabaseConfigured) {
      return const _ConfigurationMissingScreen();
    }

    final auth = context.watch<AuthRepository>();
    if (auth.isInitializing) return const AuthLoadingScreen();
    return auth.isLoggedIn ? const MainShell() : const LoginScreen();
  }
}

/// Shown while the saved session is restored / refreshed on launch.
class AuthLoadingScreen extends StatelessWidget {
  const AuthLoadingScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(key: Key('auth-loading')),
            SizedBox(height: AppSpacing.md),
            Text('Signing you in…'),
          ],
        ),
      ),
    );
  }
}

/// Shown instead of crashing when SUPABASE_URL / SUPABASE_ANON_KEY were not
/// supplied via --dart-define — see README "Running the app".
class _ConfigurationMissingScreen extends StatelessWidget {
  const _ConfigurationMissingScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.settings_outlined, size: 48, color: AppTheme.warning),
              const SizedBox(height: AppSpacing.md),
              Text(
                'Missing configuration',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: AppSpacing.sm),
              const Text(
                'SUPABASE_URL and SUPABASE_ANON_KEY must be provided via --dart-define '
                'when running or building this app. See the README.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
