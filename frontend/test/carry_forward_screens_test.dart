import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:numberspeaks_app/core/api_client.dart';
import 'package:numberspeaks_app/core/app_theme.dart';
import 'package:numberspeaks_app/models/bonus_result.dart';
import 'package:numberspeaks_app/repositories/report_repository.dart';
import 'package:numberspeaks_app/routing/app_router.dart';
import 'package:numberspeaks_app/screens/results_screen.dart';
import 'package:numberspeaks_app/screens/user_detail_screen.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:provider/provider.dart';

// The imported Carry Forward Bonus is shown on the real Results screen (expanded card), the user
// calculation details and the weekly bonus history — as its own labelled figure, never inside the
// payable one.

Map<String, dynamic> _row(String id, String name, {double? cf, String status = 'not_uploaded'}) => {
      'bonus_result_id': 'b-$id',
      'report_id': 'r1',
      'user_id': 'u-$id',
      'user_name': name,
      'level': 'Gold',
      'casino_pts': 0,
      'sport_pts': 0,
      'third_party_pts': 0,
      'profit_loss': -10000,
      'previous_report_total': 0,
      'current_report_total': -10000,
      'weekly_change': -10000,
      'bonus_basis': -10000,
      'personal_rate_used': 0.03,
      'personal_adjustment': 300,
      'referral_adjustment': 0,
      'previous_balance': 0,
      'final_balance': 300,
      'payable_bonus': 300,
      'bonus_amount': 300,
      'carry_forward_balance': 0,
      'calculation_status': 'calculated',
      'calc_basis': 'weekly_difference',
      'send_status': 'pending',
      'carry_forward_bonus_amount': cf,
      'carry_forward_bonus_status': status,
      'carry_forward_bonus_version': cf == null && status != 'not_in_pdf' ? null : 1,
      'carry_forward_bonus_source_file': cf == null && status != 'not_in_pdf' ? null : 'SURPLUS_wk1.pdf',
      'carry_forward_bonus_submitted_at':
          cf == null && status != 'not_in_pdf' ? null : '2026-12-08T17:26:12+05:30',
    };

Map<String, dynamic> _week(String rid, String label, {double? cf, String status = 'not_uploaded', bool current = false}) => {
      'report_id': rid,
      'bonus_result_id': 'bw-$rid',
      'period_start': label == 'a' ? '2026-10-05' : '2026-10-12',
      'period_end': label == 'a' ? '2026-10-11' : '2026-10-18',
      'is_current': current,
      'profit_loss': -10000,
      'personal_adjustment': 300,
      'referral_adjustment': 0,
      'previous_balance': 0,
      'final_balance': 300,
      'payable_bonus': 300,
      'carry_forward_balance': 0,
      'carry_forward_bonus_amount': cf,
      'carry_forward_bonus_status': status,
      'carry_forward_bonus_version': cf == null ? null : 1,
      'carry_forward_bonus_source_file': cf == null ? null : 'SURPLUS_wk1.pdf',
    };

