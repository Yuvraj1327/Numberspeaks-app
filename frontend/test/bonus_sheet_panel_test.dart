import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:numberspeaks_app/core/app_theme.dart';
import 'package:numberspeaks_app/models/bonus_result.dart';
import 'package:numberspeaks_app/models/user_profile.dart';
import 'package:numberspeaks_app/widgets/bonus_sheet_panel.dart';

/// Reference sheet: client 996, own L.B 120, R.B 12,202 (809 -> 9, 893 -> 12,192), T.B 12,322,
/// previous LR bonus 14,136, surplus 1,814, 100 coins transferred.
Map<String, dynamic> sheet996({Object? transferred = 100}) => {
      'bonus_result_id': 'b1',
      'report_id': 'r1',
      'user_id': 'u1',
      'user_name': '996',
      'client_id': '996',
      'casino_pts': 0,
      'sport_pts': 0,
      'third_party_pts': 0,
      'profit_loss': -4003,
      'calculation_status': 'calculated',
      'payable_bonus': 12321.99,
      'own_lb': 120,
      'total_rb': 12202,
      'total_bonus': 12322,
      'source_own_lb': 120,
      'source_total_rb': 12202,
      'source_total_bonus': 12322,
      'import_flags': <String>[],
      'calc_flags': <String>[],
      'referral_lines': [
        {'entry_id': 'e1', 'referred_user_id': 'u2', 'referred_client_id': '809', 'rate': 0.1, 'referred_pl': -95, 'amount_source': 'manual', 'rb': 9, 'source_rb': 9},
        {'entry_id': 'e2', 'referred_user_id': 'u3', 'referred_client_id': '893', 'rate': 0.1, 'referred_pl': -121924, 'rb': 12192, 'source_rb': 12192},
      ],
      'previous_lr_bonus': 14136,
      'previous_lr_source': 'manual',
      'lr_surplus': 1814,
      'actual_transferred': transferred,
    };

Widget host(Widget child) => MaterialApp(
      theme: AppTheme.light,
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );

void main() {
  test('BonusResult parses the bonus-sheet and LR fields', () {
    final r = BonusResult.fromJson(sheet996());
    expect((r.clientId, r.ownLb, r.totalRb, r.totalBonus), ('996', 120, 12202, 12322));
    expect((r.previousLrBonus, r.lrSurplus, r.actualTransferred), (14136, 1814, 100));
    expect(r.referralLines.map((l) => '${l.label}:${l.rb}:${l.sourceRb}').toList(), ['809:9.0:9.0', '893:12192.0:12192.0']);
    expect(r.hasSheetBonus && r.hasLrLedger, isTrue);
  });

  test('a classic-format result has none of them', () {
    final r = BonusResult.fromJson({
      'bonus_result_id': 'b',
      'report_id': 'r',
      'user_id': 'u',
      'user_name': 'Amy',
      'calculation_status': 'pending',
    });
    expect((r.clientId, r.totalBonus, r.actualTransferred), (null, null, null));
    expect(r.hasSheetBonus, isFalse);
    expect(r.referralLines, isEmpty);
  });

  test('copyWith keeps the sheet figures and can set or clear the transferred coins', () {
    final r = BonusResult.fromJson(sheet996());
    final moved = r.copyWith(whatsappNumber: '919876543210');
    expect((moved.ownLb, moved.totalBonus, moved.referralLines.length, moved.actualTransferred), (120, 12322, 2, 100));
    final changed = r.copyWith(actualTransferred: 633, lrSurplus: 5);
    expect((changed.actualTransferred, changed.lrSurplus, changed.totalBonus), (633, 5, 12322));
    expect(r.copyWith(clearActualTransferred: true).actualTransferred, isNull);
  });

  test('WeekEntry and UserProfile carry the new fields', () {
    final w = WeekEntry.fromJson({
      'report_id': 'r', 'bonus_result_id': 'b', 'is_current': true, 'profit_loss': -4003,
      'personal_adjustment': 0, 'referral_adjustment': 0, 'previous_balance': 0, 'final_balance': 0,
      'payable_bonus': 0, 'carry_forward_balance': 0,
      'own_lb': 120, 'total_rb': 12202, 'total_bonus': 12322, 'previous_lr_bonus': 14136,
      'previous_lr_source': 'manual', 'lr_surplus': 1814, 'actual_transferred': 100, 'flags': ['x'],
    });
    expect((w.totalBonus, w.lrSurplus, w.actualTransferred, w.hasLr), (12322.0, 1814.0, 100.0, true));
    expect(w.flags, ['x']);
    expect(UserProfile.fromJson({'user_id': 'u', 'name': '996', 'client_id': '996'}).clientId, '996');
  });

  testWidgets('the panel shows own L.B, referral-wise R.B, total R.B, T.B and the LR figures', (tester) async {
    await tester.pumpWidget(host(BonusSheetPanel(result: BonusResult.fromJson(sheet996()), expandReferrals: true)));
    for (final text in ['OWN L.B', 'TOTAL R.B', 'TOTAL BONUS (T.B)', '120', '12,202', '12,322', 'PREVIOUS LR BONUS',
      '14,136', 'LR BONUS SURPLUS', '1,814', 'COINS TRANSFERRED', '100', 'R.N 809', 'R.B 9', 'R.N 893', 'R.B 12,192']) {
      expect(find.text(text), findsWidgets, reason: text);
    }
    expect(find.byKey(const Key('bonus-sheet-flags')), findsNothing);
  });

  testWidgets('an unrecorded transfer says so instead of showing the surplus', (tester) async {
    await tester.pumpWidget(host(BonusSheetPanel(result: BonusResult.fromJson(sheet996(transferred: null)))));
    expect(find.text('Not recorded'), findsOneWidget);
  });

  testWidgets('warnings from the import or calculation are shown', (tester) async {
    final json = sheet996()..['calc_flags'] = ['L.B on the sheet is 125 but the calculated L.B is 120.'];
    await tester.pumpWidget(host(BonusSheetPanel(result: BonusResult.fromJson(json))));
    expect(find.byKey(const Key('bonus-sheet-flags')), findsOneWidget);
    expect(find.textContaining('L.B on the sheet is 125'), findsOneWidget);
  });

  testWidgets('a read-only panel has no edit button; an editable one opens the dialog', (tester) async {
    await tester.pumpWidget(host(BonusSheetPanel(result: BonusResult.fromJson(sheet996()))));
    expect(find.byKey(const Key('edit-lr-transfer')), findsNothing);

    var opened = 0;
    await tester.pumpWidget(host(BonusSheetPanel(result: BonusResult.fromJson(sheet996()), onEditLr: () => opened++)));
    await tester.tap(find.byKey(const Key('edit-lr-transfer')));
    expect(opened, 1);
  });

  testWidgets('the dialog saves only what the admin changed, exactly as typed', (tester) async {
    final result = BonusResult.fromJson(sheet996(transferred: null));
    Map<String, dynamic>? sent;
    LrLedgerEntry? saved;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              saved = await showLrTransferDialog(context, result: result, onSave: (changes) async {
                sent = changes;
                return LrLedgerEntry(
                  reportId: 'r1', userId: 'u1', previousLrBonus: 14136, previousLrSource: 'manual',
                  totalBonus: 12322, lrSurplus: 1814, actualTransferred: changes['actual_transferred'] as double?,
                );
              });
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // Pre-filled with the current previous LR bonus; the transferred field starts empty
    // (it is NOT pre-filled with the surplus or the payable bonus).
    expect(tester.widget<TextField>(find.byKey(const Key('lr-transferred-field'))).controller!.text, '');
    expect(tester.widget<TextField>(find.byKey(const Key('lr-previous-field'))).controller!.text, '14136');

    await tester.enterText(find.byKey(const Key('lr-transferred-field')), '100');
    await tester.tap(find.byKey(const Key('lr-save')));
    await tester.pumpAndSettle();

    expect(sent, {'actual_transferred': 100.0});            // the previous LR bonus was untouched
    expect(saved?.actualTransferred, 100);
  });

  testWidgets('the dialog rejects a negative or non-numeric amount and does not call the backend', (tester) async {
    var calls = 0;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showLrTransferDialog(context, result: BonusResult.fromJson(sheet996()), onSave: (c) async {
              calls++;
              throw StateError('must not be called');
            }),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('lr-transferred-field')), '-5');
    await tester.tap(find.byKey(const Key('lr-save')));
    await tester.pump();
    expect(find.text('Enter a number that is 0 or more.'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('lr-transferred-field')), 'abc');
    await tester.tap(find.byKey(const Key('lr-save')));
    await tester.pump();
    expect(calls, 0);
  });
}
