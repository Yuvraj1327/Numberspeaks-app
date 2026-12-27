import 'dart:convert';
import 'dart:io';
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
import 'package:numberspeaks_app/models/user_table.dart';
import 'package:numberspeaks_app/repositories/report_repository.dart';
import 'package:numberspeaks_app/routing/app_routes.dart';
import 'package:numberspeaks_app/screens/reports_screen.dart';
import 'package:numberspeaks_app/screens/user_table_screen.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:provider/provider.dart';

// User-wise Report Table. The real-data tests use test/fixtures/user_table_real.json: the table the backend
// built from the 348 usernames of RM REPORT.pdf, the real 12-page SURPLUS.pdf and three recorded transfers.

UserTableRow row(String id,
        {double? surplus,
        String status = 'imported',
        double? pl,
        double? sent,
        String? client}) =>
    UserTableRow(
        userId: id,
        username: id,
        clientId: client,
        surplusBonus: surplus,
        surplusStatus: status,
        weeklyPl: pl,
        transferredBonus: sent);

Map<String, dynamic> realJson() =>
    jsonDecode(File('test/fixtures/user_table_real.json').readAsStringSync())
        as Map<String, dynamic>;

/// A tiny stand-in for the server. Its saved ticks live here, OUTSIDE any widget or repository, so a test
/// can close the screen / build a brand-new app (restart, new login) and read them back, as with the real DB.
class _Backend implements HttpClientAdapter {
  final Map<String, dynamic> table;
  final calls = <String>[];
  final Set<String> ticked = {};
  bool failSaves = false;
  _Backend(this.table);

  static ResponseBody _json(Object body, [int status = 200]) =>
      ResponseBody.fromString(jsonEncode(body), status, headers: {
        Headers.contentTypeHeader: ['application/json']
      });

