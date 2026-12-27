import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:numberspeaks_app/core/api_client.dart';
import 'package:numberspeaks_app/core/app_theme.dart';
import 'package:numberspeaks_app/repositories/report_repository.dart';
import 'package:numberspeaks_app/screens/exempted_ids_screen.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:provider/provider.dart';

// The Exempted IDs screen: add / change / remove with a confirmation, search, history. (What the RM Report shows is
// decided by the backend and tested there: tests/test_rm_exemptions.py.)

class _Backend implements HttpClientAdapter {
  final entries = <Map<String, dynamic>>[
    {'user_id': 'u1', 'username': '938MARUTHI', 'exemption_type': 'bonus'},
    {'user_id': 'u2', 'username': '938MARUTHI4777', 'exemption_type': 'both', 'reason': 'owner'},
  ];
  final writes = <String>[];
  final bodies = <Object?>[];
  bool refuseAdd = false;

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async {
    Object body = <String, Object>{};
    var status = 200;
    if (o.method != 'GET') {
      writes.add('${o.method} ${o.path}');
      bodies.add(o.data);
    }
    if (o.path == '/rm-exemptions/history') {
      body = [
        {'action': 'added', 'username': '938MARUTHI', 'new_type': 'bonus', 'at': '2026-10-01T10:00:00+05:30'}
      ];
    } else if (o.path == '/rm-exemptions' && o.method == 'GET') {
      body = entries;
    } else if (o.path == '/rm-exemptions' && refuseAdd) {
      status = 422;
      body = {'detail': "No user with exactly the ID 'NOBODY'. Check the spelling."};
    }
    return ResponseBody.fromString(jsonEncode(body), status, headers: {
      Headers.contentTypeHeader: ['application/json']
    });
  }

  @override
  void close({bool force = false}) {}
}

Future<_Backend> _open(WidgetTester tester, {Size size = const Size(390, 844)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final backend = _Backend();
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
    child: MaterialApp(theme: AppTheme.light, home: const ExemptedIdsScreen()),
  ));
  await tester.pumpAndSettle();
  return backend;
}

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.ensureVisible(find.byKey(Key(key)));
  await tester.tap(find.byKey(Key(key)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('lists the exempted IDs with type, reason and history', (tester) async {
    await _open(tester);
    expect(find.text('938MARUTHI'), findsOneWidget);
    expect(find.text('Bonus Exempt'), findsOneWidget);
    expect(find.text('Reason: owner'), findsOneWidget);
    expect(find.textContaining('938MARUTHI added as Bonus Exempt'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search narrows the list and keeps similar IDs separate', (tester) async {
    await _open(tester);
    await tester.enterText(find.byKey(const Key('exemption-search')), '4777');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('exemption-u2')), findsOneWidget);
    expect(find.byKey(const Key('exemption-u1')), findsNothing);
  });

  testWidgets('adding needs an ID and a type, and is sent only after confirmation', (tester) async {
    final backend = await _open(tester);
    await _tap(tester, 'exemption-add');
    await _tap(tester, 'exemption-save');
    expect(find.text('Enter the user ID.'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('exemption-username')), 'UC');
    await _tap(tester, 'exemption-save');
    expect(find.text('Choose an exemption type.'), findsOneWidget);
    await _tap(tester, 'exemption-choice-customer_report');
    await _tap(tester, 'exemption-save');
    expect(find.byKey(const Key('exemption-confirm')), findsOneWidget);
    expect(backend.writes, isEmpty);
    await _tap(tester, 'exemption-confirm-yes');
    expect(backend.writes, ['POST /rm-exemptions']);
    expect(backend.bodies.single, {'username': 'UC', 'exemption_type': 'customer_report'});
  });

  testWidgets('a refused ID shows the server message', (tester) async {
    final backend = await _open(tester);
    backend.refuseAdd = true;
    await _tap(tester, 'exemption-add');
    await tester.enterText(find.byKey(const Key('exemption-username')), 'NOBODY');
    await _tap(tester, 'exemption-choice-bonus');
    await _tap(tester, 'exemption-save');
    await _tap(tester, 'exemption-confirm-yes');
    expect(find.textContaining('No user with exactly the ID'), findsOneWidget);
  });

  testWidgets('changing the type is confirmed, and cancelling sends nothing', (tester) async {
    final backend = await _open(tester);
    await _tap(tester, 'exemption-change-u1');
    await _tap(tester, 'exemption-choice-both');
    await _tap(tester, 'exemption-save');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(backend.writes, isEmpty);

    await _tap(tester, 'exemption-change-u1');
    await _tap(tester, 'exemption-choice-both');
    await _tap(tester, 'exemption-save');
    await _tap(tester, 'exemption-confirm-yes');
    expect(backend.writes, ['PUT /rm-exemptions/u1']);
    expect(backend.bodies.single, {'exemption_type': 'both'});
  });

  testWidgets('removing is confirmed and carries the reason', (tester) async {
    final backend = await _open(tester, size: const Size(320, 568));
    await _tap(tester, 'exemption-remove-u1');
    await tester.enterText(find.byKey(const Key('exemption-reason')), 'back & active');
    expect(backend.writes, isEmpty);
    await _tap(tester, 'exemption-remove-yes');
    expect(backend.writes, ['DELETE /rm-exemptions/u1?reason=back+%26+active']);
    expect(tester.takeException(), isNull);
  });
}
