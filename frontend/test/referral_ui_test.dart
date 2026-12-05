import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:numberspeaks_app/core/api_client.dart';
import 'package:numberspeaks_app/core/app_theme.dart';
import 'package:numberspeaks_app/repositories/auth_repository.dart';
import 'package:numberspeaks_app/repositories/report_repository.dart';
import 'package:numberspeaks_app/routing/app_router.dart';
import 'package:numberspeaks_app/screens/main_shell.dart';
import 'package:numberspeaks_app/screens/report_processing_screen.dart';
import 'package:numberspeaks_app/screens/referrals_screen.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:numberspeaks_app/widgets/app_bottom_nav.dart';
import 'package:provider/provider.dart';

/// Referral bonus UI, driven by the REAL JSON the backend returned for the complete PDFs with
/// 05BASU999 referred by SYN030USER (`fixtures/referral_weeks.json`): the referrer earns 10% of the
/// referred user's WEEKLY loss (5,500 -> +550, 18,000 -> +1,800), never of the lifetime total.
class _FakeAuth extends ChangeNotifier implements AuthRepository {
  @override
  bool isLoading = false;
  @override
  String? lastError;
  @override
  bool get isLoggedIn => true;
  @override
  String? get userEmail => 'test@gmail.com';
  @override
  String? get userId => '211f3d10-bbcf-4e52-be0d-c3d86fbfe7ec';
  @override
  DateTime? get sessionExpiresAt => DateTime(2026, 12, 4, 17, 3);
  @override
  Future<bool> login({required String email, required String password}) async => true;
  @override
  Future<void> logout() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}




final Map<String, dynamic> _fx = jsonDecode(File('test/fixtures/referral_weeks.json').readAsStringSync());
Map<String, dynamic> _boss(String wk) => Map<String, dynamic>.from(_fx['boss'][wk] as Map);
Map<String, dynamic> _referred(String wk) => Map<String, dynamic>.from(_fx['referred'][wk] as Map);
final List<String> _posts = [];
final Map<String, Map<String, dynamic>> _bodies = {};

class _Backend implements HttpClientAdapter {
  dynamic _body(RequestOptions o) {
    final p = o.path;
    if (o.method != 'GET') {
      _posts.add('${o.method} $p');
      _bodies['${o.method} $p'] = o.data is Map ? Map<String, dynamic>.from(o.data as Map) : {};
    }
    final blocked = _fx['blocked_report_id'] as String;
    if (p.endsWith('/reports/$blocked/validate')) {
      return {'report_id': blocked, 'status': 'validated', 'total_input_records': 2, 'valid_count': 2, 'invalid_count': 0, 'valid_records': [], 'invalid_records': []};
    }
    if (p.endsWith('/reports/$blocked/calculation-preview')) return _fx['blocked_preview'];
    for (final wk in ['13', '14', '15']) {
      final rid = _boss(wk)['report_id'];
      if (p.endsWith('/reports/$rid/results')) return [_boss(wk), _referred(wk)];
      if (p.endsWith('/reports/$rid/results/${_boss(wk)['user_id']}')) return _boss(wk);
      if (p.endsWith('/reports/$rid/referrals') && o.method == 'GET') return _fx['entries'][wk];
    }
    if (p.endsWith('/history')) return _fx['history'];
    if (p.endsWith('/weeks')) return _fx['weeks'];
    if (RegExp(r'/users/[^/]+$').hasMatch(p)) return _fx['profile'];
    if (p.endsWith('/referrals') || p.endsWith('/users')) return {};
    if (p.endsWith('/settings')) return {'personal_rate': 0.03, 'referral_rate': 0.1};
    final reports = [for (final r in _fx['reports'] as List) r];
    if (RegExp(r'/reports/[^/]+$').hasMatch(p)) {
      return reports.firstWhere((r) => p.endsWith('/${r['report_id']}'), orElse: () => reports.first);
    }
    if (p.endsWith('/reports')) return reports;
    return {};
  }

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async =>
      ResponseBody.fromString(jsonEncode(_body(o)), 200, headers: {
        Headers.contentTypeHeader: ['application/json']
      });