  @override
  Future<ResponseBody> fetch(
      RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async {
    calls.add('${o.method} ${o.path}');
    if (o.path.endsWith('/user-table/selection')) {
      if (failSaves) return _json({'detail': 'database is down'}, 503);
      if (o.method == 'PUT') {
        final body = o.data as Map<String, dynamic>;
        final ids = (body['user_ids'] as List).cast<String>();
        body['selected'] == true ? ticked.addAll(ids) : ticked.removeAll(ids);
      } else if (o.method == 'DELETE') {
        ticked.clear();
      }
      return _json({'report_id': 'r1', 'user_ids': ticked.toList()});
    }
    if (o.path.endsWith('/user-table.csv')) {
      return ResponseBody.fromBytes(utf8.encode('Username\nA\n'), 200,
          headers: {
            Headers.contentTypeHeader: ['text/csv']
          });
    }
    if (o.path.endsWith('/user-table')) {
      return _json({...table, 'selected_user_ids': ticked.toList()});
    }
    if (o.method == 'GET' && o.path.endsWith('/reports')) {
      return ResponseBody.fromString(
          jsonEncode([
            {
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
            }
          ]),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json']
          });
    }
    return ResponseBody.fromString('{}', 200, headers: {
      Headers.contentTypeHeader: ['application/json']
    });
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

void main() {
  selectionTests();
  group('UserTableView (search, sort, filters, pagination, selection, totals)',
      () {
    final rows = [
      row('Bravo', surplus: 200, pl: -500, sent: 50, client: 'C-77'),
      row('alpha', surplus: 0, pl: 300),
      row('Charlie', surplus: null, status: 'not_in_pdf', pl: 0, sent: 0),
      row('Delta', surplus: 1000, pl: null),
    ];

    test('default order is the username, case-insensitively', () {
      expect(UserTableView(rows).filtered.map((r) => r.username),
          ['alpha', 'Bravo', 'Charlie', 'Delta']);
    });

    test(
        'search matches username and client id, ignoring case and spaces around it',
        () {
      final v = UserTableView(rows)..query = '  brAV ';
      expect(v.filtered.map((r) => r.username), ['Bravo']);
      v.query = 'c-77';
      expect(v.filtered.map((r) => r.username), ['Bravo']);
      v.query = 'zzz';
      expect(v.filtered, isEmpty);
    });

    test('sorting a number column puts missing values last in BOTH directions',
        () {
      final v = UserTableView(rows)..toggleSort(UserSort.surplus);
      expect(v.filtered.map((r) => r.username),
          ['alpha', 'Bravo', 'Delta', 'Charlie']);
      v.toggleSort(UserSort.surplus); // same column again = descending
      expect(v.filtered.map((r) => r.username),
          ['Delta', 'Bravo', 'alpha', 'Charlie']);
      v.toggleSort(UserSort.weeklyPl);
      expect(v.filtered.map((r) => r.username),
          ['Bravo', 'Charlie', 'alpha', 'Delta']);
    });

    test('a zero is a value, not a missing one, in every filter', () {
      final v = UserTableView(rows)..surplusFilter = SurplusFilter.zero;
      expect(v.filtered.map((r) => r.username), ['alpha']);
      v.surplusFilter = SurplusFilter.missing;
      expect(v.filtered.map((r) => r.username), ['Charlie']);
      v.surplusFilter = SurplusFilter.hasValue;
      expect(v.filtered.map((r) => r.username), ['Bravo', 'Delta']);
      v
        ..surplusFilter = SurplusFilter.all
        ..plFilter = PlFilter.even;
      expect(v.filtered.map((r) => r.username), ['Charlie']);
      v.plFilter = PlFilter.missing;
      expect(v.filtered.map((r) => r.username), ['Delta']);
      v
        ..plFilter = PlFilter.all
        ..transferFilter = TransferFilter.recorded;
      expect(v.filtered.map((r) => r.username),
          ['Bravo', 'Charlie']); // Charlie recorded 0
      v.transferFilter = TransferFilter.notRecorded;
      expect(v.filtered.map((r) => r.username), ['alpha', 'Delta']);
    });

    test('filters combine, and filtersActive reflects them', () {
      final v = UserTableView(rows);
      expect(v.filtersActive, isFalse);
      v
        ..plFilter = PlFilter.loss
        ..surplusFilter = SurplusFilter.hasValue;
      expect(v.filtered.map((r) => r.username), ['Bravo']);
      expect(v.filtersActive, isTrue);
    });

    test('totals never count a missing value as 0 and are rounded to 2 dp', () {
      final t = UserTableTotals.of(rows);
      expect((t.users, t.surplus, t.surplusCount), (4, 1200.0, 3));
      expect((t.weeklyPl, t.weeklyPlCount), (-200.0, 3));
      expect((t.transferred, t.transferredCount), (50.0, 2));
      final fp =
          UserTableTotals.of([row('a', surplus: 0.1), row('b', surplus: 0.2)]);
      expect(fp.surplus, 0.3);
      expect(
          UserTableTotals.of([row('x', status: 'not_uploaded')]).surplusCount,
          0);
    });

    test('pagination clamps the page when filters shrink the list', () {
      final many = [
        for (var i = 0; i < 60; i++)
          row('U${i.toString().padLeft(2, '0')}', surplus: i.toDouble())
      ];
      final v = UserTableView(many);
      expect((v.pageCount, v.pageRows.length), (3, 25));
      v.page = 2;
      expect(v.pageRows.length, 10);
      v.query = 'U0';
      expect(v.pageCount, 1);
      expect(v.pageRows.length, 10);
      expect(v.page, 0);
      v
        ..query = ''
        ..pageSize = 100;
      expect(v.pageCount, 1);
    });

    test(
        'selection: page checkbox, select all matching, selected-only, clear, selected totals',
        () {
      final many = [
        for (var i = 0; i < 60; i++)
          row('U${i.toString().padLeft(2, '0')}', surplus: 10)
      ];
      final v = UserTableView(many);
      expect(v.pageSelection, isFalse);
      v.toggle('U00');
      expect(v.pageSelection, isNull);
      v.setPageSelected(true);
      expect((v.selected.length, v.pageSelection), (25, true));
      v.setPageSelected(false);
      expect(v.selected, isEmpty);
      v
        ..query = 'U1'
        ..selectAllFiltered();
      expect(v.selected.length, 10);
      v
        ..query = ''
        ..selectedOnly = true;
      expect(v.filtered.length, 10);
      expect(v.totalsSelected.surplus, 100);
      v.clearSelection();
      expect(v.selected, isEmpty);
      expect(v.selectedOnly, isFalse);
    });

    test('selection survives filters and paging', () {
      final v = UserTableView([for (var i = 0; i < 60; i++) row('U$i')]);
      v.toggle('U5');
      v
        ..query = 'U1'
        ..page = 0;
      expect(v.selected, {'U5'});
    });

    test('a saved selection is restored; users that are no longer in the report are dropped', () {
      final v = UserTableView([row('A'), row('B'), row('C')], initialSelected: ['B', 'GONE']);
      expect(v.selected, {'B'});
      expect(v.totalsSelected.users, 1);
    });

    test('search, sort, filters and paging never change the selection', () {
      final v = UserTableView([for (var i = 0; i < 60; i++) row('U$i', surplus: i.toDouble())],
          initialSelected: ['U5', 'U42']);
      v
        ..query = 'U1'
        ..toggleSort(UserSort.surplus)
        ..plFilter = PlFilter.missing
        ..surplusFilter = SurplusFilter.zero;
      expect(v.filtered, isEmpty);
      expect(v.selected, {'U5', 'U42'}); // hidden by the filters, still ticked
      v
        ..query = ''
        ..plFilter = PlFilter.all
        ..surplusFilter = SurplusFilter.all;
      expect(v.selected, {'U5', 'U42'});
    });

    test('select all ticks only what matches; deselect all clears the hidden ticks too; both say what changed', () {
      final v = UserTableView([for (var i = 0; i < 60; i++) row('U$i')], initialSelected: ['U5']);
      v.query = 'U1';
      final added = v.selectAllFiltered(); // U1, U10..U19
      expect(added.length, 11);
      expect(v.selected.length, 12);
      expect(v.selectAllFiltered(), isEmpty); // nothing new
      final off = v.setPageSelected(false); // untick the shown page only
      expect(off.length, 11);
      expect(v.selected, {'U5'});
      v.query = 'U1';
      expect(v.clearSelection(), ['U5']); // U5 is hidden by the search and is cleared as well
      expect(v.selected, isEmpty);
    });

    test('reloaded keeps the admin\'s search / sort / filters and takes the selection from the server', () {
      final v = UserTableView([row('A'), row('B')], initialSelected: ['A'])
        ..query = 'b'
        ..toggleSort(UserSort.surplus)
        ..transferFilter = TransferFilter.notRecorded;
      final fresh = v.reloaded([row('A'), row('B'), row('C')], ['C']);
      expect((fresh.query, fresh.sort, fresh.transferFilter), ('b', UserSort.surplus, TransferFilter.notRecorded));
      expect(fresh.selected, {'C'});
      expect(fresh.all.length, 3);
    });
  });

  group(
      'the real report (348 usernames of RM REPORT.pdf + the real SURPLUS.pdf)',
      () {
    test('parses with no value invented', () {
      final d = UserTableData.fromJson(realJson());
      expect(d.rows.length, 348);
      expect(d.columns.map((c) => c.label), [
        'Username',
        'Client Activity',
        'Surplus Bonus',
        'Weekly P/L',
        'Actual Bonus',
        'Default Bonus',
        'Checkbox',
        'Transferred Bonus',
      ]);
      expect(d.columns.where((c) => !c.available).map((c) => c.key),
          ['client_activity', 'actual_bonus', 'default_bonus']);
      expect(d.carryForwardFileName, 'SURPLUS.pdf');
      final byName = {for (final r in d.rows) r.username: r};
      expect(byName['01REVANTHSM999']!.surplusBonus, 4118);
      expect(byName['03SACHIN777']!.surplusBonus,
          0); // an explicit zero in the PDF
      expect(byName.containsKey('04PRASHANTHR999'),
          isFalse); // in the SURPLUS PDF, not in this report
      expect(byName['01REVANTHSM999']!.transferredBonus, 150);
      expect(byName['02YOGI999']!.transferredBonus,
          0); // recorded as 0, not "missing"
      expect(byName['03SACHIN777']!.transferredBonus, isNull);
    });

    test('the view over all 348 users: totals, filters and paging agree', () {
      final d = UserTableData.fromJson(realJson());
      final v = UserTableView(d.rows);
      expect(v.totalsAll.surplus, 570681);
      expect(v.totalsAll.transferred, 2650);
      expect(v.pageCount, 14); // 348 / 25
      v.surplusFilter = SurplusFilter.zero;
      expect(v.filtered.length, greaterThanOrEqualTo(80));
      expect(v.filtered.every((r) => r.surplusBonus == 0), isTrue);
      v.surplusFilter = SurplusFilter.all;
      v.transferFilter = TransferFilter.recorded;
      expect(v.filtered.length, 3);
      v
        ..transferFilter = TransferFilter.all
        ..query = '938MARUTHI';
      expect(v.filtered.map((r) => r.username),
          ['938MARUTHI', '938MARUTHI4777']); // look-alikes stay separate
    });
  });

  group('screen', () {
    late _Backend backend;
    late _SavePicker picker;
    late ReportRepository repo;

    setUp(() {
      dotenv.testLoad(fileInput: '');
      picker = _SavePicker();
      FilePicker.platform = picker;
      backend = _Backend(realJson());
      // SyncTransformer: Dio's default decodes a big (>50KB) JSON body in a real isolate, which a widget
      // test's fake clock never lets finish.
      final api = ApiClient(
          dio: Dio(BaseOptions(baseUrl: 'http://fake/api/v1'))
            ..transformer = SyncTransformer()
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

    Future<void> pump(WidgetTester tester, Widget home,
        {Size size = const Size(1280, 2400),
        Map<String, WidgetBuilder>? routes}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ChangeNotifierProvider<ReportRepository>.value(
        value: repo,
        child: MaterialApp(
            theme: AppTheme.light, home: home, routes: routes ?? const {}),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'shows the week, both PDFs, the RM columns in order, and the first page only',
        (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'));
      expect(backend.calls, contains('GET /reports/r1/user-table'));
      expect(find.byKey(const Key('user-table-week')), findsOneWidget);
      expect(find.textContaining('Surplus PDF: SURPLUS.pdf'), findsOneWidget);
      for (final label in [
        'USERNAME',
        'CLIENT ACTIVITY',
        'SURPLUS BONUS',
        'WEEKLY P/L',
        'ACTUAL BONUS',
        'DEFAULT BONUS',
        'TRANSFERRED BONUS'
      ]) {
        expect(find.text(label), findsWidgets, reason: label);
      }
      expect(find.byKey(const Key('select-page')), findsOneWidget);
      expect(find.byKey(const Key('page-range')), findsOneWidget);
      expect(find.text('1–25 of 348'), findsOneWidget);
      expect(find.text('01REVANTHSM999'), findsOneWidget);
      expect(find.text('938MARUTHI'), findsNothing); // a later page
    });

    testWidgets(
        'undefined columns are flagged and every value in them is a dash',
        (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'));
      expect(find.byIcon(Icons.info_outline), findsNWidgets(3));
      expect(
          find.byTooltip(
              'Not defined in the app yet - left blank instead of guessing.'),
          findsNWidgets(3));
    });

    testWidgets(
        'surplus values come from the PDF: 4,118.00 and an explicit 0.00 are both shown',
        (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'));
      final first = UserTableData.fromJson(realJson())
          .rows
          .firstWhere((r) => r.username == '01REVANTHSM999');
      expect(
          tester.widget<Text>(find.byKey(Key('surplus-${first.userId}'))).data,
          '₹4,118.00');
      final zero = UserTableData.fromJson(realJson())
          .rows
          .firstWhere((r) => r.username == '03SACHIN777');
      expect(
          tester.widget<Text>(find.byKey(Key('surplus-${zero.userId}'))).data,
          '₹0.00');
    });

    testWidgets('search narrows the table and the count', (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'));
      await tester.enterText(
          find.byKey(const Key('user-table-search')), '938MARUTHI');
      await tester.pumpAndSettle();
      final inTable = find.byKey(const Key('user-table-scroll'));
      expect(find.descendant(of: inTable, matching: find.text('938MARUTHI')),
          findsOneWidget);
      expect(
          find.descendant(of: inTable, matching: find.text('938MARUTHI4777')),
          findsOneWidget);
      expect(find.text('01REVANTHSM999'), findsNothing);
      expect(find.text('1–2 of 2'), findsOneWidget);
      expect(find.byKey(const Key('user-table-totals')), findsOneWidget);
      expect(find.text('Matching search / filters'), findsOneWidget);
      await tester.enterText(
          find.byKey(const Key('user-table-search')), 'no-such-user');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('user-table-empty')), findsOneWidget);
    });

    testWidgets('clicking a header sorts; again reverses; the arrow shows',
        (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('sort-surplus_bonus')));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.arrow_upward), findsOneWidget);
      await tester.tap(find.byKey(const Key('sort-surplus_bonus')));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.arrow_downward), findsOneWidget);
      final top = UserTableData.fromJson(realJson()).rows.reduce(
          (a, b) => (a.surplusBonus ?? -1) >= (b.surplusBonus ?? -1) ? a : b);
      expect(find.byKey(Key('user-row-${top.userId}')),
          findsOneWidget); // the biggest surplus is on page 1
    });

