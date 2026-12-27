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
import 'package:numberspeaks_app/widgets/default_bonus_card.dart';
import 'package:provider/provider.dart';

// Default Bonus Fixing (Global Default) and the Global / Individual Override indicators of the RM Report.

class _Backend implements HttpClientAdapter {
  double global = 100;
  bool fail = false;
  final puts = <Map<String, dynamic>>[];

  static Map<String, dynamic> _row(String id, double bonus, bool edited) => {
        'user_id': id,
        'username': id.toUpperCase(),
        'surplus_status': 'ok',
        'surplus_bonus': 40,
        'opening_surplus': 0,
        'surplus_addition': 40,
        'closing_surplus': 40,
        'actual_bonus': 60,
        'default_bonus': bonus,
        'default_bonus_edited': edited,
        'ledger_flags': <String>[],
      };

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async {
    Object body = <String, Object>{};
    var status = 200;
    if (o.path == '/rm-surplus/default-bonus') {
      if (fail) {
        status = 503;
        body = {'detail': 'Server unavailable'};
      } else {
        if (o.method == 'PUT') {
          final sent = (o.data as Map).cast<String, dynamic>();
          puts.add(sent);
          global = (sent['default_bonus'] as num).toDouble();
        }
        body = {'default_bonus': global, 'minimum': 100};
      }
    } else if (o.path.endsWith('/user-table')) {
      body = {
        'report_id': 'r1',
        'status': 'completed',
        'master_imported': true,
        'columns': <Object>[],
        'rows': [_row('a', 100, false), _row('b', 300, true)],
        'selected_user_ids': <String>[],
      };
    }
    return ResponseBody.fromString(jsonEncode(body), status, headers: {
      Headers.contentTypeHeader: ['application/json']
    });
  }

  @override
  void close({bool force = false}) {}
}

Widget _app(_Backend backend, Widget home) {
  final api = ApiClient(dio: Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = backend);
  return ChangeNotifierProvider<ReportRepository>(
    create: (_) => ReportRepository(
      reportsApi: ReportsApiService(api),
      bonusApi: BonusApiService(api),
      referralsApi: ReferralsApiService(api),
      usersApi: UsersApiService(api),
      settingsApi: SettingsApiService(api),
      whatsappApi: WhatsAppApiService(api),
    ),
    child: MaterialApp(theme: AppTheme.light, home: home),
  );
}

const _card = Scaffold(body: SingleChildScrollView(child: DefaultBonusCard()));

String _amount(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('global-default-amount'))).data!;

Future<void> _enter(WidgetTester tester, String value) async {
  await tester.tap(find.byKey(const Key('global-default-edit')));
  await tester.pumpAndSettle();
  await tester.enterText(find.byKey(const Key('global-default-field')), value);
  await tester.tap(find.byKey(const Key('global-default-save')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows the current amount, and saves a new one only after confirmation', (tester) async {
    final backend = _Backend();
    await tester.pumpWidget(_app(backend, _card));
    await tester.pumpAndSettle();
    expect(_amount(tester), contains('100'));

    await _enter(tester, '300');
    expect(find.byKey(const Key('global-default-confirm')), findsOneWidget);
    expect(backend.puts, isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(backend.puts, isEmpty);
    expect(_amount(tester), contains('100'));

    await _enter(tester, '300');
    await tester.tap(find.byKey(const Key('global-default-confirm-save')));
    await tester.pumpAndSettle();
    expect(backend.puts.single, {'default_bonus': 300.0});
    expect(_amount(tester), contains('300'));
    expect(find.textContaining('Global Default Bonus saved'), findsOneWidget);
  });

  for (final bad in ['0', '-200', '99', 'abc', '', 'NaN', 'Infinity', '10000001']) {
    testWidgets('refuses "$bad" before anything is sent', (tester) async {
      final backend = _Backend();
      await tester.pumpWidget(_app(backend, _card));
      await tester.pumpAndSettle();
      await _enter(tester, bad);
      expect(find.text('Enter an amount of at least ₹100.'), findsOneWidget);
      expect(backend.puts, isEmpty);
    });
  }

  testWidgets('a load failure shows no invented amount and can be retried', (tester) async {
    final backend = _Backend()..fail = true;
    await tester.pumpWidget(_app(backend, _card));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('global-default-amount')), findsNothing);
    backend.fail = false;
    await tester.tap(find.byKey(const Key('global-default-retry')));
    await tester.pumpAndSettle();
    expect(_amount(tester), contains('100'));
  });

  Future<void> openTable(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(_Backend(), const UserTableScreen(reportId: 'r1')));
    await tester.pumpAndSettle();
  }

  testWidgets('the wide RM table marks each user as Global or Override', (tester) async {
    await openTable(tester, const Size(1400, 900));
    String source(String id) => tester.widget<Text>(find.byKey(Key('default-source-$id'))).data!;
    expect(source('a'), 'Global');
    expect(source('b'), 'Override');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the phone cards name the source of the Default Bonus', (tester) async {
    await openTable(tester, const Size(390, 844));
    // Checked as each card opens: an earlier card can scroll out of the lazily built list.
    for (final (id, label) in [('a', 'Default Bonus · Global Default'), ('b', 'Default Bonus · Individual Override')]) {
      await tester.ensureVisible(find.byKey(Key('expand-$id')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('expand-$id')));
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });
}
