import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:numberspeaks_app/core/api_client.dart';
import 'package:numberspeaks_app/core/app_theme.dart';
import 'package:numberspeaks_app/models/customer_report.dart';
import 'package:numberspeaks_app/repositories/report_repository.dart';
import 'package:numberspeaks_app/screens/user_table_screen.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:numberspeaks_app/widgets/customer_report_view.dart';
import 'package:provider/provider.dart';

// Customer reports: list and statuses, preview, wording edits, one confirmed send, bulk selection and summary.

class _Backend implements HttpClientAdapter {
  final writes = <String>[];
  final bodies = <String, Map<String, dynamic>>{};
  String message = 'Hi AMY';
  List<String> shown = ['payable_bonus', 'personal_adjustment'];
  final status = {'a': 'ready', 'b': 'failed', 'x': 'not_eligible'};
  bool documentUnlocked = false;

  Map<String, dynamic> _row(String id, {bool exempt = false}) => {
        'user_id': id,
        'username': {'a': 'AMY', 'b': 'BO', 'x': 'XAVIER'}[id],
        'destination': '91••••••0001',
        'eligible': !exempt,
        'exempt': exempt,
        'reason': exempt ? 'Customer Report Exempt: no report is sent.' : null,
        'status': status[id],
        'error': status[id] == 'failed' ? 'Outside the 24 hour window.' : null,
      };