    testWidgets('pagination moves forward and back', (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'));
      await tester.ensureVisible(find.byKey(const Key('page-next')));
      await tester.tap(find.byKey(const Key('page-next')));
      await tester.pumpAndSettle();
      expect(find.text('26–50 of 348'), findsOneWidget);
      expect(
          tester
              .widget<IconButton>(find.byKey(const Key('page-prev')))
              .onPressed,
          isNotNull);
      await tester.tap(find.byKey(const Key('page-prev')));
      await tester.pumpAndSettle();
      expect(find.text('1–25 of 348'), findsOneWidget);
      expect(
          tester
              .widget<IconButton>(find.byKey(const Key('page-prev')))
              .onPressed,
          isNull);
    });

    testWidgets('checkboxes select users and the Selected totals row appears',
        (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'));
      final d = UserTableData.fromJson(realJson());
      final a = d.rows.firstWhere((r) => r.username == '01REVANTHSM999');
      expect(find.byKey(const ValueKey('totals-Approved')), findsNothing);
      await tester.tap(find.byKey(Key('check-${a.userId}')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('totals-Approved')), findsOneWidget);
      expect(find.textContaining('1 approved'), findsOneWidget);
      expect(find.text('₹4,118.00'), findsWidgets);
      await tester.tap(find.byKey(const Key('filter-selected')));
      await tester.pumpAndSettle();
      expect(find.text('1–1 of 1'), findsOneWidget);
      await tester.tap(find.byKey(const Key('clear-selection')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('approval-confirm-yes')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('totals-Approved')), findsNothing);
      expect(find.text('1–25 of 348'), findsOneWidget);
    });

