import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:numberspeaks_app/core/api_client.dart';
import 'package:numberspeaks_app/core/app_theme.dart';
import 'package:numberspeaks_app/models/rm_surplus.dart';
import 'package:numberspeaks_app/models/user_table.dart';
import 'package:numberspeaks_app/repositories/report_repository.dart';
import 'package:numberspeaks_app/routing/app_routes.dart';
import 'package:numberspeaks_app/screens/rm_master_surplus_screen.dart';
import 'package:numberspeaks_app/screens/user_table_screen.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:provider/provider.dart';

// RM Report: running surplus ledger, Default Bonus edit, Transferable Bonus PDF, master SURPLUS.
// The worked example used throughout: opening 549, default 100, actual 60  ->  addition 40, closing 589.

Map<String, dynamic> ledgerRow(String id,
        {double? opening = 549,
        double? actual = 60,
        double defaultBonus = 100,
        bool edited = false,
        String status = 'ok',
        double? pl = -1000,
        double? sent}) =>
    {
      'user_id': id,
      'username': id.toUpperCase(),
      'client_id': null,
      'weekly_pl': pl,
      'transferred_bonus': sent,
      ..._figures(opening, actual, defaultBonus, status),
      'default_bonus': status == 'ok' || status == 'needs_actual' ? defaultBonus : null,
      'default_bonus_edited': edited,
    };

Map<String, dynamic> _figures(double? opening, double? actual, double d, String status) {
  final ok = status == 'ok' && opening != null && actual != null;
  final addition = ok ? (d - actual > 0 ? d - actual : 0.0) : null;
  final closing = ok ? opening + addition! : null;
  return {
    'surplus_status': status,
    'surplus_bonus': closing,
    'opening_surplus': ok ? opening : null,
    'surplus_addition': addition,
    'closing_surplus': closing,
    'actual_bonus': actual,
    'ledger_flags': <String>[],
  };
}

/// The server stand-in. Ticks and Default Bonus edits live HERE, outside any widget, so a test can build a
/// brand-new app (a restart) and read them back, as with the real database.
class _Backend implements HttpClientAdapter {
  final List<Map<String, dynamic>> rows;
  bool masterImported;
  List<Map<String, dynamic>> unresolved;
  final calls = <String>[];
  final bodies = <String, Object?>{};
  final Set<String> ticked = {};
  bool pdfReissued = false;

  _Backend(this.rows, {this.masterImported = true, this.unresolved = const []});

  static ResponseBody _json(Object body, [int status = 200]) =>
      ResponseBody.fromString(jsonEncode(body), status, headers: {
        Headers.contentTypeHeader: ['application/json']
      });

  Map<String, dynamic> _row(String id) => rows.firstWhere((r) => r['user_id'] == id);

