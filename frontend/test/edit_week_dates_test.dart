import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:numberspeaks_app/core/api_client.dart';
import 'package:numberspeaks_app/core/app_theme.dart';
import 'package:numberspeaks_app/repositories/report_repository.dart';
import 'package:numberspeaks_app/screens/reports_screen.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:numberspeaks_app/widgets/edit_week_dates_dialog.dart';
import 'package:provider/provider.dart';

// Edit Week Dates: the pencil on each report card, the date pickers, client-side validation, and
// showing the backend's reason when a change is refused (nothing then changes).

class _Backend implements HttpClientAdapter {
  /// When set, the preview says the change is blocked, with this reason.
  String? refuse;

  /// The preview the server answers (default: a plain correction nothing else depends on).
  Map<String, dynamic> previewJson = {'needs_confirmation': false, 'preview_token': 'tok'};

  /// When set, apply answers this error (status, X-Error-Code, detail).
  (int, String, String)? applyError;
  final calls = <String>[];
  Map<String, dynamic>? lastBody; // the last APPLY body
  Map<String, dynamic>? lastPreviewBody;

  final report = <String, dynamic>{
    'report_id': 'r1',
    'file_name': 'main1.pdf',
    'status': 'completed',
    'period_start': '2026-10-05',
    'period_end': '2026-10-11',
    'user_count': 4,
    'uploaded_at': '2026-10-12T10:00:00+00:00',
    'calculated_at': '2026-10-12T10:00:05+00:00',
    'total_payable': 300,
    'payable_user_count': 1,
  };

  ResponseBody _json(Object body, [int status = 200]) =>
      ResponseBody.fromString(jsonEncode(body), status, headers: {
        Headers.contentTypeHeader: ['application/json'],
      });