  @override
  void close({bool force = false}) {}
}

void main() {
  late ReportRepository repo;
  late String r15;

  setUp(() {
    _posts.clear();
    _bodies.clear();
    r15 = _boss('15')['report_id'] as String;
    dotenv.testLoad(fileInput: '');
    final api = ApiClient(dio: Dio(BaseOptions(baseUrl: 'http://fake/api/v1'))..httpClientAdapter = _Backend());
    repo = ReportRepository(
      reportsApi: ReportsApiService(api),
      bonusApi: BonusApiService(api),
      referralsApi: ReferralsApiService(api),
      usersApi: UsersApiService(api),
      settingsApi: SettingsApiService(api),
      whatsappApi: WhatsAppApiService(api),
    );
  });

  Widget wrap(Widget home) => MultiProvider(
        providers: [
          ChangeNotifierProvider<ReportRepository>.value(value: repo),
          ChangeNotifierProvider<AuthRepository>.value(value: _FakeAuth()),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light,
          onGenerateRoute: AppRouter.onGenerateRoute,
          home: home,
        ),
      );

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
    await tester.pumpAndSettle();
  }

  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  void bigScreen(WidgetTester tester) {
    tester.view.physicalSize = const Size(430, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('referrer row: Referral Bonus, T.B and the referral-wise breakdown', (tester) async {
    bigScreen(tester);
    await tester.pumpWidget(wrap(const MainShell()));
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(AppBottomNav), matching: find.text('Results')));
    await settle(tester);

    await tester.tap(find.text('SYN030USER').first);
    await settle(tester);
    // Referral Bonus tile (not 0.00) and the whole-coin figures: own L.B + total R.B = T.B
    expect(find.text('Referral Bonus'), findsWidgets);
    expect(find.text('+1,800.00'), findsWidgets);
    expect(find.text('TOTAL R.B'), findsOneWidget);
    expect(find.text('TOTAL BONUS (T.B)'), findsOneWidget);
    expect(find.text('1,831'), findsWidgets); // 31 own L.B + 1,800 referral
    // referral-wise breakdown: referred User ID, weekly loss, rate, earned bonus
    await tester.tap(find.text('Referral-wise R.B (1)'));
    await settle(tester);
    expect(find.text('R.N 05BASU999'), findsOneWidget);
    expect(find.text('R.B 1,800'), findsOneWidget);
    expect(find.text('Weekly loss 18,000 · 10% · earns +1,800.00'), findsOneWidget);
  });

  testWidgets('referred user row: own bonus only, no referral figures', (tester) async {
    bigScreen(tester);
    await tester.pumpWidget(wrap(const MainShell()));
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(AppBottomNav), matching: find.text('Results')));
    await settle(tester);
    await tester.tap(find.text('05BASU999').first);
    await settle(tester);
    expect(find.textContaining('540.00'), findsWidgets); // own 3% of the 18,000 weekly loss
    expect(find.textContaining('Referral-wise R.B'), findsNothing);
  });

  testWidgets('user detail: weekly referral history and where the previous total came from', (tester) async {
    bigScreen(tester);
    await tester.pumpWidget(wrap(const MainShell()));
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(AppBottomNav), matching: find.text('Results')));
    await settle(tester);
    await tester.tap(find.text('SYN030USER').first);
    await settle(tester);
    await tester.tap(find.text('Edit').first);
    await settle(tester);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -700));
    await settle(tester);
    expect(find.text('Referral adjustment'), findsWidgets);
    expect(find.textContaining('Taken from the report for 14-20 Sep 2026'), findsWidgets);
    for (final t in ['+1,800.00', '+550.00']) {
      expect(find.text(t), findsWidgets, reason: t);
    }
  });

  testWidgets('referrals screen shows the standing assignment with weekly loss, rate and earned bonus', (tester) async {
    bigScreen(tester);
    await tester.pumpWidget(wrap(ReferralsScreen(reportId: r15)));
    await settle(tester);
    expect(find.byKey(const Key('standing-chip')), findsOneWidget);
    expect(find.text('Every week'), findsOneWidget);
    expect(find.text('SYN030USER'), findsOneWidget);
    expect(find.text('05BASU999'), findsOneWidget);
    expect(find.text('WEEKLY LOSS'), findsOneWidget); // the card upper-cases its fact labels
    expect(find.text('18,000'), findsOneWidget);
    expect(find.text('10%'), findsWidgets);
    expect(find.text('+1,800.00'), findsOneWidget);
  });

  Future<void> pick(WidgetTester tester, String label, String typed, String option) async {
    await tester.enterText(find.widgetWithText(TextField, label), typed);
    await tester.pump();
    await tester.tap(find.text(option).last);
    await tester.pump();
  }

  testWidgets('assigning a referral: "Apply every week" is on by default and creates a standing link', (tester) async {
    bigScreen(tester);
    await tester.pumpWidget(wrap(ReferralsScreen(reportId: r15)));
    await settle(tester);
    await tester.tap(find.text('Add referral'));
    await settle(tester);
    expect(tester.widget<SwitchListTile>(find.byKey(const Key('referral-every-week'))).value, isTrue);
    await pick(tester, 'Referrer (gets the referral bonus)', 'SYN03', 'SYN030USER');
    await pick(tester, 'Referred user', '05BA', '05BASU999');
    await tester.tap(find.text('Add').last);
    await settle(tester);
    expect(_posts, contains('POST /referral-links'));
    final body = _bodies['POST /referral-links']!;
    expect(body['referrer_user_id'], _boss('15')['user_id']);
    expect(body['referred_user_id'], _referred('15')['user_id']);
    expect(body['from_report_id'], r15);
    expect(_posts.where((p) => p.contains('/reports/$r15/referrals')), isEmpty);
  });

  testWidgets('turning "Apply every week" off adds a one-week entry only', (tester) async {
    bigScreen(tester);
    await tester.pumpWidget(wrap(ReferralsScreen(reportId: r15)));
    await settle(tester);
    await tester.tap(find.text('Add referral'));
    await settle(tester);
    await tester.tap(find.byKey(const Key('referral-every-week')));
    await tester.pump();
    await pick(tester, 'Referrer (gets the referral bonus)', 'SYN03', 'SYN030USER');
    await pick(tester, 'Referred user', '05BA', '05BASU999');
    await tester.tap(find.text('Add').last);
    await settle(tester);
    expect(_posts, contains('POST /reports/$r15/referrals'));
    expect(_posts, isNot(contains('POST /referral-links')));
  });

  testWidgets('removing a standing referral warns that it ends from this week onward', (tester) async {
    bigScreen(tester);
    await tester.pumpWidget(wrap(ReferralsScreen(reportId: r15)));
    await settle(tester);
    await tester.tap(find.byTooltip('Remove'));
    await settle(tester);
    expect(find.textContaining('from this week onward'), findsOneWidget);
    expect(find.textContaining('keep their records'), findsOneWidget);
    await tester.tap(find.text('Remove').last);
    await settle(tester);
    expect(_posts.any((p) => p.startsWith('DELETE ') && p.contains('/reports/$r15/referrals/')), isTrue);
  });

  testWidgets('calculating is refused up front while the previous week is not calculated', (tester) async {
    final blocked = _fx['blocked_report_id'] as String;
    await tester.pumpWidget(wrap(ReportProcessingScreen(reportId: blocked)));
    await flush(tester);
    expect(find.textContaining('has not been calculated'), findsWidgets);
    expect(find.textContaining('10-16 Aug 2026'), findsWidgets);
    expect(_posts.where((p) => p.contains('calculate-bonus')), isEmpty);
  });
}