  Map<String, dynamic> _report() => {
        'report_id': 'r1',
        'user_id': 'a',
        'username': 'AMY',
        'week_label': 'Week 41',
        'period_start': '2026-10-05',
        'period_end': '2026-10-11',
        'destination': '919000000001',
        'eligible': true,
        'title': 'Weekly Report',
        'message': message,
        'note': '',
        'figures': [
          for (final f in [('personal_adjustment', 'Personal Bonus', '₹30.00'), ('payable_bonus', 'Final Payable', '₹30.00')])
            {'key': f.$1, 'label': f.$2, 'value': f.$3, 'shown': shown.contains(f.$1)}
        ],
        'text': '$message\nFinal Payable: ₹30.00',
        'caption': message,
        'preview_hash': 'h-$message',
        'edited': message != 'Hi AMY',
        'status': status['a'],
        'history': [
          if (status['a'] == 'queued')
            {'id': 's1', 'username': 'AMY', 'week_label': 'Week 41', 'channel': 'text', 'destination': '91••••••0001', 'status': 'queued'}
        ],
      };

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async {
    Object body = <String, Object>{};
    if (o.method != 'GET') {
      writes.add('${o.method} ${o.path}');
      if (o.data is Map) bodies[o.path] = (o.data as Map).cast<String, dynamic>();
    }
    const base = '/reports/r1/customer-reports';
    if (o.path.endsWith('/user-table')) {
      body = {'report_id': 'r1', 'status': 'completed', 'master_imported': true, 'columns': <Object>[], 'rows': <Object>[]};
    } else if (o.path == base) {
      body = {
        'report_id': 'r1',
        'week_label': 'Week 41',
        'setup': {'provider_available': true, 'text_bulk_unlocked': true, 'document_unlocked': documentUnlocked},
        'rows': [_row('a'), _row('b'), _row('x', exempt: true)],
      };
    } else if (o.path == '$base/a') {
      if (o.method == 'PUT') {
        message = bodies[o.path]!['message'] as String;
        shown = (bodies[o.path]!['shown_rows'] as List).cast<String>();
      }
      body = _report();
    } else if (o.path == '$base/a/send') {
      status['a'] = 'queued';
      body = {'id': 's1', 'channel': 'text', 'status': 'queued'};
    } else if (o.path == '$base/bulk-summary') {
      final ids = (bodies[o.path]!['user_ids'] as List).cast<String>();
      body = {
        'week_label': 'Week 41',
        'selected': ids.length,
        'eligible': [
          for (final id in ids)
            {'user_id': id, 'username': id.toUpperCase(), 'destination': '91••0001', 'preview_hash': 'h$id', 'message': 'Report of $id'}
        ],
        'exempt': <Object>[],
        'invalid_contact': <Object>[],
        'other': <Object>[],
      };
    } else if (o.path == '$base/bulk') {
      body = {
        'batch_id': 'batch',
        'status': 'completed',
        'total': 2,
        'queued': 1,
        'failed': 1,
        'problems': [
          {'username': 'BO', 'status': 'failed', 'reason': 'No.'}
        ],
      };
    }
    return ResponseBody.fromString(jsonEncode(body), 200, headers: {
      Headers.contentTypeHeader: ['application/json']
    });
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _open(WidgetTester tester, _Backend backend, {Size size = const Size(800, 1400), double scale = 1}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final api = ApiClient(dio: Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = backend);
  await tester.pumpWidget(ChangeNotifierProvider<ReportRepository>(
    create: (_) => ReportRepository(
      reportsApi: ReportsApiService(api),
      bonusApi: BonusApiService(api),
      referralsApi: ReferralsApiService(api),
      usersApi: UsersApiService(api),
      settingsApi: SettingsApiService(api),
      whatsappApi: WhatsAppApiService(api),
    ),
    child: MaterialApp(
      theme: AppTheme.light,
      builder: (context, child) =>
          MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
      home: const UserTableScreen(reportId: 'r1'),
    ),
  ));
  await tester.pumpAndSettle();
  await _tap(tester, _key('tab-reports'));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Finder _key(String key) => find.byKey(Key(key));

String _text(WidgetTester tester, String key) => tester.widget<Text>(_key(key)).data!;

SendingSetup _setup() => SendingSetup.fromJson({'provider_available': true});

void main() {
  testWidgets('lists statuses, never calls queued "delivered", and keeps exempt customers unselectable',
      (tester) async {
    final backend = _Backend()..status['a'] = 'queued';
    await _open(tester, backend);
    expect(_text(tester, 'customer-status-a'), startsWith('Queued (delivery not confirmed)'));
    expect(_text(tester, 'customer-status-b'), startsWith('Failed'));
    expect(find.text('Outside the 24 hour window.'), findsOneWidget);
    expect(tester.widget<Checkbox>(_key('select-customer-x')).onChanged, isNull);
    expect(_key('preview-x'), findsNothing);
    expect(backend.writes, isEmpty);
  });

  testWidgets('preview shows the report; editing saves wording only and shows the new preview', (tester) async {
    final backend = _Backend();
    await _open(tester, backend);
    await _tap(tester, _key('preview-a'));
    expect(_text(tester, 'report-customer'), 'AMY');
    expect(_text(tester, 'report-destination'), '+919000000001');
    expect(_text(tester, 'figure-payable_bonus'), '₹30.00');

    await _tap(tester, _key('report-edit'));
    await tester.enterText(_key('edit-message'), 'Dear Amy');
    await _tap(tester, _key('edit-cancel'));
    expect(backend.writes, isEmpty);

    await _tap(tester, _key('report-edit'));
    await tester.enterText(_key('edit-message'), 'Dear Amy');
    await _tap(tester, _key('line-personal_adjustment'));
    await _tap(tester, _key('edit-save'));
    expect(backend.bodies['/reports/r1/customer-reports/a']!.keys.toSet(), {'title', 'message', 'note', 'shown_rows'});
    expect(_text(tester, 'report-text'), startsWith('Dear Amy'));
    expect(_key('figure-personal_adjustment'), findsNothing);
  });

  testWidgets('a send needs confirmation, shows what goes where, and a resend must be ticked', (tester) async {
    final backend = _Backend();
    await _open(tester, backend);
    await _tap(tester, _key('send-a'));
    expect(_key('send-confirm'), findsOneWidget);
    expect(find.text('To: +919000000001'), findsOneWidget);
    expect(find.text('Channel: WhatsApp text message'), findsOneWidget);
    await _tap(tester, find.text('Cancel'));
    expect(backend.writes, isEmpty);

    await _tap(tester, _key('report-send'));
    await _tap(tester, _key('send-confirm-yes'));
    final sent = backend.bodies['/reports/r1/customer-reports/a/send']!;
    expect((sent['channel'], sent['preview_hash'], sent['resend']), ('text', 'h-Hi AMY', false));
    expect(sent.containsKey('destination'), isFalse);
    expect(_text(tester, 'report-result'), 'Queued (delivery not confirmed)');

    await _tap(tester, _key('report-send'));
    expect(tester.widget<FilledButton>(_key('send-confirm-yes')).onPressed, isNull);
    await _tap(tester, _key('send-again'));
    expect(tester.widget<FilledButton>(_key('send-confirm-yes')).onPressed, isNotNull);
    expect(tester.widget<ChoiceChip>(_key('channel-document')).onSelected, isNull); // PDF not yet proven
  });

  testWidgets('manual sharing records "opened" and opens the saved number', (tester) async {
    final backend = _Backend();
    await _open(tester, backend);
    Uri? opened;
    showCustomerReport(tester.element(_key('customer-list')),
        reportId: 'r1',
        userId: 'a',
        setup: _setup(),
        opener: (u) async {
          opened = u;
          return true;
        });
    await tester.pumpAndSettle();
    await _tap(tester, _key('report-manual'));
    expect(backend.writes, ['POST /reports/r1/customer-reports/a/opened']);
    expect(opened!.toString(), startsWith('https://wa.me/919000000001?text=Hi%20AMY'));
    expect(_text(tester, 'report-result'), contains('cannot tell whether it was sent'));
  });

  testWidgets('bulk: select, deselect, review the summary, confirm, and see partial failure', (tester) async {
    final backend = _Backend();
    await _open(tester, backend);
    await _tap(tester, _key('customer-select-all'));
    expect(_text(tester, 'customer-selected-count'), '2 selected'); // never the exempt one
    await _tap(tester, _key('select-customer-b'));
    expect(_text(tester, 'customer-selected-count'), '1 selected');
    await _tap(tester, _key('select-customer-b'));
    expect(backend.writes, isEmpty); // selecting is not approving and saves nothing

    await _tap(tester, _key('customer-bulk-send'));
    expect(_text(tester, 'bulk-selected'), 'Selected: 2');
    expect(_text(tester, 'bulk-eligible'), 'Eligible recipients: 2');
    expect(tester.widget<FilledButton>(_key('bulk-confirm')).onPressed, isNull);
    await _tap(tester, _key('bulk-reviewed'));
    await _tap(tester, _key('bulk-confirm'));
    expect(backend.bodies['/reports/r1/customer-reports/bulk']!['items'], [
      {'user_id': 'a', 'preview_hash': 'ha'},
      {'user_id': 'b', 'preview_hash': 'hb'},
    ]);
    expect(_text(tester, 'bulk-queued'), 'Queued: 1 (delivery not confirmed)');
    expect(_text(tester, 'bulk-failed'), 'Failed: 1');
    expect(find.text('BO: Failed'), findsOneWidget);
  });

  testWidgets('only the failed can be selected again', (tester) async {
    await _open(tester, _Backend());
    await _tap(tester, _key('customer-select-failed'));
    expect(_text(tester, 'customer-selected-count'), '1 selected');
    expect(tester.widget<Checkbox>(_key('select-customer-b')).value, isTrue);
  });

  for (final width in [320.0, 430.0]) {
    testWidgets('fits a ${width.toInt()}px phone with large text', (tester) async {
      await _open(tester, _Backend(), size: Size(width, 740), scale: 1.4);
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(_key('preview-a'), 150,
          scrollable: find.descendant(of: _key('customer-list'), matching: find.byType(Scrollable)).first);
      await _tap(tester, _key('preview-a'));
      await tester.drag(_key('report-scroll'), const Offset(0, -1500));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
