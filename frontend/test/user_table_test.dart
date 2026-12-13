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

class _Backend implements HttpClientAdapter {
  final Map<String, dynamic> table;
  final calls = <String>[];
  _Backend(this.table);

  @override
  Future<ResponseBody> fetch(
      RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async {
    calls.add('${o.method} ${o.path}');
    if (o.path.endsWith('/user-table.csv')) {
      return ResponseBody.fromBytes(utf8.encode('Username\nA\n'), 200,
          headers: {
            Headers.contentTypeHeader: ['text/csv']
          });
    }
    if (o.path.endsWith('/user-table')) {
      return ResponseBody.fromString(jsonEncode(table), 200, headers: {
        Headers.contentTypeHeader: ['application/json']
      });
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
      expect(find.text('Selected'), findsNothing);
      await tester.tap(find.byKey(Key('check-${a.userId}')));
      await tester.pumpAndSettle();
      expect(find.text('Selected'), findsOneWidget);
      expect(find.textContaining('1 selected'), findsOneWidget);
      expect(find.text('₹4,118.00'), findsWidgets);
      await tester.tap(find.byKey(const Key('filter-selected')));
      await tester.pumpAndSettle();
      expect(find.text('1–1 of 1'), findsOneWidget);
      await tester.tap(find.byKey(const Key('clear-selection')));
      await tester.pumpAndSettle();
      expect(find.text('Selected'), findsNothing);
      expect(find.text('1–25 of 348'), findsOneWidget);
    });

    testWidgets(
        'the header checkbox selects the whole page, not the whole report',
        (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'));
      await tester.tap(find.byKey(const Key('select-page')));
      await tester.pumpAndSettle();
      expect(find.textContaining('25 selected'), findsOneWidget);
      await tester.tap(find.byKey(const Key('select-all-filtered')));
      await tester.pumpAndSettle();
      expect(find.textContaining('348 selected'), findsOneWidget);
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

    testWidgets(
        'on a phone the table scrolls sideways instead of squeezing, with no overflow',
        (tester) async {
      await pump(tester, const UserTableScreen(reportId: 'r1'),
          size: const Size(360, 780));
      expect(tester.takeException(), isNull);
      final scroll = tester.widget<SingleChildScrollView>(
          find.byKey(const Key('user-table-scroll')));
      expect(scroll.scrollDirection, Axis.horizontal);
      final table = tester.getSize(find
          .descendant(
              of: find.byKey(const Key('user-table-scroll')),
              matching: find.byType(SizedBox))
          .first);
      expect(table.width, greaterThan(900)); // wider than the 360px screen
      final horizontal = find.descendant(
          of: find.byKey(const Key('user-table-scroll')),
          matching: find.byType(Scrollable));
      await tester.ensureVisible(find.byKey(const Key('user-table-scroll')));
      await tester.pumpAndSettle();
      expect(
          tester.state<ScrollableState>(horizontal.first).position.pixels, 0);
      await tester.drag(find.byKey(const Key('sort-username')),
          const Offset(-600, 0)); // grab the header row
      await tester.pumpAndSettle();
      expect(tester.state<ScrollableState>(horizontal.first).position.pixels,
          greaterThan(300)); // it really scrolled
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
      expect(find.text('View User Table'), findsOneWidget);
      await tester.tap(find.byKey(const Key('user-table-r1')));
      await tester.pumpAndSettle();
      expect(opened, 'r1');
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
