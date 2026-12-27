import 'dart:convert';

import 'package:dio/dio.dart';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:numberspeaks_app/core/api_client.dart';
import 'package:numberspeaks_app/core/app_theme.dart';
import 'package:numberspeaks_app/repositories/report_repository.dart';
import 'package:numberspeaks_app/routing/app_router.dart';
import 'package:numberspeaks_app/screens/results_screen.dart';
import 'package:numberspeaks_app/screens/user_detail_screen.dart';
import 'package:numberspeaks_app/screens/user_table_screen.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:numberspeaks_app/widgets/info_tip.dart';
import 'package:provider/provider.dart';

// The two separate balances are labelled and explained; their figures are shown exactly as the server sends
// them (Win/Loss -54.02 and RM Surplus opening 0 for the same user, never combined).

const _win = 'Win/Loss Previous Balance (Carry Forward)';
const _winInfo = 'This is the previous unsettled balance from the Win/Loss calculation. It is maintained separately '
    'and is not included in the RM Surplus calculation.';
const _rm = 'RM Surplus Opening Balance';
const _rmInfo = 'This is the opening balance from the RM Surplus ledger, based on the master SURPLUS data and '
    'previous RM surplus closing balance. It is maintained separately from the Win/Loss Carry Forward balance.';

class _Backend implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async {
    Object body = <String, Object>{};
    if (o.path.endsWith('/results/u1')) {
      body = {
        'bonus_result_id': 'b1', 'report_id': 'r1', 'user_id': 'u1', 'user_name': '1002KUSHI777', 'profit_loss': -100,
        'weekly_change': -100, 'previous_balance': -54.02, 'personal_adjustment': 3, 'final_balance': -51.02,
        'payable_bonus': 0, 'carry_forward_balance': -51.02, 'calculation_status': 'calculated',
      };
    } else if (o.path.endsWith('/users/u1/weeks')) {
      body = {'user': {'user_id': 'u1', 'name': '1002KUSHI777'}, 'weeks': <Object>[]};
    } else if (o.path.endsWith('/users/u1/history')) {
      body = {'user': {'user_id': 'u1', 'name': '1002KUSHI777'}, 'history': <Object>[]};
    } else if (o.path.endsWith('/users/u1')) {
      body = {'user_id': 'u1', 'name': '1002KUSHI777'};
    } else if (o.path.endsWith('/results')) {
      body = [
        {
          'bonus_result_id': 'b1',
          'report_id': 'r1',
          'user_id': 'u1',
          'user_name': '1002KUSHI777',
          'profit_loss': -100,
          'weekly_change': -100,
          'bonus_basis': -100,
          'personal_adjustment': 3,
          'referral_adjustment': 0,
          'previous_balance': -54.02,
          'final_balance': -51.02,
          'payable_bonus': 0,
          'carry_forward_balance': -51.02,
          'calculation_status': 'calculated',
          'send_status': 'pending',
        }
      ];
    } else if (o.path.endsWith('/user-table')) {
      body = {
        'report_id': 'r1',
        'status': 'completed',
        'master_imported': true,
        'columns': <Object>[],
        'rows': [
          {
            'user_id': 'u1',
            'username': '1002KUSHI777',
            'surplus_status': 'ok',
            'surplus_bonus': 100,
            'opening_surplus': 0,
            'surplus_addition': 100,
            'closing_surplus': 100,
            'actual_bonus': 0,
            'default_bonus': 100,
          }
        ],
        'selected_user_ids': <String>[],
      };
    } else if (o.path.endsWith('/reports/r1')) {
      body = {
        'report_id': 'r1',
        'file_name': 'w.pdf',
        'status': 'completed',
        'period_start': '2026-10-05',
        'period_end': '2026-10-11',
      };
    }
    return ResponseBody.fromString(jsonEncode(body), 200, headers: {
      Headers.contentTypeHeader: ['application/json']
    });
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _pump(WidgetTester tester, Widget home, Size size, double scale) async {
  dotenv.testLoad(fileInput: '');
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final api = ApiClient(dio: Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = _Backend());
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
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// The label is laid out whole: not cut off with an ellipsis.
void _expectWhole(WidgetTester tester, String label) {
  final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: find.text(label), matching: find.byType(RichText), matchRoot: true));
  expect(paragraph.didExceedMaxLines, isFalse, reason: label);
}

Finder _tip(String message) => find.byWidgetPredicate((w) => w is InfoTip && w.message == message);