  Map<String, dynamic> get _preview {
    final lines = [
      for (final r in rows)
        if (ticked.contains(r['user_id']) && r['default_bonus'] != null)
          {'user_id': r['user_id'], 'username': r['username'], 'default_bonus': r['default_bonus']}
    ];
    final total = lines.fold<double>(0, (s, l) => s + (l['default_bonus'] as num));
    return {
      'week_label': '5 Oct 2026 – 11 Oct 2026',
      'period_start': '2026-10-05',
      'period_end': '2026-10-11',
      'lines': lines,
      'user_count': lines.length,
      'total_amount': total,
      'skipped_unticked_count': rows.length - lines.length,
      'identical_to_previous': false,
    };
  }

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async {
    final key = '${o.method} ${o.path}';
    calls.add(key);
    bodies[key] = o.data;
    if (o.path.endsWith('/user-table/selection')) {
      if (o.method == 'PUT') {
        final body = o.data as Map<String, dynamic>;
        final ids = (body['user_ids'] as List).cast<String>();
        body['selected'] == true ? ticked.addAll(ids) : ticked.removeAll(ids);
      } else if (o.method == 'DELETE') {
        ticked.clear();
      }
      return _json({'report_id': 'r1', 'user_ids': ticked.toList()});
    }
    final edit = RegExp(r'/reports/r1/rm-surplus/([^/]+)/default-bonus$').firstMatch(o.path);
    if (edit != null && o.method == 'PUT') {
      final row = _row(edit.group(1)!);
      final d = ((o.data as Map)['default_bonus'] as num).toDouble();
      final opening = (row['opening_surplus'] as num).toDouble();
      final actual = (row['actual_bonus'] as num).toDouble();
      row
        ..addAll(_figures(opening, actual, d, 'ok'))
        ..['default_bonus'] = d
        ..['default_bonus_edited'] = true;
      return _json({
        'user_id': row['user_id'],
        'username': row['username'],
        'opening_surplus': opening,
        'default_bonus': d,
        'default_bonus_edited': true,
        'actual_bonus': actual,
        'surplus_addition': row['surplus_addition'],
        'closing_surplus': row['closing_surplus'],
        'status': 'ok',
        'flags': <String>[],
      });
    }
    if (o.path.endsWith('/transferable-bonus/preview')) return _json(_preview);
    if (o.path.endsWith('/transferable-bonus/pdf')) {
      final p = _preview;
      return ResponseBody.fromBytes(utf8.encode('%PDF-1.4 fake'), 200, headers: {
        Headers.contentTypeHeader: ['application/pdf'],
        'content-disposition': ['attachment; filename="transferable-bonus-2026-10-05_2026-10-11-1.pdf"'],
        'x-export-number': ['1'],
        'x-export-reissued': [pdfReissued ? 'true' : 'false'],
        'x-export-users': ['${p['user_count']}'],
        'x-export-total': ['${p['total_amount']}'],
      });
    }
    if (o.path.endsWith('/rm-surplus/master') && o.method == 'GET') {
      return _json({
        'imported': masterImported,
        'import_info': masterImported
            ? {
                'import_id': 'i1',
                'file_name': 'SURPLUS.pdf',
                'file_hash': 'abc',
                'matched_count': 3,
                'unmatched_count': 1,
                'skipped_count': 0,
                'total_amount': 1500,
                'submitted_at': '2026-10-01T10:00:00+05:30',
                'submitted_timezone': 'Asia/Kolkata',
              }
            : null,
        'entry_count': masterImported ? 3 : 0,
        'manual_count': 0,
        'pending_unmatched': masterImported
            ? [
                {'username': 'GHOST1', 'amount': 250}
              ]
            : [],
        'unresolved': unresolved,
      });
    }
    if (o.path.contains('/rm-surplus/master/users/') && o.method == 'PUT') {
      unresolved = [];
      return _json({'ok': true});
    }
    if (o.path.endsWith('/user-table')) {
      return _json({
        'report_id': 'r1',
        'week_label': '5 Oct 2026 – 11 Oct 2026',
        'period_start': '2026-10-05',
        'period_end': '2026-10-11',
        'file_name': 'main1.pdf',
        'status': 'completed',
        'carry_forward_file_name': null,
        'master_imported': masterImported,
        'ledger_review_count': rows.where((r) => r['surplus_status'] == 'needs_master').length,
        'columns': <Object>[],
        'rows': rows,
        'selected_user_ids': ticked.toList(),
      });
    }
    return _json({});
  }

  @override
  void close({bool force = false}) {}
}

class _SavePicker extends FilePicker with MockPlatformInterfaceMixin {
  String? savedName;
  Uint8List? savedBytes;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    savedName = fileName;
    savedBytes = bytes;
    return '/tmp/$fileName';
  }
}

ReportRepository _repoFor(_Backend backend) {
  final api = ApiClient(
      dio: Dio(BaseOptions(baseUrl: 'http://fake/api/v1'))
        ..transformer = SyncTransformer()
        ..httpClientAdapter = backend);
  return ReportRepository(
    reportsApi: ReportsApiService(api),
    bonusApi: BonusApiService(api),
    referralsApi: ReferralsApiService(api),
    usersApi: UsersApiService(api),
    settingsApi: SettingsApiService(api),
    whatsappApi: WhatsAppApiService(api),
  );
}