    testWidgets(
        'the header checkbox selects the whole page, not the whole report',
        (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('select-page')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('approval-confirm-yes')));
      await tester.pumpAndSettle();
      expect(find.textContaining('25 approved'), findsOneWidget);
      await tester.tap(find.byKey(const Key('select-all-filtered')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('approval-confirm-yes')));
      await tester.pumpAndSettle();
      expect(find.textContaining('348 approved'), findsOneWidget);
    });

    testWidgets('a filter narrows rows and totals', (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('filter-transfer')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Recorded').last);
      await tester.pumpAndSettle();
      expect(find.text('1–3 of 3'), findsOneWidget);
      expect(find.text('Matching search / filters'), findsOneWidget);
      expect(find.text('2,650'), findsWidgets);
    });

    testWidgets('on a phone there is NO sideways scrolling: one card per user, nothing cut off', (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'), size: const Size(360, 780));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('user-table-scroll')), findsNothing); // no wide table
      final d = UserTableData.fromJson(realJson());
      final first = d.rows.firstWhere((r) => r.username == '01REVANTHSM999');
      final card = find.byKey(Key('user-row-${first.userId}'));
      expect(card, findsOneWidget);
      // the card shows the name and the three real figures, all inside the screen width
      expect(find.descendant(of: card, matching: find.text('01REVANTHSM999')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('Surplus')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('Weekly P/L')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('Transferred')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('₹4,118.00')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('150')), findsOneWidget);
      final box = tester.getRect(card);
      expect(box.left, greaterThanOrEqualTo(0));
      expect(box.right, lessThanOrEqualTo(360));
      // (the search box has its own tiny horizontal scrollable for typing; a table/list one would be a real scroll)
      expect(find.byType(SingleChildScrollView).evaluate().where((e) => (e.widget as SingleChildScrollView).scrollDirection == Axis.horizontal), isEmpty);
      expect(find.byType(ListView).evaluate().where((e) => (e.widget as ListView).scrollDirection == Axis.horizontal), isEmpty);
    });

    testWidgets('on a phone the totals show all four figures without scrolling', (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'), size: const Size(360, 780));
      final totals = find.byKey(const Key('user-table-totals'));
      for (final caption in ['Users', 'Surplus', 'Weekly P/L', 'Transferred']) {
        expect(find.descendant(of: totals, matching: find.text(caption)), findsOneWidget, reason: caption);
      }
      expect(find.descendant(of: totals, matching: find.text('348')), findsOneWidget);
      expect(find.descendant(of: totals, matching: find.text('₹570,681.00')), findsOneWidget);
      expect(tester.getRect(totals).right, lessThanOrEqualTo(360));
    });

    testWidgets('on a phone the filters live in a sheet with a count badge, and apply as you change them', (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'), size: const Size(360, 780));
      expect(find.byKey(const Key('filter-surplus')), findsNothing); // not taking room on the page
      await tester.tap(find.byKey(const Key('filters-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('filter-surplus')), findsOneWidget);
      await tester.tap(find.byKey(const Key('filter-transfer')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Recorded').last);
      await tester.pumpAndSettle();
      expect(find.text('Show 3 users'), findsOneWidget);
      await tester.tap(find.byKey(const Key('filters-done')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('filter-surplus')), findsNothing); // sheet closed
      expect(find.text('3 of 348 users'), findsOneWidget);
      expect(find.text('Matching search / filters'), findsOneWidget);
      expect(find.descendant(of: find.byType(Badge), matching: find.text('1')), findsOneWidget);
      await tester.tap(find.byKey(const Key('filters-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('filters-clear')));
      await tester.pumpAndSettle();
      expect(find.text('Show 348 users'), findsOneWidget);
    });

    testWidgets('on a phone the sort menu sorts and reverses', (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'), size: const Size(360, 780));
      Future<void> pick(String key) async {
        await tester.tap(find.byKey(const Key('sort-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key(key)));
        await tester.pumpAndSettle();
      }

      final d = UserTableData.fromJson(realJson());
      final top = d.rows.reduce((a, b) => (a.surplusBonus ?? -1) >= (b.surplusBonus ?? -1) ? a : b);
      await pick('sort-menu-surplus'); // ascending
      await pick('sort-menu-surplus'); // again = descending: the biggest surplus first
      expect(find.byKey(Key('user-row-${top.userId}')), findsOneWidget);
    });

    testWidgets('on a phone tapping a card opens its details and approves nothing', (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'), size: const Size(360, 780));
      final first = UserTableData.fromJson(realJson()).rows.firstWhere((r) => r.username == '01REVANTHSM999');
      await tester.tap(find.byKey(Key('user-row-${first.userId}')));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('details-${first.userId}')), findsOneWidget);
      expect(tester.widget<Checkbox>(find.byKey(Key('check-${first.userId}'))).value, isFalse);
      expect(tester.widget<Text>(find.byKey(Key('approval-${first.userId}'))).data, 'Not approved');
      await tester.tap(find.byKey(Key('check-${first.userId}')));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(Key('approval-${first.userId}'))).data, 'Approved');
      expect(find.textContaining('1 approved'), findsOneWidget);
    });

    for (final size in const [Size(320, 568), Size(360, 740), Size(430, 932)]) {
      testWidgets('no overflow on a ${size.width.toInt()}px phone with large text, with selection and filters', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(ChangeNotifierProvider<ReportRepository>.value(
          value: repo,
          child: MaterialApp(
            theme: AppTheme.light,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.4)), child: child!),
            home: const UserTableScreen(reportId: 'r1'),
          ),
        ));
        await tester.pumpAndSettle();
        final list = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
        await tester.scrollUntilVisible(find.byKey(const Key('select-all-filtered')), 200, scrollable: list);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('select-all-filtered')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull); // the confirmation fits too
        await tester.tap(find.byKey(const Key('approval-confirm-yes')));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.byKey(const Key('filters-button')), -200, scrollable: list);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('filters-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('filters-done')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a tablet-width screen also gets cards, not a squeezed table', (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'), size: const Size(820, 1200));
      expect(find.byKey(const Key('user-table-scroll')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('on a desktop the columns stretch to fill the width',
        (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'),
          size: const Size(1600, 1200));
      final table = tester.getSize(find
          .descendant(
              of: find.byKey(const Key('user-table-scroll')),
              matching: find.byType(SizedBox))
          .first);
      expect(table.width, greaterThan(1100));
    });

    testWidgets(
        'Export CSV asks for this report\'s CSV and saves it under the week\'s name',
        (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('user-table-export')));
      await tester.pumpAndSettle();
      expect(backend.calls, contains('GET /reports/r1/user-table.csv'));
      expect(picker.savedName, 'user-table-2026-12-14_2026-12-20.csv');
      expect(utf8.decode(picker.savedBytes!), startsWith('Username'));
    });

    testWidgets('a load failure shows a retry instead of an empty table',
        (tester) async {
      final failing = _Backend({})..table.clear();
      final api = ApiClient(
          dio: Dio(BaseOptions(baseUrl: 'http://fake/api/v1'))
            ..httpClientAdapter = _Failing());
      final failingRepo = ReportRepository(
        reportsApi: ReportsApiService(api),
        bonusApi: BonusApiService(api),
        referralsApi: ReferralsApiService(api),
        usersApi: UsersApiService(api),
        settingsApi: SettingsApiService(api),
        whatsappApi: WhatsAppApiService(api),
      );
      expect(failing.calls, isEmpty);
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ChangeNotifierProvider<ReportRepository>.value(
        value: failingRepo,
        child: MaterialApp(
            theme: AppTheme.light, home: const UserTableScreen(reportId: 'r1')),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Try again'), findsOneWidget);
      expect(find.byKey(const Key('user-table-scroll')), findsNothing);
    });

    testWidgets(
        'each report card has a View User Table button that opens THAT report',
        (tester) async {
      String? opened;
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ChangeNotifierProvider<ReportRepository>.value(
        value: repo,
        child: MaterialApp(
          theme: AppTheme.light,
          home: const Scaffold(body: ReportsTab()),
          onGenerateRoute: (s) {
            if (s.name == AppRoutes.userTable) opened = s.arguments as String?;
            return MaterialPageRoute(
                builder: (_) => const Scaffold(body: Text('opened')),
                settings: s);
          },
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('RM Report'), findsOneWidget);
      await tester.tap(find.byKey(const Key('user-table-r1')));
      await tester.pumpAndSettle();
      expect(opened, 'r1');
    });
  });
}


// The saved checkbox selection. `_Backend.ticked` plays the database: it outlives every screen and repository.
void selectionTests() {
  group('saved checkbox selection', () {
    late _Backend backend;

    setUp(() {
      dotenv.testLoad(fileInput: '');
      FilePicker.platform = _SavePicker();
      backend = _Backend(realJson());
    });

    /// A brand-new app instance (own Dio, own repository) talking to the same server: "force-close and reopen",
    /// or "log in again".
    ReportRepository newApp() {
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

    Future<void> open(WidgetTester tester, ReportRepository repo,
        {Size size = const Size(1280, 2400)}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ChangeNotifierProvider<ReportRepository>.value(
        value: repo,
        child: MaterialApp(theme: AppTheme.light, home: const UserTableScreen(reportId: 'r1')),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Reports'))));
      await tester.pumpAndSettle();
    }

    final rows = UserTableData.fromJson(realJson()).rows;
    final first = rows.firstWhere((r) => r.username == '01REVANTHSM999');
    final second = rows.firstWhere((r) => r.username == '02YOGI999');

    Future<void> tapCheck(WidgetTester tester, UserTableRow r) async {
      await tester.tap(find.byKey(Key('check-${r.userId}')));
      await tester.pumpAndSettle();
    }

    bool checked(WidgetTester tester, UserTableRow r) =>
        tester.widget<Checkbox>(find.byKey(Key('check-${r.userId}'))).value == true;

    testWidgets('a tick is saved at once, and is still there after leaving and reopening the report', (tester) async {
      final repo = newApp();
      await open(tester, repo);
      await tapCheck(tester, first);
      expect(backend.calls, contains('PUT /reports/r1/user-table/selection')); // saved immediately, no Save button
      expect(backend.ticked, {first.userId});
      expect(find.text('Saved'), findsOneWidget);

      await close(tester); // navigate away
      await open(tester, repo); // reopen the same report
      expect(checked(tester, first), isTrue);
      expect(find.textContaining('1 approved'), findsOneWidget);
      expect(find.byKey(const ValueKey('totals-Approved')), findsOneWidget); // the Selected totals block is back as well
    });

    testWidgets('a tick survives a force-close and a new login (a new app instance)', (tester) async {
      await open(tester, newApp());
      await tapCheck(tester, first);
      await tapCheck(tester, second);
      await close(tester);

      await open(tester, newApp()); // nothing is kept in the app: it all comes from the server
      expect(checked(tester, first), isTrue);
      expect(checked(tester, second), isTrue);
      expect(find.textContaining('2 approved'), findsOneWidget);
    });

    testWidgets('unticking is saved too', (tester) async {
      final repo = newApp();
      await open(tester, repo);
      await tapCheck(tester, first);
      await tapCheck(tester, first);
      expect(backend.ticked, isEmpty);
      await close(tester);
      await open(tester, repo);
      expect(checked(tester, first), isFalse);
    });

    testWidgets('Select all ticks every matching user in ONE save; Deselect all clears the report', (tester) async {
      final repo = newApp();
      await open(tester, repo);
      await tester.tap(find.byKey(const Key('select-all-filtered')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('approval-confirm-yes')));
      await tester.pumpAndSettle();
      expect(backend.ticked.length, 348);
      expect(backend.calls.where((c) => c.startsWith('PUT')).length, 1);
      await close(tester);
      await open(tester, newApp());
      expect(find.textContaining('348 approved'), findsOneWidget);

      await tester.tap(find.byKey(const Key('clear-selection')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('approval-confirm-yes')));
      await tester.pumpAndSettle();
      expect(backend.calls, contains('DELETE /reports/r1/user-table/selection'));
      expect(backend.ticked, isEmpty);
      await close(tester);
      await open(tester, newApp());
      expect(find.textContaining(' approved  •'), findsNothing);
    });

    testWidgets('search, sorting and filters do not lose the ticks', (tester) async {
      await open(tester, newApp());
      await tapCheck(tester, first);

      await tester.enterText(find.byType(TextField).first, 'SACHIN');
      await tester.pumpAndSettle();
      expect(find.byKey(Key('check-${first.userId}')), findsNothing); // hidden by the search ...
      expect(find.textContaining('1 approved'), findsOneWidget); // ... but still ticked
      await tester.tap(find.byKey(const Key('select-all-filtered')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('approval-confirm-yes')));
      await tester.pumpAndSettle();
      expect(backend.ticked.contains(first.userId), isTrue);
      expect(backend.ticked.length, greaterThan(1));

      await tester.enterText(find.byType(TextField).first, '');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('sort-surplus_bonus')));
      await tester.pumpAndSettle();
      expect(backend.ticked.contains(first.userId), isTrue);
      await tester.tap(find.byKey(const Key('sort-username')));
      await tester.pumpAndSettle();
      expect(checked(tester, first), isTrue);
    });

    testWidgets('pull-to-refresh / reload keeps the ticks and the search', (tester) async {
      await open(tester, newApp(), size: const Size(360, 780));
      await tapCheck(tester, first);
      await tester.enterText(find.byType(TextField).first, '01REV');
      await tester.pumpAndSettle();
      await tester.drag(find.byKey(const Key('user-table-week')), const Offset(0, 500));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(backend.calls.where((c) => c == 'GET /reports/r1/user-table').length, 2);
      await tester.scrollUntilVisible(find.byKey(Key('check-${first.userId}')), 200,
          scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first);
      expect(checked(tester, first), isTrue);
      expect(find.textContaining('1 of 348'), findsWidgets); // the search is still applied
    });

    testWidgets('a failed save is undone on screen and the admin is told', (tester) async {
      await open(tester, newApp());
      backend.failSaves = true;
      await tapCheck(tester, first);
      expect(checked(tester, first), isFalse); // never shows a tick that is not stored
      expect(find.textContaining('Could not save the approval'), findsOneWidget);
      expect(backend.ticked, isEmpty);
      backend.failSaves = false;
      await tester.pump(const Duration(seconds: 5));
      await tapCheck(tester, first);
      expect(backend.ticked, {first.userId});
    });

    testWidgets('a tick is not a transfer: Transferred Bonus and the totals are unchanged', (tester) async {
      final before = UserTableData.fromJson(realJson());
      await open(tester, newApp());
      await tapCheck(tester, first);
      final after = UserTableData.fromJson({...realJson(), 'selected_user_ids': backend.ticked.toList()});
      expect(after.rows.map((r) => r.transferredBonus), before.rows.map((r) => r.transferredBonus));
      expect(UserTableTotals.of(after.rows).transferred, UserTableTotals.of(before.rows).transferred);
      expect(backend.calls.where((c) => c.startsWith('POST') || c.startsWith('PATCH')), isEmpty);
    });

    testWidgets('phone: the saved ticks come back, and a card opens to show every RM REPORT column', (tester) async {
      final repo = newApp();
      await open(tester, repo, size: const Size(360, 780));
      await tapCheck(tester, first);
      await close(tester);
      await open(tester, repo, size: const Size(360, 780));
      expect(checked(tester, first), isTrue);

      expect(find.byKey(Key('details-${first.userId}')), findsNothing);
      await tester.tap(find.byKey(Key('expand-${first.userId}')));
      await tester.pumpAndSettle();
      final details = find.byKey(Key('details-${first.userId}'));
      for (final label in ['Client Activity', 'Actual Bonus', 'Default Bonus']) {
        expect(find.descendant(of: details, matching: find.text(label)), findsOneWidget);
      }
      // the other five are on the card itself: Username, Surplus, Weekly P/L, Transferred, Checkbox
      expect(find.text('Surplus'), findsWidgets);
      expect(find.text('Weekly P/L'), findsWidgets);
      expect(find.text('Transferred'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(Key('expand-${first.userId}')));
      await tester.pumpAndSettle();
      expect(details, findsNothing);
    });
  });
}

class _Failing implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
          RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async =>
      ResponseBody.fromString('{"detail":"boom"}', 500, headers: {
        Headers.contentTypeHeader: ['application/json']
      });

  @override
  void close({bool force = false}) {}
}