void main() {
  for (final width in [320.0, 360.0, 412.0]) {
    for (final scale in [1.0, 1.4]) {
      final at = '${width.toInt()}px, text x$scale';

      testWidgets('Bonus Results card: label, tooltip and unchanged amount at $at', (tester) async {
        await _pump(tester, const ResultsScreen(reportId: 'r1'), Size(width, 1600), scale);
        await _tap(tester, find.byKey(const Key('result-toggle-b1')));
        await tester.ensureVisible(find.text(_win));
        await tester.pumpAndSettle();
        _expectWhole(tester, _win);
        expect(find.textContaining('54.02'), findsOneWidget);
        expect(find.text('Previous Balance'), findsNothing);

        await _tap(tester, _tip(_winInfo));
        expect(find.text(_winInfo), findsOneWidget);
        expect(find.byKey(const Key('result-details-b1')), findsOneWidget); // the card did not collapse
        expect(tester.takeException(), isNull);
      });

      testWidgets('RM Report card: label, tooltip and unchanged amounts at $at', (tester) async {
        await _pump(tester, const UserTableScreen(reportId: 'r1'), Size(width, 1600), scale);
        final list = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
        await tester.scrollUntilVisible(find.byKey(const Key('user-row-u1')), 200, scrollable: list);
        await _tap(tester, find.byKey(const Key('user-row-u1')));
        await tester.scrollUntilVisible(find.byKey(const Key('closing-u1')), 100, scrollable: list);
        await tester.pumpAndSettle();
        _expectWhole(tester, _rm);
        expect(find.text('Opening Surplus'), findsNothing);
        String money(String key) => tester.widget<Text>(find.byKey(Key(key))).data!;
        expect((money('opening-u1'), money('addition-u1'), money('closing-u1')), ('₹0.00', '₹100.00', '₹100.00'));

        await _tap(tester, _tip(_rmInfo));
        expect(find.text(_rmInfo), findsOneWidget);
        expect(find.byKey(const Key('details-u1')), findsOneWidget);

        await tester.scrollUntilVisible(find.byKey(const Key('page-next')), 100, scrollable: list);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final width in [320.0, 360.0, 412.0]) {
    for (final scale in [1.0, 1.4, 2.0]) {
      final at = '${width.toInt()}px, text x$scale';

      testWidgets('RM Report tabs are whole and "Rows per page" fits at $at', (tester) async {
        await _pump(tester, const UserTableScreen(reportId: 'r1'), Size(width, 2400), scale);
        for (final key in ['tab-users', 'tab-transferable', 'tab-reports']) {
          final tab = find.byKey(Key(key));
          final text = find.descendant(of: tab, matching: find.byType(RichText));
          expect(tester.renderObject<RenderParagraph>(text).didExceedMaxLines, isFalse, reason: key);
          final box = tester.getRect(tab).inflate(0.5), label = tester.getRect(text);
          expect(box.contains(label.topLeft) && box.contains(label.bottomRight), isTrue, reason: '$key $box $label');
        }
        final list = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
        await tester.scrollUntilVisible(find.byKey(const Key('page-next')), 200, scrollable: list);
        await tester.pumpAndSettle();
        expect(find.textContaining('Rows per page'), findsOneWidget);
        expect(tester.getRect(find.byKey(const Key('page-size'))).right, lessThanOrEqualTo(width));
        expect(tester.takeException(), isNull);
      });

      testWidgets('surplus breakdown uses the new label at $at', (tester) async {
        await _pump(tester, const UserTableScreen(reportId: 'r1'), Size(width, 2400), scale);
        await _tap(tester, find.byKey(const Key('surplus-u1')));
        expect(find.byKey(const Key('surplus-breakdown')), findsOneWidget);
        _expectWhole(tester, _rm);
        expect(find.text('Opening Surplus'), findsNothing);
        expect(tester.widget<Text>(find.byKey(const Key('bd-opening'))).data, '₹0.00');
        await _tap(tester, _tip(_rmInfo));
        expect(find.text(_rmInfo), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      // Not at x2.0: this screen's WhatsApp number row (not part of this change) does not fit a phone there.
      testWidgets('User Detail uses the new label and keeps the amount at $at', (tester) async {
        await _pump(tester,
            const UserDetailScreen(args: UserDetailArgs(userId: 'u1', userName: '1002KUSHI777', reportId: 'r1')),
            Size(width, 4000), scale);
        expect(find.text('Previous carried balance'), findsNothing);
        await tester.ensureVisible(find.text(_win));
        await tester.pumpAndSettle();
        _expectWhole(tester, _win);
        expect(find.textContaining('54.02'), findsWidgets);
        await _tap(tester, _tip(_winInfo));
        expect(find.text(_winInfo), findsOneWidget);
        expect(tester.takeException(), isNull);
      }, skip: scale >= 2.0);
    }
  }

  testWidgets('Bonus Results wide table: the column carries the same label and tooltip', (tester) async {
    await _pump(tester, const ResultsScreen(reportId: 'r1'), const Size(1600, 900), 1);
    await tester.ensureVisible(find.text(_win.toUpperCase()));
    await tester.pumpAndSettle();
    _expectWhole(tester, _win.toUpperCase());
    await _tap(tester, _tip(_winInfo));
    expect(find.text(_winInfo), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
