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
  /// When set, PATCH .../period answers 409 with this reason.
  String? refuse;
  final calls = <String>[];
  Map<String, dynamic>? lastBody;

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
    if (o.method == 'PATCH' && o.path.endsWith('/period')) {
      lastBody = Map<String, dynamic>.from(o.data as Map);
      if (refuse != null) return _json({'detail': refuse}, 409);
      report['period_start'] = lastBody!['period_start'];
      report['period_end'] = lastBody!['period_end'];
      return _json(report);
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
    expect(find.textContaining('already calculated'), findsOneWidget);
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
    expect(backend.calls.where((c) => c.startsWith('PATCH')), isEmpty);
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
        {'period_start': '2026-10-05', 'period_end': '2026-10-12'});
    expect(find.text('Edit week dates'), findsNothing);
    expect(find.text('5–12 Oct 2026'), findsWidgets);
    expect(find.textContaining('Week dates updated'), findsOneWidget);
  });

  testWidgets("moving the start keeps the week's length", (tester) async {
    await pumpTab(tester);
    await tester.tap(find.byKey(const Key('edit-dates-r1')));
    await tester.pumpAndSettle();
    await pickDay(tester, const Key('edit-dates-start'), 6);
    await tester.tap(find.byKey(const Key('edit-dates-save')));
    await tester.pumpAndSettle();
    expect(backend.lastBody,
        {'period_start': '2026-10-06', 'period_end': '2026-10-12'});
  });

  testWidgets(
      "a refused change shows the backend's reason and keeps the dialog open",
      (tester) async {
    backend.refuse =
        'Not changed: these dates would move this week past 12–18 Oct 2026.';
    await pumpTab(tester);
    await tester.tap(find.byKey(const Key('edit-dates-r1')));
    await tester.pumpAndSettle();
    await pickDay(tester, const Key('edit-dates-start'), 6);
    await tester.tap(find.byKey(const Key('edit-dates-save')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('edit-dates-error')), findsOneWidget);
    expect(find.textContaining('Not changed: these dates would move this week'),
        findsOneWidget);
    expect(find.text('Edit week dates'), findsOneWidget);
    // the card behind it still shows the original week
    expect(find.text('5–11 Oct 2026'), findsWidgets);
    // and the admin can still cancel without anything changing
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Edit week dates'), findsNothing);
  });
}
