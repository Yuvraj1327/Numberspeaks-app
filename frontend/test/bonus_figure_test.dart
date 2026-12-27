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
import 'package:provider/provider.dart';

// The user card's bonus figure: "Transferred" for a payment recorded for that user and week, otherwise
// "Transferable" (approved Default Bonus, or 0) in weeks under the Bonus Approval rule.

class _Backend implements HttpClientAdapter {
  _Backend({this.ruleApplies = true, this.paid = const {}});

  final bool ruleApplies;

  /// Recorded payments by report id, then user id.
  final Map<String, Map<String, num>> paid;
  final ticked = <String>{};
  final writes = <String>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async {
    Object body = <String, Object>{};
    if (o.method != 'GET') writes.add('${o.method} ${o.path}');
    if (o.path.endsWith('/user-table/selection')) {
      final sent = (o.data as Map).cast<String, dynamic>();
      final ids = (sent['user_ids'] as List).cast<String>();
      sent['selected'] == true ? ticked.addAll(ids) : ticked.removeAll(ids);
      body = {'user_ids': ticked.toList()};
    } else if (o.path.endsWith('/user-table')) {
      final report = o.path.split('/')[2];
      body = {
        'report_id': report,
        'status': 'completed',
        'master_imported': true,
        'approval_rule_applies': ruleApplies,
        'columns': <Object>[],
        'rows': [
          for (final (id, bonus) in [('a', 100), ('b', 300)])
            {
              'user_id': id,
              'username': id.toUpperCase(),
              'surplus_status': 'ok',
              'default_bonus': bonus,
              'ledger_flags': <String>[],
              'transferred_bonus': paid[report]?[id],
            }
        ],
        'selected_user_ids': ticked.toList(),
      };
    }
    return ResponseBody.fromString(jsonEncode(body), 200, headers: {
      Headers.contentTypeHeader: ['application/json']
    });
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _pump(WidgetTester tester, _Backend backend, {String report = 'r1', Size size = const Size(360, 780)}) async {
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
    child: MaterialApp(theme: AppTheme.light, home: UserTableScreen(key: ValueKey(report), reportId: report)),
  ));
  await tester.pumpAndSettle();
}

Finder _inRow(String id, String text) =>
    find.descendant(of: find.byKey(Key('user-row-$id')), matching: find.text(text));

void _expectRow(WidgetTester tester, String id, String caption, String amount) {
  expect(_inRow(id, caption), findsOneWidget, reason: '$id $caption');
  expect(_inRow(id, caption == 'Transferred' ? 'Transferable' : 'Transferred'), findsNothing, reason: id);
  expect(tester.widget<Text>(find.byKey(Key('bonus-figure-$id'))).data, amount, reason: id);
}

Future<void> _tick(WidgetTester tester, String id) async {
  await tester.ensureVisible(find.byKey(Key('check-$id')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(Key('check-$id')));
  await tester.pumpAndSettle();
  // Let the "approval saved" message leave: it covers the bottom of a phone screen.
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

void main() {
  for (final (layout, size) in [('phone', const Size(360, 780)), ('wide', const Size(1400, 900))]) {
    testWidgets('$layout: unpaid shows Transferable, 0 until ticked, then the Default Bonus', (tester) async {
      final backend = _Backend();
      await _pump(tester, backend, size: size);
      _expectRow(tester, 'a', 'Transferable', '₹0.00');
      await _tick(tester, 'b');
      _expectRow(tester, 'b', 'Transferable', '₹300.00');
      _expectRow(tester, 'a', 'Transferable', '₹0.00');
      await _tick(tester, 'b');
      _expectRow(tester, 'b', 'Transferable', '₹0.00');
      expect(backend.writes.toSet(), {'PUT /reports/r1/user-table/selection'}); // no payment is written
    });

    testWidgets('$layout: a recorded payment shows Transferred with that amount, ticked or not', (tester) async {
      await _pump(tester, _Backend(paid: {'r1': {'a': 75}}), size: size);
      _expectRow(tester, 'a', 'Transferred', '75');
      _expectRow(tester, 'b', 'Transferable', '₹0.00');
      await _tick(tester, 'a');
      _expectRow(tester, 'a', 'Transferred', '75');
    });
  }

  testWidgets('a payment in one week does not change another week', (tester) async {
    final backend = _Backend(paid: {'r1': {'a': 100}})..ticked.add('a');
    await _pump(tester, backend);
    _expectRow(tester, 'a', 'Transferred', '100');
    await _pump(tester, backend, report: 'r2');
    _expectRow(tester, 'a', 'Transferable', '₹100.00');
  });

  testWidgets('a recorded 0 is not a payment', (tester) async {
    await _pump(tester, _Backend(paid: {'r1': {'a': 0}})..ticked.add('a'));
    _expectRow(tester, 'a', 'Transferable', '₹100.00');
  });

  testWidgets('a week before the start week keeps Transferred and the recorded value only', (tester) async {
    await _pump(tester, _Backend(ruleApplies: false, paid: {'r1': {'b': 50}})..ticked.add('a'));
    expect(_inRow('a', 'Transferred'), findsOneWidget);
    expect(_inRow('a', 'Transferable'), findsNothing);
    expect(find.byKey(const Key('bonus-figure-a')), findsNothing); // a dash, as before
    _expectRow(tester, 'b', 'Transferred', '50');
  });
}
