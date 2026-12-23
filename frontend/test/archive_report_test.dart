import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:numberspeaks_app/core/api_client.dart';
import 'package:numberspeaks_app/core/app_theme.dart';
import 'package:numberspeaks_app/models/report_summary.dart';
import 'package:numberspeaks_app/repositories/report_repository.dart';
import 'package:numberspeaks_app/screens/reports_screen.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:provider/provider.dart';

// Archive = hide from the Reports list. Nothing is deleted: the report must still be reachable ("Show archived"),
// the reason is mandatory, and the app never calls DELETE when archiving.
class _Backend implements HttpClientAdapter {
  final reports = <Map<String, dynamic>>[
    {'report_id': 'old', 'file_name': 'Party Profit Loss (13).pdf', 'status': 'completed', 'user_count': 2,
     'period_start': '2026-11-09', 'period_end': '2026-11-15', 'archived': false},
    {'report_id': 'new', 'file_name': 'Party Profit Loss (17).pdf', 'status': 'completed', 'user_count': 2,
     'period_start': '2026-11-30', 'period_end': '2026-12-06', 'archived': false},
  ];
  final calls = <String>[];
  Object? lastBody;

  static ResponseBody _json(Object body, [int status = 200]) => ResponseBody.fromString(jsonEncode(body), status,
      headers: {Headers.contentTypeHeader: ['application/json']});

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async {
    calls.add('${o.method} ${o.path}${o.queryParameters.isEmpty ? '' : '?${o.queryParameters}'}');
    if (o.method == 'GET' && o.path.endsWith('/reports')) {
      final all = o.queryParameters['include_archived'] == 'true';
      return _json(reports.where((x) => all || x['archived'] != true).toList());
    }
    final m = RegExp(r'/reports/(\w+)/(archive|unarchive)$').firstMatch(o.path);
    if (o.method == 'POST' && m != null) {
      final row = reports.firstWhere((x) => x['report_id'] == m.group(1));
      lastBody = o.data;
      row['archived'] = m.group(2) == 'archive';
      row['archive_reason'] = m.group(2) == 'archive' ? (o.data as Map)['reason'] : null;
      return _json(row);
    }
    return _json({'detail': 'unexpected ${o.method} ${o.path}'}, 500);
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

  Future<void> pumpTab(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider<ReportRepository>.value(
      value: repo,
      child: MaterialApp(theme: AppTheme.light, home: const Scaffold(body: ReportsTab())),
    ));
    await tester.pumpAndSettle();
  }

  test('the model reads the archived flag and its reason', () {
    final r = ReportSummary.fromJson({'report_id': 'x', 'archived': true, 'archive_reason': 'client request'});
    expect((r.archived, r.archiveReason), (true, 'client request'));
    expect(ReportSummary.fromJson({'report_id': 'y'}).archived, false);
  });

  testWidgets('hiding a report needs a reason, hides it, and never deletes', (tester) async {
    await pumpTab(tester);
    expect(find.byKey(const Key('archive-report')), findsNWidgets(2));

    await tester.tap(find.byKey(const Key('archive-report')).first);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('archive-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const Key('archive-confirm'))); // no reason yet
    await tester.pumpAndSettle();
    expect(find.text('A reason is required (at least 3 characters).'), findsOneWidget);
    expect(backend.calls.where((c) => c.startsWith('POST')), isEmpty);

    await tester.enterText(find.byKey(const Key('archive-reason')), 'Client asked to hide it');
    await tester.tap(find.byKey(const Key('archive-confirm')));
    await tester.pumpAndSettle();

    expect(backend.lastBody, {'reason': 'Client asked to hide it'});
    expect(find.text('Party Profit Loss (13).pdf'), findsNothing); // hidden from the list...
    expect(find.text('Party Profit Loss (17).pdf'), findsOneWidget);
    expect(backend.calls.any((c) => c.startsWith('DELETE')), isFalse); // ...but never deleted
    expect(backend.reports.length, 2);
  });

  testWidgets('Show archived brings it back with a restore button, and restoring puts it in the list', (tester) async {
    await pumpTab(tester);
    await tester.tap(find.byKey(const Key('archive-report')).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('archive-reason')), 'Client asked to hide it');
    await tester.tap(find.byKey(const Key('archive-confirm')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('show-archived')));
    await tester.pumpAndSettle();
    expect(backend.calls.any((c) => c.contains('include_archived')), isTrue);
    expect(find.text('Party Profit Loss (13).pdf'), findsOneWidget);
    expect(find.byKey(const Key('restore-report')), findsOneWidget);

    await tester.tap(find.byKey(const Key('restore-report')));
    await tester.pumpAndSettle();
    expect(backend.reports.first['archived'], false);
    await tester.tap(find.byKey(const Key('show-archived'))); // switch the filter off again
    await tester.pumpAndSettle();
    expect(find.text('Party Profit Loss (13).pdf'), findsOneWidget);
    expect(find.byKey(const Key('restore-report')), findsNothing);
  });
}