Future<void> _pump(WidgetTester tester, ReportRepository repo, Widget home,
    {Size size = const Size(1280, 2400)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ChangeNotifierProvider<ReportRepository>.value(
    value: repo,
    child: MaterialApp(
      theme: AppTheme.light,
      home: home,
      routes: {AppRoutes.masterSurplus: (_) => const RmMasterSurplusScreen()},
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => dotenv.testLoad(fileInput: ''));

  group('models', () {
    test('a table row carries opening / default / actual / addition / closing from the server', () {
      final r = UserTableRow.fromJson(ledgerRow('u1'));
      expect(r.openingSurplus, 549);
      expect(r.defaultBonus, 100);
      expect(r.actualBonus, 60);
      expect(r.surplusAddition, 40);
      expect(r.closingSurplus, 589);
      expect(r.surplusBonus, 589); // the running SURPLUS figure is the Closing Surplus
      expect(r.hasSnapshot, isTrue);
    });

    test('actual above default adds nothing: 549 + 100 - 150 stays 549', () {
      final r = UserTableRow.fromJson(ledgerRow('u1', actual: 150));
      expect(r.surplusAddition, 0);
      expect(r.closingSurplus, 549);
    });

    test('zero actual adds the whole default', () {
      final r = UserTableRow.fromJson(ledgerRow('u1', actual: 0));
      expect(r.surplusAddition, 100);
      expect(r.closingSurplus, 649);
    });

    test('a missing surplus is null and never 0; an explicit 0 stays 0', () {
      final missing = UserTableRow.fromJson(ledgerRow('u1', status: 'needs_master', opening: null));
      expect(missing.surplusBonus, isNull);
      expect(missing.closingSurplus, isNull);
      final zero = UserTableRow.fromJson(ledgerRow('u2', opening: 0, actual: 100));
      expect(zero.closingSurplus, 0);
      String money(double v) => 'Rs ${v.toStringAsFixed(2)}';
      expect(SurplusDisplay.from(amount: null, status: 'needs_master', money: money).hasAmount, isFalse);
      expect(SurplusDisplay.from(amount: null, status: 'needs_master', money: money).value, '—');
      final shownZero = SurplusDisplay.from(amount: 0, status: 'ok', money: money);
      expect(shownZero.hasAmount, isTrue);
      expect(shownZero.value, 'Rs 0.00');
    });

    test('LedgerStatus: which statuses need the admin', () {
      expect(LedgerStatus.needsReview('needs_master'), isTrue);
      expect(LedgerStatus.needsReview('blocked'), isTrue);
      expect(LedgerStatus.needsReview('ok'), isFalse);
      expect(LedgerStatus.needsReview('before_start'), isFalse);
      expect(LedgerStatus.explain('needs_master'), isNotEmpty);
      expect(LedgerStatus.explain('ok'), isEmpty);
    });

    test('withLedger swaps in the edited ledger figures and keeps P/L and Transferred Bonus', () {
      final r = UserTableRow.fromJson(ledgerRow('u1', pl: -250, sent: 40));
      final edited = r.withLedger(LedgerRow.fromJson({
        'user_id': 'u1',
        'username': 'U1',
        'opening_surplus': 549,
        'default_bonus': 150,
        'default_bonus_edited': true,
        'actual_bonus': 60,
        'surplus_addition': 90,
        'closing_surplus': 639,
        'status': 'ok',
      }));
      expect(edited.defaultBonus, 150);
      expect(edited.defaultBonusEdited, isTrue);
      expect(edited.closingSurplus, 639);
      expect(edited.surplusBonus, 639);
      expect(edited.actualBonus, 60); // Actual Bonus is not touched by a Default Bonus edit
      expect(edited.weeklyPl, -250);
      expect(edited.transferredBonus, 40);
    });

    test('totals count default and actual only where present', () {
      final totals = UserTableTotals.of([
        UserTableRow.fromJson(ledgerRow('a')),
        UserTableRow.fromJson(ledgerRow('b', actual: 150, defaultBonus: 120)),
        UserTableRow.fromJson(ledgerRow('c', status: 'needs_master', opening: null, actual: null)),
      ]);
      expect(totals.defaultBonus, 220);
      expect(totals.defaultBonusCount, 2);
      expect(totals.surplus, 549 + 40 + 549);
      expect(totals.surplusCount, 2);
    });

    test('master status, preview and transferable preview parse', () {
      final s = MasterStatus.fromJson({
        'imported': true,
        'import_info': {'import_id': 'i', 'file_name': 'SURPLUS.pdf', 'file_hash': 'h', 'total_amount': 1500},
        'entry_count': 3,
        'pending_unmatched': [
          {'username': 'GHOST1', 'amount': 250}
        ],
        'unresolved': [
          {'user_id': 'u9', 'username': 'NEW9', 'reason': 'needs_master', 'weeks_affected': 2}
        ],
      });
      expect(s.imported, isTrue);
      expect(s.importInfo!.totalAmount, 1500);
      expect(s.pendingUnmatched.single.amount, 250);
      expect(s.unresolved.single.weeksAffected, 2);
      expect(MasterStatus.fromJson({}).imported, isFalse);

      final p = MasterPreview.fromJson({'skipped_count': 2, 'can_confirm': true});
      expect(p.needsAcknowledgement, isTrue);
      expect(MasterPreview.fromJson({'can_confirm': true}).needsAcknowledgement, isFalse);

      final t = TransferablePreview.fromJson({
        'lines': [
          {'user_id': 'a', 'username': 'A', 'default_bonus': 100},
          {'user_id': 'b', 'username': 'B', 'default_bonus': 150}
        ],
        'user_count': 2,
        'total_amount': 250,
      });
      expect(t.lines.length, 2);
      expect(t.totalAmount, 250);
      expect(t.identicalToPrevious, isFalse);
    });
  });

  group('screen', () {
    late _Backend backend;
    late ReportRepository repo;
    late _SavePicker picker;

    List<Map<String, dynamic>> twoUsers() => [
          ledgerRow('a', sent: 25),
          ledgerRow('b', opening: 0, actual: 100, defaultBonus: 100),
          ledgerRow('c', actual: 30, defaultBonus: 120, edited: true),
        ];

    setUp(() {
      backend = _Backend(twoUsers());
      repo = _repoFor(backend);
      picker = _SavePicker();
      FilePicker.platform = picker;
    });

    testWidgets('shows the Surplus as the Closing Surplus, with Actual and Default beside it', (tester) async {
      await _pump(tester, repo, const UserTableScreen(reportId: 'r1'));
      expect(tester.widget<Text>(find.byKey(const Key('surplus-a'))).data, '₹589.00');
      expect(tester.widget<Text>(find.byKey(const Key('actual-a'))).data, '₹60.00');
      expect(tester.widget<Text>(find.byKey(const Key('default-a'))).data, '₹100.00');
      expect(tester.widget<Text>(find.byKey(const Key('surplus-b'))).data, '₹0.00'); // explicit 0, not a dash
      expect(find.byKey(const Key('rm-master-banner')), findsNothing);
    });

    testWidgets('tapping Surplus opens the breakdown: 549 + 100 - 60 = 589', (tester) async {
      await _pump(tester, repo, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('surplus-open-a')));
      await tester.pumpAndSettle();
      String t(String k) => tester.widget<Text>(find.byKey(Key(k))).data!;
      expect(find.byKey(const Key('surplus-breakdown')), findsOneWidget);
      expect(t('bd-opening'), '₹549.00');
      expect(t('bd-default'), '₹100.00');
      expect(t('bd-actual'), '₹60.00');
      expect(t('bd-addition'), '₹40.00');
      expect(t('bd-closing'), '₹589.00');
      expect(find.textContaining('not added to, or deducted from'), findsOneWidget);
    });

    testWidgets('the breakdown explains the client rules: a negative T.B counts as a bonus, a new user opens at 0', (tester) async {
      // What the backend now sends for a winner who is also a new user (T.B -1986: Actual 1986, so nothing is added).
      final row = ledgerRow('w', opening: 0, actual: -1986)
        ..['surplus_addition'] = 0.0
        ..['closing_surplus'] = 0.0
        ..['surplus_bonus'] = 0.0
        ..['ledger_flags'] = ['negative_actual_as_bonus', 'new_user_zero_opening'];
      backend = _Backend([row]);
      repo = _repoFor(backend);
      await _pump(tester, repo, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('surplus-open-w')));
      await tester.pumpAndSettle();
      expect(find.textContaining('a bonus given to a winner'), findsOneWidget);
      expect(find.textContaining('opening surplus starts at 0'), findsOneWidget);
      expect(find.textContaining('read as 0'), findsNothing); // the old wording is gone
    });

    testWidgets('editing the Default Bonus saves one user + one week and updates the figures', (tester) async {
      await _pump(tester, repo, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('edit-default-a')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('edit-default-dialog')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('default-bonus-field')), '150');
      await tester.enterText(find.byKey(const Key('default-bonus-reason')), 'agreed with client');
      await tester.tap(find.byKey(const Key('default-bonus-save')));
      await tester.pumpAndSettle();

      expect(backend.calls, contains('PUT /reports/r1/rm-surplus/a/default-bonus'));
      final body = backend.bodies['PUT /reports/r1/rm-surplus/a/default-bonus'] as Map;
      expect(body['default_bonus'], 150);
      expect(body['reason'], 'agreed with client');
      expect(tester.widget<Text>(find.byKey(const Key('default-a'))).data, '₹150.00');
      expect(tester.widget<Text>(find.byKey(const Key('actual-a'))).data, '₹60.00'); // untouched
      expect(tester.widget<Text>(find.byKey(const Key('surplus-a'))).data, '₹639.00'); // 549 + 90
      // The other users are not touched.
      expect(tester.widget<Text>(find.byKey(const Key('default-b'))).data, '₹100.00');
    });

    testWidgets('a Default Bonus below ₹100 is refused before anything is sent', (tester) async {
      await _pump(tester, repo, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('edit-default-a')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('default-bonus-field')), '99');
      await tester.tap(find.byKey(const Key('default-bonus-save')));
      await tester.pumpAndSettle();
      expect(find.text('The Default Bonus is at least ₹100.'), findsOneWidget);
      expect(backend.calls.where((c) => c.contains('default-bonus')), isEmpty);
    });

    testWidgets('the Transferable Bonus PDF lists exactly the ticked users and their Default Bonus', (tester) async {
      await _pump(tester, repo, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('check-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('check-c')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('user-table-transferable')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('transferable-dialog')), findsOneWidget);
      expect(find.byKey(const Key('transferable-lines')), findsOneWidget);
      expect(find.text('A'), findsWidgets);
      expect(find.text('C'), findsWidgets);
      expect(tester.widget<Text>(find.byKey(const Key('transferable-count'))).data, contains('2'));
      expect(tester.widget<Text>(find.byKey(const Key('transferable-total'))).data, contains('220.00')); // 100 + 120
      expect(find.byKey(const Key('transferable-note')), findsOneWidget); // "does not mark as transferred"
      // Previewing wrote nothing.
      expect(backend.calls.where((c) => c.contains('/pdf')), isEmpty);
    });

    testWidgets('Generate saves the PDF and does not record any transfer', (tester) async {
      await _pump(tester, repo, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('check-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('user-table-transferable')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('transferable-generate')));
      await tester.pumpAndSettle();

      expect(backend.calls, contains('POST /reports/r1/transferable-bonus/pdf'));
      expect(picker.savedName, 'transferable-bonus-2026-10-05_2026-10-11-1.pdf');
      expect(utf8.decode(picker.savedBytes!), startsWith('%PDF'));
      expect(find.textContaining('Export #1 saved'), findsOneWidget);
      // Nothing was written to any transfer / ledger endpoint, and the Transferred Bonus cell is unchanged.
      expect(backend.calls.where((c) => c.startsWith('PUT') && !c.contains('selection')), isEmpty);
      expect(backend.calls.where((c) => c.contains('transferred') || c.contains('lr-ledger')), isEmpty);
    });

    testWidgets('a duplicate export says the same document was issued again', (tester) async {
      backend.pdfReissued = true;
      await _pump(tester, repo, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('check-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('user-table-transferable')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('transferable-generate')));
      await tester.pumpAndSettle();
      expect(find.textContaining('issued again'), findsOneWidget);
    });

    testWidgets('with nobody ticked the PDF cannot be generated', (tester) async {
      await _pump(tester, repo, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('user-table-transferable')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('transferable-empty')), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const Key('transferable-generate'))).onPressed, isNull);
    });

    testWidgets('ticks survive closing the screen and a brand-new app, and feed the PDF preview', (tester) async {
      await _pump(tester, repo, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('check-b')));
      await tester.pumpAndSettle();
      expect(backend.ticked, {'b'});

      // "Restart": a brand-new repository, widget tree and screen. Only the backend remembers.
      await tester.pumpWidget(const SizedBox());
      final fresh = _repoFor(backend);
      await _pump(tester, fresh, const UserTableScreen(reportId: 'r1'));
      expect(tester.widget<Checkbox>(find.byKey(const Key('check-b'))).value, isTrue);
      expect(tester.widget<Checkbox>(find.byKey(const Key('check-a'))).value, isFalse);

      await tester.tap(find.byKey(const Key('user-table-transferable')));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const Key('transferable-total'))).data, contains('100.00'));
      expect(tester.widget<Text>(find.byKey(const Key('transferable-count'))).data, contains('1'));
    });

    testWidgets('a user without a ledger snapshot shows a dash, never 0, and cannot be edited', (tester) async {
      backend.rows.add(ledgerRow('d', status: 'needs_master', opening: null, actual: 60));
      await _pump(tester, repo, const UserTableScreen(reportId: 'r1'));
      expect(tester.widget<Text>(find.byKey(const Key('surplus-d'))).data, '—');
      expect(find.byKey(const Key('edit-default-d')), findsNothing);
      expect(find.byKey(const Key('rm-master-banner')), findsOneWidget);
      expect(find.textContaining('1 user(s) have no surplus value yet'), findsOneWidget);
    });

    testWidgets('before the master import a banner explains why Surplus is blank and opens the master screen',
        (tester) async {
      backend.masterImported = false;
      for (final r in backend.rows) {
        r
          ..['surplus_status'] = 'needs_master'
          ..['surplus_bonus'] = null
          ..['opening_surplus'] = null
          ..['surplus_addition'] = null
          ..['closing_surplus'] = null
          ..['default_bonus'] = null;
      }
      await _pump(tester, repo, const UserTableScreen(reportId: 'r1'));
      expect(find.textContaining('master SURPLUS has not been imported'), findsOneWidget);
      await tester.tap(find.byKey(const Key('rm-master-open')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('master-pick')), findsOneWidget);
      expect(backend.calls, contains('GET /rm-surplus/master'));
    });
  });

  group('master SURPLUS screen', () {
    testWidgets('shows the one-time import, the pending PDF rows and the users who need review', (tester) async {
      final backend = _Backend([], unresolved: [
        {'user_id': 'u9', 'username': 'NEW9', 'reason': 'needs_master', 'first_week': '2026-10-05', 'weeks_affected': 1}
      ]);
      await _pump(tester, _repoFor(backend), const RmMasterSurplusScreen());
      expect(find.byKey(const Key('master-imported-card')), findsOneWidget);
      expect(find.text('SURPLUS.pdf'), findsOneWidget);
      expect(find.byKey(const Key('master-unresolved')), findsOneWidget);
      expect(find.text('NEW9'), findsOneWidget);
      expect(find.byKey(const Key('master-pending')), findsOneWidget);
      expect(find.text('GHOST1'), findsOneWidget);
      // Once imported, it cannot be imported a second time from here.
      expect(find.byKey(const Key('master-pick')), findsNothing);
    });

    testWidgets('an explicit initial surplus (even 0) is saved for an unresolved user', (tester) async {
      final backend = _Backend([], unresolved: [
        {'user_id': 'u9', 'username': 'NEW9', 'reason': 'needs_master', 'weeks_affected': 1}
      ]);
      await _pump(tester, _repoFor(backend), const RmMasterSurplusScreen());
      await tester.tap(find.byKey(const Key('resolve-u9')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('resolve-amount')), '0');
      // no reason yet: refused in the dialog, nothing is sent
      await tester.tap(find.byKey(const Key('resolve-save')));
      await tester.pumpAndSettle();
      expect(find.text('A reason is required (at least 3 characters).'), findsOneWidget);
      expect(backend.calls.where((c) => c.contains('/master/users/')), isEmpty);
      await tester.enterText(find.byKey(const Key('resolve-reason')), 'ab'); // too short
      await tester.tap(find.byKey(const Key('resolve-save')));
      await tester.pumpAndSettle();
      expect(backend.calls.where((c) => c.contains('/master/users/')), isEmpty);
      await tester.enterText(find.byKey(const Key('resolve-reason')), 'new client starts at zero');
      await tester.tap(find.byKey(const Key('resolve-save')));
      await tester.pumpAndSettle();
      expect(backend.calls, contains('PUT /rm-surplus/master/users/u9'));
      final body = backend.bodies['PUT /rm-surplus/master/users/u9'] as Map;
      expect(body['amount'], 0);
      expect(body['reason'], 'new client starts at zero');
      expect(find.byKey(const Key('master-unresolved')), findsNothing);
    });

    testWidgets('before the import the PDF can be picked', (tester) async {
      final backend = _Backend([], masterImported: false);
      await _pump(tester, _repoFor(backend), const RmMasterSurplusScreen());
      expect(find.byKey(const Key('master-pick')), findsOneWidget);
      expect(find.byKey(const Key('master-imported-card')), findsNothing);
    });
  });
}
