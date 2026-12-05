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
import 'package:numberspeaks_app/screens/report_upload_screen.dart';
import 'package:numberspeaks_app/models/calculation_preview.dart';
import 'package:numberspeaks_app/widgets/first_report_choice_dialog.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:numberspeaks_app/widgets/app_bottom_nav.dart';
import 'package:provider/provider.dart';

/// UI checks driven by the REAL JSON the backend returned for the complete 5-page, 110-player PDFs
/// (`fixtures/basu999_weeks.json`, produced with the first report saved as a Baseline): user
/// 05BASU999 (-871,480 / -876,980 / -894,980) and the Admin row Down044.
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



final Map<String, dynamic> _fx = jsonDecode(File('test/fixtures/basu999_weeks.json').readAsStringSync());
Map<String, dynamic> _res(String wk) => Map<String, dynamic>.from(_fx['results'][wk] as Map);
Map<String, dynamic> _admin(String wk) => Map<String, dynamic>.from(_fx['admin'][wk] as Map);

/// Which weeks the fake backend serves (newest first); `needsChoice` drives the preview.
List<String> _weeks = ['15', '14', '13'];
bool _needsChoice = false;
final List<String> _calls = [];
Map<String, dynamic>? _lastCalculateBody;

class _Backend implements HttpClientAdapter {
  dynamic _body(RequestOptions o) {
    final p = o.path;
    _calls.add('${o.method} $p');
    for (final wk in ['13', '14', '15']) {
      final r = _res(wk);
      final rid = r['report_id'];
      if (p.endsWith('/reports/$rid/results')) return [r, _admin(wk)];
      if (p.endsWith('/reports/$rid/results/${r['user_id']}')) return r;
      if (p.endsWith('/reports/$rid/validate')) {
        return {
          'report_id': rid, 'status': 'validated', 'total_input_records': 110, 'valid_count': 110,
          'invalid_count': 0, 'valid_records': [], 'invalid_records': [],
        };
      }
      if (p.endsWith('/reports/$rid/calculation-preview')) {
        return {
          ...Map<String, dynamic>.from(_fx['preview'][wk] as Map),
          'needs_first_report_choice': _needsChoice,
        };
      }
      if (p.endsWith('/reports/$rid/calculate-bonus')) {
        _lastCalculateBody = o.data is Map ? Map<String, dynamic>.from(o.data as Map) : null;
        return {
          'report_id': rid, 'status': 'completed', 'total_input_records': 110, 'calculated_count': 109,
          'failed_count': 0, 'total_payable': 0, 'payable_user_count': 0, 'results': [r], 'errors': [],
        };
      }
    }
    if (p.endsWith('/history')) return _fx['history'];
    if (p.endsWith('/weeks')) return _fx['weeks'];
    if (RegExp(r'/users/[^/]+$').hasMatch(p)) return _fx['profile'];
    if (p.endsWith('/referrals') || p.endsWith('/users')) return [];
    if (p.endsWith('/settings')) return {'personal_rate': 0.03, 'referral_rate': 0.1};
    final reports = [
      for (final wk in _weeks) (_fx['reports'] as List).firstWhere((r) => r['report_id'] == _res(wk)['report_id']),
    ];
    if (RegExp(r'/reports/[^/]+$').hasMatch(p)) return reports.first;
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

  setUp(() {
    _weeks = ['15', '14', '13'];
    _needsChoice = false;
    _calls.clear();
    _lastCalculateBody = null;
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

  /// The processing screen has an endless spinner, so pumpAndSettle would never settle: pump a few frames.
  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> openResults(WidgetTester tester) async {
    tester.view.physicalSize = const Size(430, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(const MainShell()));
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(AppBottomNav), matching: find.text('Results')));
    await settle(tester);
  }

  testWidgets('week 15: previous total, current total, weekly change and 3% bonus are shown', (tester) async {
    await openResults(tester);
    expect(find.text('05BASU999'), findsWidgets);
    expect(find.text('Loss This Week'), findsWidgets);
    expect(find.textContaining('18,000.00'), findsWidgets);
    expect(find.textContaining('540.00'), findsWidgets);

    await tester.tap(find.text('05BASU999').first);
    await settle(tester);
    for (final t in ['Previous Total', 'Current Total', 'Bonus Basis']) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    expect(find.textContaining('876,980'), findsWidgets);
    expect(find.textContaining('894,980'), findsWidgets);
    expect(find.byKey(Key('basis-note-${_res('15')['bonus_result_id']}')), findsNothing); // an ordinary weekly row

    // User detail: breakdown + the three weeks (13 is a Baseline).
    await tester.tap(find.text('Edit').first);
    await settle(tester);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
    await settle(tester);
    expect(find.text('Previous report total'), findsWidgets);
    expect(find.text('Current report total'), findsWidgets);
    expect(find.text("This week's win / loss"), findsWidgets);
    expect(find.text('Current - previous: a loss earns a bonus'), findsWidgets);
    for (final t in ['21–27 Sep 2026', '14–20 Sep 2026', '7–13 Sep 2026']) {
      expect(find.text(t), findsWidgets, reason: t);
    }
    for (final t in ['-876,980', '-894,980', '-871,480', '-18,000.00', '-5,500.00', '+540.00', '+165.00']) {
      expect(find.text(t), findsWidgets, reason: t);
    }
    expect(find.text('Baseline'), findsOneWidget); // week 13's basis in the weekly history
  });

  testWidgets('week 13 (baseline): labelled as a baseline with zero bonus; the Admin row is Excluded', (tester) async {
    _weeks = ['13'];
    await openResults(tester);
    expect(find.text('Baseline (no bonus)'), findsWidgets);
    expect(find.text('Admin (excluded)'), findsWidgets);
    expect(find.byKey(const Key('excluded-chip')), findsOneWidget);
    expect(find.text('Down044'), findsWidgets);
    // no bonus anywhere for the baseline row
    expect(find.textContaining('26,144'), findsNothing);

    await tester.tap(find.text('05BASU999').first);
    await settle(tester);
    expect(find.byKey(Key('basis-note-${_res('13')['bonus_result_id']}')), findsOneWidget);
    expect(find.textContaining('Baseline report: cumulative total saved, no bonus generated'), findsOneWidget);
    expect(find.textContaining('871,480'), findsWidgets);

    await tester.tap(find.text('Down044').first);
    await settle(tester);
    expect(find.textContaining('Admin row: kept as imported, excluded from bonus'), findsWidgets);
    expect(find.textContaining('70,38,134'), findsNothing); // source P/L shown with the app's own grouping
    expect(find.textContaining('7,038,134.56'), findsWidgets); // the preserved source Profit/Loss
  });

  testWidgets('confirming a first report asks Baseline Only / Calculate First Report and sends the choice',
      (tester) async {
    _weeks = ['13'];
    _needsChoice = true;
    await tester.pumpWidget(wrap(ReportProcessingScreen(reportId: _res('13')['report_id'] as String)));
    await flush(tester);

    expect(find.byKey(const Key('first-report-dialog')), findsOneWidget);
    expect(find.text('Baseline Only'), findsOneWidget);
    expect(find.text('Calculate First Report'), findsOneWidget);
    expect(find.textContaining('zero bonus'), findsOneWidget);
    expect(find.textContaining('existing 3% formula'), findsOneWidget);
    expect(find.textContaining('109 users have no previous report'), findsOneWidget);
    expect(find.textContaining('1 Admin row(s) are kept but excluded'), findsOneWidget);
    // nothing is pre-selected and nothing was calculated yet
    expect(tester.widget<ElevatedButton>(find.byKey(const Key('first-report-continue'))).onPressed, isNull);
    expect(_calls.where((c) => c.contains('calculate-bonus')), isEmpty);

    await tester.tap(find.byKey(const Key('first-report-baseline')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('first-report-continue')));
    await flush(tester);
    expect(_lastCalculateBody, {'first_report_mode': 'baseline'});
  });

  testWidgets('choosing Calculate First Report sends mode=calculate', (tester) async {
    _weeks = ['13'];
    _needsChoice = true;
    await tester.pumpWidget(wrap(ReportProcessingScreen(reportId: _res('13')['report_id'] as String)));
    await flush(tester);
    await tester.tap(find.byKey(const Key('first-report-calculate')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('first-report-continue')));
    await flush(tester);
    expect(_lastCalculateBody, {'first_report_mode': 'calculate'});
  });

  testWidgets('cancelling the choice starts no calculation', (tester) async {
    _weeks = ['13'];
    _needsChoice = true;
    await tester.pumpWidget(wrap(ReportProcessingScreen(reportId: _res('13')['report_id'] as String)));
    await flush(tester);
    await tester.tap(find.byKey(const Key('first-report-cancel')));
    await flush(tester);
    expect(_calls.where((c) => c.contains('calculate-bonus')), isEmpty);
    expect(find.textContaining('Calculation not started'), findsWidgets);
  });

  testWidgets('no dialog when every user has a previous report', (tester) async {
    _weeks = ['14', '13'];
    _needsChoice = false;
    await tester.pumpWidget(wrap(ReportProcessingScreen(reportId: _res('14')['report_id'] as String)));
    await flush(tester);
    expect(find.byKey(const Key('first-report-dialog')), findsNothing);
    expect(_calls.where((c) => c.contains('calculate-bonus')), hasLength(1));
    expect(_lastCalculateBody, isNull);
  });

  testWidgets('upload: the reporting period fills itself with the week after the latest report', (tester) async {
    tester.view.physicalSize = const Size(430, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(const ReportUploadScreen()));
    await settle(tester);
    expect(find.text('Reporting period'), findsOneWidget);
    // nothing to type: the dates are already there, based on the latest report
    expect(find.textContaining('Not selected'), findsNothing);
    expect(find.textContaining('Filled in automatically: the week after'), findsOneWidget);
    expect(find.byKey(const Key('use-suggested-period')), findsNothing);
    // latest report is 21–27 Sep 2026 -> the next week is 28 Sep – 4 Oct 2026
    expect(find.text('28 Sep – 4 Oct 2026'), findsOneWidget);
  });

  test('periodProblem: required, ordered, at most 31 days, not in the future', () {
    final today = DateTime(2026, 12, 5);
    DateTimeRange r(DateTime s, DateTime e) => DateTimeRange(start: s, end: e);
    expect(ReportUploadScreen.periodProblem(null, today: today), contains('required'));
    expect(ReportUploadScreen.periodProblem(r(DateTime(2026, 9, 7), DateTime(2026, 9, 13)), today: today), isNull);
    expect(ReportUploadScreen.periodProblem(r(DateTime(2026, 9, 1), DateTime(2026, 10, 31)), today: today),
        contains('at most 31 days'));
    expect(ReportUploadScreen.periodProblem(r(DateTime(2028, 1, 5), DateTime(2028, 1, 11)), today: today),
        contains('more than a year ahead'));
    // the automatic next week may start a few days ahead of today
    expect(ReportUploadScreen.periodProblem(r(DateTime(2026, 12, 7), DateTime(2026, 12, 13)), today: today), isNull);
    expect(ReportUploadScreen.periodProblem(r(DateTime(2026, 12, 6), DateTime(2026, 12, 12)), today: today), isNull);
  });

  test('date picker: a period outside the allowed range is never passed as the initial range', () {
    final today = DateTime(2026, 12, 5);
    final future = DateTimeRange(start: DateTime(2026, 12, 7), end: DateTime(2026, 12, 13)); // the crash case
    final last = ReportUploadScreen.pickerLastDate(today);
    // 7–13 Dec (the automatic next week) is inside the picker's range, so it opens on it without crashing
    expect(future.end.isAfter(last), isFalse);
    expect(ReportUploadScreen.pickerInitialRange(future, today), future);
    final inRange = DateTimeRange(start: DateTime(2026, 12, 6), end: DateTime(2026, 12, 12));
    expect(ReportUploadScreen.pickerInitialRange(inRange, today), inRange);
    expect(
        ReportUploadScreen.pickerInitialRange(
            DateTimeRange(start: DateTime(2028, 3, 1), end: DateTime(2028, 3, 7)), today),
        isNull);
    expect(ReportUploadScreen.pickerInitialRange(null, today), isNull);
    final past = DateTimeRange(start: DateTime(2026, 11, 30), end: DateTime(2026, 12, 6));
    expect(ReportUploadScreen.pickerInitialRange(past, today), past);
  });

  testWidgets('first-report dialog says when a new user may be an earlier one renamed', (tester) async {
    final preview = CalculationPreview.fromJson({
      'report_id': 'r',
      'player_count': 110,
      'admin_excluded_count': 1,
      'first_report_user_count': 2,
      'first_report_users': ['744SHAKSHAIGAME', '758NEW'],
      'needs_first_report_choice': true,
      'possible_renames': [
        {'user_name': '744SHAKSHAIGAME', 'previous_user_name': '744MANU'},
      ],
    });
    expect(preview.possibleRenames.single.previousUserName, '744MANU');
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showFirstReportChoiceDialog(context, preview),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('possible-renames')), findsOneWidget);
    expect(find.textContaining('744SHAKSHAIGAME  ←  earlier 744MANU'), findsOneWidget);
    // without a hint the box is not shown
    final plain = CalculationPreview.fromJson({...{
      'report_id': 'r', 'player_count': 1, 'first_report_user_count': 1,
      'first_report_users': ['758NEW'], 'needs_first_report_choice': true,
    }});
    expect(plain.possibleRenames, isEmpty);
  });

  test('FirstReportMode wire values and the preview model', () {
    expect(FirstReportMode.baseline.wire, 'baseline');
    expect(FirstReportMode.calculate.wire, 'calculate');
    final p = CalculationPreview.fromJson(_fx['preview']['13'] as Map<String, dynamic>);
    expect((p.playerCount, p.adminExcludedCount, p.firstReportUserCount, p.needsFirstReportChoice), (109, 1, 109, true));
    expect(showFirstReportChoiceDialog, isA<Function>());
  });
}