  @override
  Future<ResponseBody> fetch(
      RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async {
    calls.add('${o.method} ${o.path}');
    if (o.method == 'POST' && o.path.endsWith('/period/preview')) {
      lastPreviewBody = Map<String, dynamic>.from(o.data as Map);
      if (refuse != null) {
        return _json({
          'blocked': true,
          'blockers': [
            {'code': 'period_exists', 'message': refuse}
          ],
        });
      }
      return _json(previewJson);
    }
    if (o.method == 'POST' && o.path.endsWith('/period/apply')) {
      lastBody = Map<String, dynamic>.from(o.data as Map);
      final err = applyError;
      if (err != null) {
        return ResponseBody.fromString(jsonEncode({'detail': err.$3}), err.$1, headers: {
          Headers.contentTypeHeader: ['application/json'],
          'x-error-code': [err.$2],
        });
      }
      report['period_start'] = lastBody!['period_start'];
      report['period_end'] = lastBody!['period_end'];
      return _json({
        'status': 'applied',
        'report_id': 'r1',
        'new_period_start': lastBody!['period_start'],
        'new_period_end': lastBody!['period_end'],
        'recalculated_reports': [
          {'report_id': 'r1', 'label': '5-12 Oct 2026', 'is_moved': true, 'old_total_payable': 300, 'new_total_payable': 280}
        ],
        'adjustments': [
          if (lastBody!['confirm'] == true)
            {
              'week_label': '5-12 Oct 2026',
              'user_name': 'U1',
              'actual_transferred': 150,
              'old_total_bonus': 300,
              'new_total_bonus': 280,
              'adjustment_required': -20
            }
        ],
        'message': lastBody!['confirm'] == true
            ? 'Dates saved and 1 week(s) recalculated. 1 user(s) with transfers need an adjustment.'
            : 'Dates updated. No figure depends on them, so nothing was recalculated.',
      });
    }
    if (o.method == 'GET') return _json([report]);
    return _json({});
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _Backend backend;
  late ReportRepository repo;

  setUp(() {
    dotenv.testLoad(fileInput: '');
    backend = _Backend();
    final api = ApiClient(
        dio: Dio(BaseOptions(baseUrl: 'http://fake/api/v1'))
          ..httpClientAdapter = backend);
    repo = ReportRepository(
      reportsApi: ReportsApiService(api),
      bonusApi: BonusApiService(api),
      referralsApi: ReferralsApiService(api),
      usersApi: UsersApiService(api),
      settingsApi: SettingsApiService(api),
      whatsappApi: WhatsAppApiService(api),
    );
  });

  Future<void> pumpTab(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider<ReportRepository>.value(
      value: repo,
      child: MaterialApp(
          theme: AppTheme.light, home: const Scaffold(body: ReportsTab())),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> pickDay(WidgetTester tester, Key field, int day) async {
    await tester.tap(find.byKey(field));
    await tester.pumpAndSettle();
    await tester.tap(find.text('$day').last);
    await tester.pump();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
  }

  group('validate', () {
    test('end before start and spans over a month are rejected', () {
      expect(
          EditWeekDatesDialog.validate(
              DateTime(2026, 10, 5), DateTime(2026, 10, 11)),
          isNull);
      expect(
          EditWeekDatesDialog.validate(
              DateTime(2026, 10, 5), DateTime(2026, 10, 5)),
          isNull);
      expect(
          EditWeekDatesDialog.validate(
              DateTime(2026, 10, 11), DateTime(2026, 10, 5)),
          contains('before'));
      expect(
          EditWeekDatesDialog.validate(
              DateTime(2026, 10, 1), DateTime(2026, 11, 5)),
          contains('31'));
    });
  });

  testWidgets('every report card has an edit-dates pencil', (tester) async {
    await pumpTab(tester);
    expect(find.byKey(const Key('edit-dates-r1')), findsOneWidget);
    expect(find.byTooltip('Edit week dates'), findsOneWidget);
  });

  testWidgets(
      'the dialog starts on the current dates with Save disabled until something changes',
      (tester) async {
    await pumpTab(tester);
    await tester.tap(find.byKey(const Key('edit-dates-r1')));
    await tester.pumpAndSettle();
    expect(find.text('Edit week dates'), findsOneWidget);
    expect(find.textContaining('Mon, 5 Oct 2026'), findsOneWidget);
    expect(find.textContaining('Sun, 11 Oct 2026'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('edit-dates-save')))
            .onPressed,
        isNull);
    expect(find.textContaining('upload time'),
        findsOneWidget); // what stays unchanged is stated
    expect(find.textContaining('see the old and new figures first'), findsOneWidget);
  });

  testWidgets('an end date before the start is flagged and cannot be saved',
      (tester) async {
    await pumpTab(tester);
    await tester.tap(find.byKey(const Key('edit-dates-r1')));
    await tester.pumpAndSettle();
    await pickDay(tester, const Key('edit-dates-end'), 3);
    expect(find.byKey(const Key('edit-dates-problem')), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('edit-dates-save')))
            .onPressed,
        isNull);
    expect(backend.calls.where((c) => c.contains('/period/')), isEmpty);
  });

  testWidgets(
      'saving sends only the two dates, then the card shows the new week',
      (tester) async {
    await pumpTab(tester);
    await tester.tap(find.byKey(const Key('edit-dates-r1')));
    await tester.pumpAndSettle();
    await pickDay(tester, const Key('edit-dates-end'), 12);
    await tester.tap(find.byKey(const Key('edit-dates-save')));
    await tester.pumpAndSettle();

    expect(backend.lastBody,
        {'period_start': '2026-10-05', 'period_end': '2026-10-12', 'confirm': false, 'preview_token': 'tok'});
    expect(find.text('Edit week dates'), findsNothing);
    expect(find.text('5–12 Oct 2026'), findsWidgets);
    expect(find.textContaining('Dates updated'), findsOneWidget);
  });

  testWidgets("moving the start keeps the week's length", (tester) async {
    await pumpTab(tester);
    await tester.tap(find.byKey(const Key('edit-dates-r1')));
    await tester.pumpAndSettle();
    await pickDay(tester, const Key('edit-dates-start'), 6);
    await tester.tap(find.byKey(const Key('edit-dates-save')));
    await tester.pumpAndSettle();
    expect(backend.lastBody,
        {'period_start': '2026-10-06', 'period_end': '2026-10-12', 'confirm': false, 'preview_token': 'tok'});
  });

  testWidgets(
      "a refused change shows the backend's reason and keeps the dialog open",
      (tester) async {
    backend.refuse =
        'Not changed: a report for 12–18 Oct 2026 already exists with exactly these dates.';
    await pumpTab(tester);
    await tester.tap(find.byKey(const Key('edit-dates-r1')));
    await tester.pumpAndSettle();
    await pickDay(tester, const Key('edit-dates-start'), 6);
    await tester.tap(find.byKey(const Key('edit-dates-save')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('edit-dates-error')), findsOneWidget);
    expect(find.textContaining('Not changed: a report for 12–18 Oct 2026'),
        findsOneWidget);
    expect(find.text('Edit week dates'), findsOneWidget);
    // the card behind it still shows the original week
    expect(find.text('5–11 Oct 2026'), findsWidgets);
    // and the admin can still cancel without anything changing
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Edit week dates'), findsNothing);
  });

  // --- Smart Date Correction: current vs new, review, confirm ----------------------------------------------

  Map<String, dynamic> impact({bool choice = false}) => {
        'blocked': false,
        'needs_confirmation': true,
        'order_changed': true,
        'moved_past': ['12–18 Oct 2026'],
        'referral_changes': [
          {'referrer_name': 'Boss', 'referred_name': 'U1', 'effect': 'removed'}
        ],
        if (choice)
          'first_report_choice': {
            'required': true,
            'report_label': '12–18 Oct 2026',
            'user_count': 3,
            'names': ['A', 'B', 'C']
          },
        if (!choice) ...{
          'affected_reports': [
            {'report_id': 'r2', 'label': '12–18 Oct 2026', 'is_moved': false, 'old_total_payable': 500, 'new_total_payable': 450, 'users_changed': 2, 'transferred_users_affected': 1},
            {'report_id': 'r1', 'label': '5–11 Oct 2026', 'is_moved': true, 'old_total_payable': 300, 'new_total_payable': 320, 'users_changed': 1, 'transferred_users_affected': 0},
          ],
          'user_changes_total': 2,
          'transferred_users_affected': 1,
          'user_changes': [
            {
              'report_id': 'r2', 'week_label': '12–18 Oct 2026', 'user_name': 'U1',
              'old_weekly_change': -1000, 'new_weekly_change': -800,
              'old_previous_balance': 0, 'new_previous_balance': 10,
              'old_referral_adjustment': 100, 'new_referral_adjustment': 0,
              'old_payable_bonus': 300, 'new_payable_bonus': 280,
              'old_total_bonus': 300, 'new_total_bonus': 280,
              'actual_transferred': 150, 'adjustment_required': -20,
            },
            {
              'report_id': 'r1', 'week_label': '5–11 Oct 2026', 'user_name': 'U2',
              'old_payable_bonus': 0, 'new_payable_bonus': 20,
              'old_total_bonus': 0, 'new_total_bonus': 20,
            },
          ],
          'preview_token': 'abc',
        },
      };

  Future<void> openAndPick(WidgetTester tester) async {
    await pumpTab(tester);
    await tester.tap(find.byKey(const Key('edit-dates-r1')));
    await tester.pumpAndSettle();
    await pickDay(tester, const Key('edit-dates-start'), 6);
    await tester.tap(find.byKey(const Key('edit-dates-save')));
    await tester.pumpAndSettle();
  }

  testWidgets('the dialog shows the current dates and the new ones side by side, and can reset', (tester) async {
    await pumpTab(tester);
    await tester.tap(find.byKey(const Key('edit-dates-r1')));
    await tester.pumpAndSettle();
    String text(String key) => tester.widget<Text>(find.byKey(Key(key))).data!;
    expect(text('edit-dates-current'), '5–11 Oct 2026');
    expect(text('edit-dates-new'), 'not changed yet');
    await pickDay(tester, const Key('edit-dates-start'), 6);
    expect(text('edit-dates-current'), '5–11 Oct 2026'); // what is saved now never changes while picking
    expect(text('edit-dates-new'), '6–12 Oct 2026'); // what the fields show is what will be saved
    expect(find.textContaining('Tue, 6 Oct 2026'), findsOneWidget);
    await tester.tap(find.byKey(const Key('edit-dates-reset')));
    await tester.pumpAndSettle();
    expect(text('edit-dates-new'), 'not changed yet');
    expect(find.textContaining('Mon, 5 Oct 2026'), findsOneWidget);
  });

  testWidgets('a change that affects other weeks is reviewed first; nothing is saved until it is confirmed', (tester) async {
    backend.previewJson = impact();
    await openAndPick(tester);

    expect(find.byKey(const Key('date-impact')), findsOneWidget);
    expect(find.text('Review changes'), findsOneWidget);
    expect(find.textContaining('moves past 12–18 Oct 2026'), findsOneWidget);
    expect(find.textContaining('Boss → U1 stops counting'), findsOneWidget);
    expect(find.textContaining('2 weeks will be recalculated'), findsOneWidget);
    expect(find.byKey(const Key('impact-week-r2')), findsOneWidget);
    expect(find.text('500.00 → 450.00'), findsOneWidget); // old → new payable of the week
    expect(find.byKey(const Key('impact-transfer-warning')), findsOneWidget);
    expect(find.textContaining('NOT edited'), findsOneWidget);
    expect(find.text('Transferred 150 — stays as recorded. Adjustment to record: -20'), findsOneWidget);
    expect(find.byKey(const Key('impact-user-1')), findsOneWidget);
    // the preview wrote nothing
    expect(backend.calls.where((c) => c.endsWith('/period/apply')), isEmpty);
    expect(backend.report['period_start'], '2026-10-05');
  });

  testWidgets('Back keeps the picked dates; Cancel on the review changes nothing', (tester) async {
    backend.previewJson = impact();
    await openAndPick(tester);
    await tester.tap(find.byKey(const Key('edit-dates-back')));
    await tester.pumpAndSettle();
    expect(find.text('Edit week dates'), findsOneWidget);
    expect(find.textContaining('Tue, 6 Oct 2026'), findsOneWidget);
    await tester.tap(find.byKey(const Key('edit-dates-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(EditWeekDatesDialog), findsNothing);
    expect(backend.calls.where((c) => c.endsWith('/period/apply')), isEmpty);
    expect(backend.report['period_start'], '2026-10-05');
  });

  testWidgets('Confirm saves with the reviewed token, then lists the adjustments to make', (tester) async {
    backend.previewJson = impact();
    await openAndPick(tester);
    await tester.tap(find.byKey(const Key('edit-dates-confirm')));
    await tester.pumpAndSettle();

    expect(backend.lastBody,
        {'period_start': '2026-10-06', 'period_end': '2026-10-12', 'confirm': true, 'preview_token': 'abc'});
    expect(find.byKey(const Key('date-result')), findsOneWidget);
    expect(find.textContaining('1 user(s) with transfers need an adjustment'), findsOneWidget);
    expect(find.text('U1 · 5-12 Oct 2026'), findsOneWidget);
    expect(find.text('-20'), findsOneWidget);
    await tester.tap(find.byKey(const Key('edit-dates-done')));
    await tester.pumpAndSettle();
    expect(find.byType(EditWeekDatesDialog), findsNothing);
    expect(find.textContaining('recalculated'), findsWidgets); // the snackbar
    expect(find.text('6–12 Oct 2026'), findsWidgets); // the card was reloaded with the new week
  });

  testWidgets('clients without an earlier report need an explicit choice before the review', (tester) async {
    backend.previewJson = impact(choice: true);
    await openAndPick(tester);
    expect(find.byKey(const Key('first-report-choice')), findsOneWidget);
    expect(find.byKey(const Key('edit-dates-confirm')), findsNothing);
    expect(tester.widget<FilledButton>(find.byKey(const Key('edit-dates-review'))).onPressed, isNull);

    backend.previewJson = impact(); // the server answers the full review once a mode is sent
    await tester.tap(find.byKey(const Key('mode-baseline')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('edit-dates-review')));
    await tester.pumpAndSettle();
    expect(backend.lastPreviewBody!['first_report_mode'], 'baseline');
    expect(find.byKey(const Key('edit-dates-confirm')), findsOneWidget);
    await tester.tap(find.byKey(const Key('edit-dates-confirm')));
    await tester.pumpAndSettle();
    expect(backend.lastBody!['first_report_mode'], 'baseline');
  });

  testWidgets('figures that changed since the review send the admin back to review again', (tester) async {
    backend.previewJson = impact();
    backend.applyError = (409, 'preview_stale', 'The figures changed since you reviewed them. Review the changes again.');
    await openAndPick(tester);
    await tester.tap(find.byKey(const Key('edit-dates-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('Edit week dates'), findsOneWidget);
    expect(find.textContaining('Review the changes again'), findsOneWidget);
    expect(find.textContaining('Tue, 6 Oct 2026'), findsOneWidget); // the picked dates are still there
  });

  testWidgets('a recalculation that stopped says so and offers Close (the dates were saved)', (tester) async {
    backend.previewJson = impact();
    backend.applyError = (409, 'recalculation_incomplete', 'The dates were saved but the recalculation stopped at 12–18 Oct 2026: boom');
    await openAndPick(tester);
    await tester.tap(find.byKey(const Key('edit-dates-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('recalculation stopped'), findsWidgets);
    expect(find.byKey(const Key('edit-dates-confirm')), findsNothing);
    await tester.tap(find.byKey(const Key('edit-dates-close')));
    await tester.pumpAndSettle();
    expect(find.byType(EditWeekDatesDialog), findsNothing);
  });
}
