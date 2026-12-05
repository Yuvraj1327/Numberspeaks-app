import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:numberspeaks_app/core/api_client.dart';
import 'package:numberspeaks_app/core/app_theme.dart';
import 'package:numberspeaks_app/main.dart';
import 'package:numberspeaks_app/repositories/auth_repository.dart';
import 'package:numberspeaks_app/repositories/report_repository.dart';
import 'package:numberspeaks_app/routing/app_router.dart';
import 'package:numberspeaks_app/screens/login_screen.dart';
import 'package:numberspeaks_app/screens/main_shell.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:provider/provider.dart';

/// The auth gate must not build anything authenticated — and so must not fire
/// a single API call — until the saved session has been restored/validated.

class _CountingBackend implements HttpClientAdapter {
  int requests = 0;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests++;
    return ResponseBody.fromString(jsonEncode(<String, dynamic>{}), 200, headers: {
      Headers.contentTypeHeader: ['application/json'],
    });
  }

  @override
  void close({bool force = false}) {}
}

class _GateAuth extends ChangeNotifier implements AuthRepository {
  _GateAuth({required this.isInitializing, required this.isLoggedIn});

  @override
  bool isInitializing;
  @override
  bool isLoggedIn;
  @override
  bool isLoading = false;
  @override
  String? lastError;
  @override
  String? get userEmail => 'admin@example.com';
  @override
  String? get userId => 'user-1';
  @override
  DateTime? get sessionExpiresAt => null;

  void finishInitializing({required bool loggedIn}) {
    isInitializing = false;
    isLoggedIn = loggedIn;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _CountingBackend backend;
  late ReportRepository repo;

  setUp(() {
    dotenv.testLoad(fileInput: 'SUPABASE_URL=http://supabase.test\nSUPABASE_ANON_KEY=anon');
    backend = _CountingBackend();
    final api = ApiClient(dio: Dio(BaseOptions(baseUrl: 'http://fake/api/v1'))..httpClientAdapter = backend);
    repo = ReportRepository(
      reportsApi: ReportsApiService(api),
      bonusApi: BonusApiService(api),
      referralsApi: ReferralsApiService(api),
      usersApi: UsersApiService(api),
      settingsApi: SettingsApiService(api),
      whatsappApi: WhatsAppApiService(api),
    );
  });

  Widget app(_GateAuth auth) => MultiProvider(
        providers: [
          ChangeNotifierProvider<ReportRepository>.value(value: repo),
          ChangeNotifierProvider<AuthRepository>.value(value: auth),
        ],
        child: MaterialApp(theme: AppTheme.light, onGenerateRoute: AppRouter.onGenerateRoute, home: const AuthGate()),
      );

  testWidgets('shows a loading screen — not an error, not the dashboard — while auth initialises', (tester) async {
    final auth = _GateAuth(isInitializing: true, isLoggedIn: true);
    await tester.pumpWidget(app(auth));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byKey(const Key('auth-loading')), findsOneWidget);
    expect(find.byType(MainShell), findsNothing);
    expect(find.byType(LoginScreen), findsNothing);
    expect(find.textContaining('not authorized'), findsNothing);
    expect(backend.requests, 0, reason: 'no API call may run before auth is ready');
  });

  testWidgets('valid session: loading -> dashboard, and only then do API calls start', (tester) async {
    final auth = _GateAuth(isInitializing: true, isLoggedIn: true);
    await tester.pumpWidget(app(auth));
    await tester.pump(const Duration(milliseconds: 300));
    expect(backend.requests, 0);

    auth.finishInitializing(loggedIn: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byKey(const Key('auth-loading')), findsNothing);
    expect(find.byType(MainShell), findsOneWidget);
    expect(backend.requests, greaterThan(0));
  });

  testWidgets('no / genuinely expired session: loading -> login, never touches the API', (tester) async {
    final auth = _GateAuth(isInitializing: true, isLoggedIn: false);
    await tester.pumpWidget(app(auth));
    await tester.pump(const Duration(milliseconds: 300));

    auth.finishInitializing(loggedIn: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(MainShell), findsNothing);
    expect(backend.requests, 0);
  });
}