class _Backend implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async {
    final p = o.path;
    Object body = {};
    if (p.endsWith('/reports/r1/results')) {
      body = [
        _row('sam', 'Sam', cf: 200, status: 'imported'),
        _row('zed', 'Zed', status: 'not_in_pdf'),
        _row('nul', 'Nul', cf: 0, status: 'imported'),
      ];
    } else if (p.endsWith('/reports/r1')) {
      body = {
        'report_id': 'r1', 'file_name': 'main1.pdf', 'status': 'completed', 'period_start': '2026-10-05',
        'period_end': '2026-10-11', 'user_count': 3, 'uploaded_at': '2026-10-12T10:00:00+00:00',
        'carry_forward_file_name': 'SURPLUS_wk1.pdf', 'carry_forward_version': 1,
        'carry_forward_submitted_at': '2026-12-08T17:26:12+05:30', 'carry_forward_matched_count': 2,
      };
    } else if (p.endsWith('/reports')) {
      body = [
        {
          'report_id': 'r1', 'file_name': 'main1.pdf', 'status': 'completed', 'period_start': '2026-10-05',
          'period_end': '2026-10-11', 'user_count': 3, 'uploaded_at': '2026-10-12T10:00:00+00:00',
          'carry_forward_file_name': 'SURPLUS_wk1.pdf', 'carry_forward_version': 1,
          'carry_forward_submitted_at': '2026-12-08T17:26:12+05:30', 'carry_forward_matched_count': 2,
        },
        {
          'report_id': 'r0', 'file_name': 'main0.pdf', 'status': 'completed', 'period_start': '2026-09-28',
          'period_end': '2026-10-04', 'user_count': 3, 'uploaded_at': '2026-10-05T10:00:00+00:00',
        },
      ];
    } else if (p.endsWith('/results/u-sam')) {
      body = _row('sam', 'Sam', cf: 200, status: 'imported');
    } else if (p.endsWith('/users/u-sam/weeks')) {
      body = {
        'user': {'user_id': 'u-sam', 'name': 'Sam'},
        'weeks': [
          _week('r2', 'b', cf: 111, status: 'imported', current: true),
          _week('r1', 'a', status: 'not_uploaded'),
        ],
      };
    } else if (p.endsWith('/users/u-sam/history')) {
      body = {
        'user': {'user_id': 'u-sam', 'name': 'Sam'},
        'history': <Object>[],
      };
    } else if (RegExp(r'/users/u-sam$').hasMatch(p)) {
      body = {'user_id': 'u-sam', 'name': 'Sam', 'level': 'Gold'};
    } else if (p.endsWith('/settings')) {
      body = {'personal_rate': 0.03, 'referral_rate': 0.1};
    }
    return ResponseBody.fromString(jsonEncode(body), 200, headers: {
      Headers.contentTypeHeader: ['application/json'],
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late ReportRepository repo;

  setUp(() {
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

  Future<void> pump(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(430, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider<ReportRepository>.value(
      value: repo,
      child: MaterialApp(theme: AppTheme.light, onGenerateRoute: AppRouter.onGenerateRoute, home: home),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('Results: the week switcher lists each week\'s Carry Forward PDF status', (tester) async {
    // The Results TAB (not the pushed screen) is the one with the week switcher. It keeps a frame
    // scheduled after loading, so pump a bounded amount of time instead of pumpAndSettle.
    tester.view.physicalSize = const Size(430, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider<ReportRepository>.value(
      value: repo,
      child: MaterialApp(theme: AppTheme.light, home: const Scaffold(body: ResultsTab())),
    ));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.byKey(const Key('results-report-banner')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const Key('switch-carry-forward-r1')), findsOneWidget);
    expect(find.text('Carry Forward PDF: SURPLUS_wk1.pdf (v1)'), findsOneWidget);
    expect(find.text('Carry Forward PDF: not uploaded'), findsOneWidget);
  });

  testWidgets('Results: the expanded card shows Carry Forward Bonus separately, and Final Payable is unchanged', (tester) async {
    await pump(tester, const ResultsScreen(reportId: 'r1'));
    // Collapsed: the figure is not on the card.
    expect(find.byKey(const Key('result-carry-forward-b-sam')), findsNothing);

    await tester.ensureVisible(find.byKey(const Key('result-toggle-b-sam')));
    await tester.tap(find.byKey(const Key('result-toggle-b-sam')));
    await tester.pumpAndSettle();

    final block = find.byKey(const Key('result-carry-forward-b-sam'));
    expect(block, findsOneWidget);
    expect(find.descendant(of: block, matching: find.text('Carry Forward Bonus (SURPLUS PDF)')), findsOneWidget);
    expect(find.descendant(of: block, matching: find.text('₹200.00')), findsOneWidget);
    expect(find.descendant(of: block, matching: find.textContaining('SURPLUS_wk1.pdf')), findsOneWidget);

    // The existing figures are all still there, on their own: 300 personal, 300 payable.
    expect(find.text('Personal Bonus'), findsWidgets);
    expect(find.text('Referral Bonus'), findsWidgets);
    expect(find.text('Win/Loss Previous Balance (Carry Forward)'), findsWidgets);
    expect(find.textContaining('₹300.00'), findsWidgets);
    expect(find.textContaining('₹500.00'), findsNothing); // 300 + 200 is never shown
    expect(find.textContaining('₹100.00'), findsNothing); // 300 - 200 is never shown
  });

  testWidgets('Results: a user missing from the PDF shows a dash, an explicit zero shows ₹0.00', (tester) async {
    await pump(tester, const ResultsScreen(reportId: 'r1'));
    for (final id in ['zed', 'nul']) {
      await tester.ensureVisible(find.byKey(Key('result-toggle-b-$id')));
      await tester.tap(find.byKey(Key('result-toggle-b-$id')));
      await tester.pumpAndSettle();
    }
    final zed = find.byKey(const Key('result-carry-forward-b-zed'));
    expect(find.descendant(of: zed, matching: find.text('—')), findsOneWidget);
    expect(find.descendant(of: zed, matching: find.textContaining('Not listed in the SURPLUS PDF')), findsOneWidget);
    final nul = find.byKey(const Key('result-carry-forward-b-nul'));
    expect(find.descendant(of: nul, matching: find.text('₹0.00')), findsOneWidget);
  });

  testWidgets('User details: the calculation details and the weekly history show it per week', (tester) async {
    final sam = BonusResult.fromJson(_row('sam', 'Sam', cf: 200, status: 'imported'));
    await pump(
      tester,
      UserDetailScreen(args: UserDetailArgs(userId: 'u-sam', userName: 'Sam', reportId: 'r1', initialResult: sam)),
    );

    final detail = find.byKey(const Key('detail-carry-forward'));
    await tester.scrollUntilVisible(detail, 300, scrollable: find.byType(Scrollable).first);
    expect(find.descendant(of: detail, matching: find.text('₹200.00')), findsOneWidget);
    expect(find.descendant(of: detail, matching: find.text('Carry Forward Bonus (SURPLUS PDF)')), findsOneWidget);
    // The payable lines keep their own values.
    expect(find.text('Payable bonus'), findsOneWidget);
    expect(find.text('Final balance'), findsOneWidget);

    final imported = find.byKey(const Key('week-carry-forward-r2'));
    await tester.scrollUntilVisible(imported, 300, scrollable: find.byType(Scrollable).first);
    expect(find.descendant(of: imported, matching: find.text('₹111.00')), findsOneWidget);

    final missing = find.byKey(const Key('week-carry-forward-r1'));
    await tester.scrollUntilVisible(missing, 300, scrollable: find.byType(Scrollable).first);
    expect(find.descendant(of: missing, matching: find.text('—')), findsOneWidget);
    expect(find.descendant(of: missing, matching: find.textContaining('No SURPLUS PDF uploaded')), findsOneWidget);
  });
}
