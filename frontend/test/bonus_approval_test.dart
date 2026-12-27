import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:numberspeaks_app/core/api_client.dart';
import 'package:numberspeaks_app/core/app_theme.dart';
import 'package:numberspeaks_app/repositories/report_repository.dart';
import 'package:numberspeaks_app/screens/user_table_screen.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:numberspeaks_app/widgets/approval_rule_card.dart';
import 'package:provider/provider.dart';

// Bonus approval: the checkbox, the Transferable Bonus tab and the start week of the approval rule.

class _Backend implements HttpClientAdapter {
  final ticked = <String>{};
  final writes = <String, Object?>{};
  String? startsOn;
  bool ruleApplies = true;
  bool failPreview = false;

  static Map<String, dynamic> _row(String id) => {
        'user_id': id,
        'username': id.toUpperCase(),
        'surplus_status': 'ok',
        'default_bonus': 100,
        'ledger_flags': <String>[],
      };

  Map<String, dynamic> _preview() {
    final lines = [
      if (ticked.contains('a')) {'user_id': 'a', 'username': 'A', 'default_bonus': 100, 'actual_transferred': 60},
      if (ticked.contains('b')) {'user_id': 'b', 'username': 'B', 'default_bonus': 300},
      if (ticked.contains('h')) {'user_id': 'h', 'username': 'HIDDEN', 'default_bonus': 150},
    ];
    return {
      'week_label': 'Week 41',
      'period_start': '2026-10-05',
      'period_end': '2026-10-11',
      'lines': lines,
      'hidden_users': [
        {'user_id': 'h', 'username': 'HIDDEN', 'default_bonus': 150, 'approved': ticked.contains('h')}
      ],
      'user_count': lines.length,
      'total_amount': lines.fold<num>(0, (sum, l) => sum + (l['default_bonus'] as num)),
    };
  }

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async {
    Object body = <String, Object>{};
    var status = 200;
    if (o.method != 'GET') writes['${o.method} ${o.path}'] = o.data;
    if (o.path.endsWith('/user-table/selection')) {
      final sent = (o.data as Map).cast<String, dynamic>();
      final ids = (sent['user_ids'] as List).cast<String>();
      sent['selected'] == true ? ticked.addAll(ids) : ticked.removeAll(ids);
      body = {'user_ids': ticked.toList()};
    } else if (o.path.endsWith('/user-table')) {
      body = {
        'report_id': 'r1',
        'status': 'completed',
        'master_imported': true,
        'approval_rule_applies': ruleApplies,
        'columns': <Object>[],
        'rows': [_row('a'), _row('b')],
        'selected_user_ids': ticked.toList(),
      };
    } else if (o.path.endsWith('/transferable-bonus/preview')) {
      if (failPreview) status = 503;
      body = failPreview ? {'detail': 'Server unavailable'} : _preview();
    } else if (o.path == '/rm-surplus/approval-rule') {
      if (o.method == 'PUT') startsOn = (o.data as Map)['starts_on'] as String?;
      body = {'starts_on': startsOn};
    } else if (o.path == '/rm-surplus/approval-rule/preview') {
      body = {
        'weeks': [
          {
            'week_label': 'Week 41',
            'approved': 1,
            'not_approved': 2,
            'old_closing_total': 900,
            'new_closing_total': 700,
            'changed': <Object>[{}, {}],
          }
        ]
      };
    }
    return ResponseBody.fromString(jsonEncode(body), status, headers: {
      Headers.contentTypeHeader: ['application/json']
    });
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _pump(WidgetTester tester, _Backend backend, Widget home, {Size size = const Size(800, 1200), double scale = 1}) async {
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
      home: home,
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Finder _key(String key) => find.byKey(Key(key));

String _text(WidgetTester tester, String key) => tester.widget<Text>(_key(key)).data!;

const _screen = UserTableScreen(reportId: 'r1');
const _card = Scaffold(body: SingleChildScrollView(child: ApprovalRuleCard()));

void main() {
  testWidgets('the tab lists approved users with transfer status, and hidden users are approved there', (tester) async {
    final backend = _Backend()..ticked.addAll(['a', 'b']);
    await _pump(tester, backend, _screen);
    await _tap(tester, _key('tab-transferable'));

    expect(_text(tester, 'transferable-count'), '2 approved users');
    expect(_text(tester, 'transferable-total'), contains('400'));
    expect(find.textContaining('Approved · Transferred '), findsOneWidget);
    expect(find.text('Approved · Transfer not recorded'), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(_key('hidden-approve-h')).value, isFalse);
    expect(backend.writes, isEmpty); // looking changes nothing

    await _tap(tester, _key('hidden-approve-h'));
    expect(backend.writes.keys, ['PUT /reports/r1/user-table/selection']);
    expect(_text(tester, 'transferable-count'), '3 approved users');
    expect(_text(tester, 'transferable-total'), contains('550'));
  });

  testWidgets('the tab follows an approval made in the Users tab', (tester) async {
    final backend = _Backend();
    await _pump(tester, backend, _screen);
    await _tap(tester, _key('tab-transferable'));
    expect(_key('transferable-empty'), findsOneWidget);
    expect(tester.widget<FilledButton>(_key('transferable-generate')).onPressed, isNull);

    await _tap(tester, _key('tab-users'));
    await _tap(tester, _key('check-a'));
    await _tap(tester, _key('tab-transferable'));
    expect(_text(tester, 'transferable-count'), '1 approved user');
    expect(_text(tester, 'transferable-total'), contains('100'));
  });

  testWidgets('a list that cannot be loaded shows no invented figures and can be retried', (tester) async {
    final backend = _Backend()
      ..ticked.add('a')
      ..failPreview = true;
    await _pump(tester, backend, _screen);
    await _tap(tester, _key('tab-transferable'));
    expect(_key('transferable-error'), findsOneWidget);
    expect(_key('transferable-total'), findsNothing);

    backend.failPreview = false;
    await _tap(tester, find.text('Try again'));
    expect(_text(tester, 'transferable-total'), contains('100'));
  });

  testWidgets('cancelling a bulk approval saves nothing', (tester) async {
    final backend = _Backend();
    await _pump(tester, backend, _screen);
    await _tap(tester, _key('select-all-filtered'));
    expect(_key('approval-confirm'), findsOneWidget);
    await _tap(tester, find.text('Cancel'));
    expect(backend.writes, isEmpty);
    expect(tester.widget<Checkbox>(_key('check-a')).value, isFalse);
  });

  for (final applies in [true, false]) {
    testWidgets('the note says ${applies ? 'that approval drives the surplus' : 'that the rule does not apply to this week'}',
        (tester) async {
      await _pump(tester, _Backend()..ruleApplies = applies, _screen);
      expect(_text(tester, 'approval-rule-note'), contains(applies ? 'add to the surplus' : 'does not apply'));
    });
  }

  testWidgets('the rule is switched on only after the old and new totals are shown, and can be switched off',
      (tester) async {
    final backend = _Backend();
    await _pump(tester, backend, _card);
    expect(_text(tester, 'approval-rule-state'), 'Not switched on');

    await _tap(tester, _key('approval-rule-set'));
    await _tap(tester, find.text('OK')); // the date picker
    expect(_key('approval-preview'), findsOneWidget);
    expect(find.textContaining('900'), findsOneWidget);
    expect(find.text('1 approved, 2 not approved, 2 users change'), findsOneWidget);
    await _tap(tester, find.text('Cancel'));
    expect(backend.writes, isEmpty);

    await _tap(tester, _key('approval-rule-set'));
    await _tap(tester, find.text('OK'));
    await _tap(tester, _key('approval-preview-confirm'));
    expect(backend.startsOn, isNotNull);
    expect(_text(tester, 'approval-rule-state'), 'Applies to weeks from ${backend.startsOn}');

    await _tap(tester, _key('approval-rule-off'));
    await _tap(tester, _key('approval-rule-off-yes'));
    expect(backend.startsOn, isNull);
    expect(_text(tester, 'approval-rule-state'), 'Not switched on');
  });

  for (final width in [320.0, 430.0]) {
    testWidgets('the Transferable Bonus tab fits a ${width.toInt()}px phone with large text', (tester) async {
      final backend = _Backend()..ticked.addAll(['a', 'b']);
      await _pump(tester, backend, _screen, size: Size(width, 700), scale: 1.4);
      await _tap(tester, _key('tab-transferable'));
      await tester.drag(_key('transferable-lines'), const Offset(0, -1000));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
