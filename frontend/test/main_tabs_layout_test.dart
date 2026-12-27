import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:numberspeaks_app/core/api_client.dart';
import 'package:numberspeaks_app/core/app_theme.dart';
import 'package:numberspeaks_app/repositories/auth_repository.dart';
import 'package:numberspeaks_app/repositories/report_repository.dart';
import 'package:numberspeaks_app/routing/app_router.dart';
import 'package:numberspeaks_app/models/bonus_result.dart';
import 'package:numberspeaks_app/routing/app_routes.dart';
import 'package:numberspeaks_app/screens/main_shell.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:numberspeaks_app/widgets/app_bottom_nav.dart';
import 'package:numberspeaks_app/widgets/ui_kit.dart';
import 'package:provider/provider.dart';

/// The five main tabs (Dashboard, Reports, Results, Account, Settings): each
/// is rendered at phone / tablet / desktop sizes and enlarged fonts with
/// realistic data; any layout exception (overflow etc.) fails the test.
///
/// Set `SCREENSHOT_DIR=/some/dir` to also write a PNG of every tab/size
/// (`SCREENSHOT_DIR=/tmp/shots flutter test test/main_tabs_layout_test.dart`).
class _FakeAuth extends ChangeNotifier implements AuthRepository {
  @override
  bool isLoading = false;
  @override
  String? lastError;
  @override
  bool get isLoggedIn => true;
  @override
  String? get userEmail => 'test@gmail.com';
  @override
  String? get userId => '211f3d10-bbcf-4e52-be0d-c3d86fbfe7ec';
  @override
  DateTime? get sessionExpiresAt => DateTime(2026, 12, 4, 17, 3);
  @override
  Future<bool> login({required String email, required String password}) async => true;
  @override
  Future<void> logout() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _row(int i) => {
      'bonus_result_id': 'b$i',
      'report_id': 'r1',
      'user_id': 'u$i',
      'user_name': ['949AMAN', '900HEMANTH', 'A_very_long_user_identifier_number_77', 'user3'][i % 4],
      'whatsapp_number': i == 0 ? null : '919876543210',
      'level': 'User',
      'casino_pts': 1234.5,
      'sport_pts': 98.25,
      'third_party_pts': 0,
      'profit_loss': -33900.79,
      'ptype': 'Agent',
      'calculation_status': 'calculated',
      'previous_report_total': 31350.47,
      'current_report_total': -33900.79,
      'weekly_change': -65251.26,
      'bonus_basis': -65251.26,
      'personal_adjustment': 1957.54,
      'referral_adjustment': 0.0,
      'previous_balance': -940.51,
      'final_balance': 1017.03,
      'payable_bonus': i.isEven ? 1017.03 : 0,
      'carry_forward_balance': i.isEven ? 0 : -500.5,
      'send_status': 'pending',
    };

class _Backend implements HttpClientAdapter {
  dynamic _body(RequestOptions o) {
    final p = o.path;
    if (RegExp(r'/reports/[^/]+/results/[^/]+$').hasMatch(p)) return _row(0);
    if (p.endsWith('/history')) {
      return {
        'user': {'user_id': 'u0', 'name': '949AMAN', 'level': 'User', 'whatsapp_number': null, 'carry_forward_balance': 0},
        'history': [
          {
            'history_id': 'h1', 'run_id': 'x', 'report_id': 'r1', 'period_start': '2026-10-26', 'period_end': '2026-11-01',
            'calculated_at': '2026-10-22T18:37:00+00:00', 'profit_loss': -33900.79, 'personal_rate': 0.03,
            'personal_adjustment': 1957.54, 'referral_adjustment': 0, 'previous_balance': -940.51,
            'final_balance': 1017.03, 'payable_bonus': 1017.03, 'carry_forward_balance': 0,
          }
        ],
      };
    }
    if (p.endsWith('/weeks')) {
      return {
        'weeks': [
          for (final w in [
            ['r1', '2026-10-26', '2026-11-01', true, -33900.79, 31350.47, -65251.26, 1957.54, -940.51, 1017.03],
            ['r2', '2026-10-19', '2026-10-25', false, 31350.47, 0.0, 31350.47, -940.51, 0.0, 0.0],
          ])
            {
              'report_id': w[0], 'bonus_result_id': 'b${w[0]}', 'period_start': w[1], 'period_end': w[2],
              'is_current': w[3], 'profit_loss': w[4], 'previous_report_total': w[5], 'weekly_change': w[6],
              'personal_adjustment': w[7], 'referral_adjustment': 0.0, 'previous_balance': w[8],
              'final_balance': w[9], 'payable_bonus': w[9], 'carry_forward_balance': 0.0,
            }
        ],
      };
    }
    if (RegExp(r'/users/[^/]+$').hasMatch(p)) return {'user_id': 'u0', 'name': '949AMAN', 'level': 'User'};
    if (p.endsWith('/results')) return [for (var i = 0; i < 6; i++) _row(i)];
    if (p.endsWith('/referrals')) return [];
    if (p.endsWith('/users')) return [];
    if (p.endsWith('/settings')) return {'personal_rate': 0.03, 'referral_rate': 0.1};
    if (RegExp(r'/reports/[^/]+$').hasMatch(p)) return _reports[0];
    if (p.endsWith('/reports')) return _reports;
    return {};
  }

  static final _reports = [
    {
      'report_id': 'r1', 'file_name': 'a.pdf', 'status': 'completed',
      'period_start': '2026-10-26', 'period_end': '2026-11-01',
      'user_count': 174, 'payable_user_count': 12, 'total_payable': 2592.07,
      'uploaded_at': '2026-10-22T18:37:00+00:00', 'calculated_at': '2026-10-22T18:38:00+00:00',
    },
    {
      'report_id': 'r2', 'file_name': 'b.pdf', 'status': 'completed',
      'period_start': '2026-10-19', 'period_end': '2026-10-25',
      'user_count': 280, 'payable_user_count': 186, 'total_payable': 260530.97,
      'uploaded_at': '2026-10-22T18:14:00+00:00', 'calculated_at': '2026-10-22T18:15:00+00:00',
    },
    {
      'report_id': 'r3', 'file_name': 'Party Profit Loss (1) - a rather long report file name.pdf',
      'status': 'processing', 'user_count': 0, 'payable_user_count': 0, 'total_payable': null,
      'uploaded_at': '2026-10-23T09:00:00+00:00',
    },
  ];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async =>
      ResponseBody.fromString(jsonEncode(_body(o)), 200,
          headers: {Headers.contentTypeHeader: ['application/json']});

  @override
  void close({bool force = false}) {}
}

const _sizes = <String, Size>{
  'small phone 320x568': Size(320, 568),
  'phone 360x740': Size(360, 740),
  'phone 390x844': Size(390, 844),
  'large phone 430x932': Size(430, 932),
  'tablet 768x1024': Size(768, 1024),
  'desktop 1280x800': Size(1280, 800),
};

const _tabs = ['Home', 'Reports', 'Results', 'Account', 'Settings'];

Future<void> _loadFonts() async {
  // Real glyphs instead of the test font's boxes, so screenshots are readable.
  final root = Platform.environment['FLUTTER_ROOT'] ??
      File(Platform.resolvedExecutable).parent.parent.parent.parent.path;
  final fonts = '$root/bin/cache/artifacts/material_fonts';
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(File('$fonts/$f').readAsBytes().then((b) => ByteData.view(b.buffer)));
    }
    await loader.load();
  }

  await load('Roboto', ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf', 'Roboto-Black.ttf']);
  await load('MaterialIcons', ['MaterialIcons-Regular.otf']);
}

void main() {
  late ReportRepository repo;
  final shotDir = Platform.environment['SCREENSHOT_DIR'];
  final shotKey = GlobalKey();

  setUpAll(() async {
    if (shotDir != null) await _loadFonts();
  });

  setUp(() {
    dotenv.testLoad(fileInput: '');
    final api = ApiClient(dio: Dio(BaseOptions(baseUrl: 'http://fake/api/v1'))..httpClientAdapter = _Backend());
    repo = ReportRepository(
      reportsApi: ReportsApiService(api),
      bonusApi: BonusApiService(api),
      referralsApi: ReferralsApiService(api),
      usersApi: UsersApiService(api),
      settingsApi: SettingsApiService(api),
      whatsappApi: WhatsAppApiService(api),
    );
  });

  Widget app(double scale) => MultiProvider(
        providers: [
          ChangeNotifierProvider<ReportRepository>.value(value: repo),
          ChangeNotifierProvider<AuthRepository>.value(value: _FakeAuth()),
        ],
        child: RepaintBoundary(
          key: shotKey,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.light,
            onGenerateRoute: AppRouter.onGenerateRoute,
            builder: (context, c) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
              child: c!,
            ),
            home: const MainShell(),
          ),
        ),
      );

  Future<void> settle(WidgetTester tester) async {
    // Real time for the banner image to decode, then let the UI catch up.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
    await tester.pumpAndSettle();
  }

  Future<void> goTo(WidgetTester tester, String tab) async {
    await tester.tap(find.descendant(of: find.byType(AppBottomNav), matching: find.text(tab)));
    await settle(tester);
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (shotDir == null) return;
    await tester.runAsync(() async {
      final boundary = shotKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      Directory(shotDir).createSync(recursive: true);
      File('$shotDir/$name.png').writeAsBytesSync(bytes.buffer.asUint8List());
    });
  }

  for (final scale in [1.0, 1.4]) {
    for (final size in _sizes.entries) {
      testWidgets('all five tabs @ ${size.key} x$scale', (tester) async {
        tester.view.physicalSize = size.value;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final errors = <String>[];
        final previous = FlutterError.onError;
        FlutterError.onError = (details) {
          final text = details.toString();
          final where = RegExp(r'lib/[\w/]+\.dart:\d+').firstMatch(text)?.group(0) ?? '?';
          errors.add('${details.exceptionAsString().split('\n').first} [$where]');
        };
        try {
          await tester.pumpWidget(app(scale));
          await settle(tester);
          for (final tab in _tabs) {
            await goTo(tester, tab);
            if (scale == 1.0) await shot(tester, '${size.key.split(' ').last}_${tab.toLowerCase()}');
          }
        } finally {
          FlutterError.onError = previous;
        }
        expect(errors, isEmpty);
      });
    }
  }

  // Results with the filter panel open, and the user detail screen.
  for (final scale in [1.0, 1.4]) {
    for (final size in _sizes.entries) {
      testWidgets('results filters + user detail @ ${size.key} x$scale', (tester) async {
        tester.view.physicalSize = size.value;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final errors = <String>[];
        final previous = FlutterError.onError;
        FlutterError.onError = (details) {
          final text = details.toString();
          final where = RegExp(r'lib/[\w/]+\.dart:\d+').firstMatch(text)?.group(0) ?? '?';
          errors.add('${details.exceptionAsString().split('\n').first} [$where]');
        };
        try {
          await tester.pumpWidget(app(scale));
          await settle(tester);
          await goTo(tester, 'Results');
          await tester.tap(find.byKey(const Key('results-options-toggle')));
          await settle(tester);
          if (scale == 1.0) await shot(tester, '${size.key.split(' ').last}_results_filters');
          await tester.tap(find.byKey(const Key('results-options-toggle')));
          await settle(tester);
          // Expand the first card (phone card layout only).
          final toggle = find.byKey(const Key('result-toggle-b0'));
          if (toggle.evaluate().isNotEmpty) {
            await tester.tap(toggle);
            await settle(tester);
            if (scale == 1.0) await shot(tester, '${size.key.split(' ').last}_results_expanded');
          }

          final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
          nav.pushNamed(AppRoutes.userDetail,
              arguments: UserDetailArgs(
                userId: 'u0',
                userName: '949AMAN',
                reportId: 'r1',
                initialResult: BonusResult.fromJson(_row(0)),
              ));
          await settle(tester);
          if (scale == 1.0) await shot(tester, '${size.key.split(' ').last}_detail_top');
          await tester.drag(find.byType(SingleChildScrollView).last, const Offset(0, -2000));
          await settle(tester);
          if (scale == 1.0) await shot(tester, '${size.key.split(' ').last}_detail_bottom');
        } finally {
          FlutterError.onError = previous;
        }
        expect(errors, isEmpty);
      });
    }
  }

  testWidgets('filter panel collapses and user detail shows all sections', (tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(1));
    await settle(tester);
    await goTo(tester, 'Results');

    expect(find.text('Report Controls & Filters'), findsNothing);
    await tester.tap(find.byKey(const Key('results-options-toggle')));
    await settle(tester);
    expect(find.text('Report Controls & Filters'), findsOneWidget);
    for (final t in ['Sort', 'Referral', 'Recalculate', 'TOTAL PAYABLE', 'CARRIED FORWARD']) {
      expect(find.text(t), findsWidgets, reason: t);
    }
    expect(find.textContaining('Send Selected'), findsOneWidget);
    expect(find.textContaining('Send All Eligible'), findsOneWidget);
    // Tapping the blue bar collapses it again.
    await tester.tap(find.text('Report Controls & Filters'));
    await settle(tester);
    expect(find.text('Report Controls & Filters'), findsNothing);

    // Opening a user (Edit, in the expanded card) shows every section.
    await tester.tap(find.text('Details').first);
    await settle(tester);
    await tester.tap(find.text('Edit').first);
    await settle(tester);
    for (final t in [
      'FINAL PAYABLE BONUS',
      'Calculation Breakdown',
      'WhatsApp',
      'Source Report Data',
      'Weekly Bonus',
      'Calculation History',
      'CURRENT',
    ]) {
      expect(find.text(t), findsWidgets, reason: t);
    }
    expect(find.text('₹1,017.03'), findsWidgets);
  });

  testWidgets('result cards are compact, expand on tap and collapse again', (tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(1));
    await settle(tester);
    await goTo(tester, 'Results');

    const detailLabels = [
      'Previous Total', 'Current Total', 'Bonus Basis', 'Win/Loss Previous Balance (Carry Forward)', 'Referral Bonus',
    ];
    // Collapsed: essentials only.
    expect(find.text('949AMAN'), findsWidgets);
    expect(find.text('Payable'), findsWidgets);
    expect(find.text('Loss This Week'), findsWidgets);
    expect(find.text('Personal Bonus'), findsWidgets);
    expect(find.text('WhatsApp'), findsWidgets);
    for (final l in detailLabels) {
      expect(find.text(l), findsNothing, reason: '$l hidden when collapsed');
    }
    expect(find.text('Details'), findsWidgets);

    // Tapping the card body expands it.
    await tester.tap(find.text('949AMAN').first);
    await settle(tester);
    for (final l in detailLabels) {
      expect(find.text(l), findsOneWidget, reason: '$l shown when expanded');
    }
    expect(find.text('Collapse'), findsOneWidget);
    expect(find.text('Edit'), findsOneWidget);

    // Collapse button closes it again.
    await tester.tap(find.text('Collapse'));
    await settle(tester);
    for (final l in detailLabels) {
      expect(find.text(l), findsNothing);
    }

    // The Details button expands too.
    await tester.tap(find.byKey(const Key('result-toggle-b0')));
    await settle(tester);
    expect(find.text('Previous Total'), findsOneWidget);
  });

  testWidgets('bottom bar switches between the five tabs', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(1));
    await settle(tester);

    expect(find.text('Hello \u{1F44B}'), findsOneWidget);
    expect(find.text('Admin'), findsOneWidget);
    await goTo(tester, 'Reports');
    expect(find.text('Your uploads'), findsOneWidget);
    await goTo(tester, 'Results');
    expect(find.text('Bonus calculation'), findsOneWidget);
    await goTo(tester, 'Account');
    expect(find.text('Your profile'), findsOneWidget);
    expect(find.text('test@gmail.com'), findsWidgets);
    await goTo(tester, 'Settings');
    expect(find.text('Preferences'), findsOneWidget);
  });

  testWidgets('dashboard shows the figures, banner and quick actions', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(1));
    await settle(tester);

    expect(find.byType(Image), findsWidgets);
    for (final label in ['Total Reports', 'Users Processed', 'Total Loss', 'Total Bonus', 'WhatsApp Pending']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('Upload Report'), findsOneWidget);
    expect(find.text('Manage Users'), findsOneWidget);
    expect(find.text('View Results'), findsWidgets);

    // "View Results" quick action jumps to the Results tab.
    await tester.tap(find.widgetWithText(InkWell, 'Check calculated bonuses').first, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('Bonus calculation').hitTestable(), findsOneWidget);
  });

  testWidgets('reports tab filters by All / Completed / Processing', (tester) async {
    // Tall enough for all three cards now that each one has a "View User Table" line on a phone.
    tester.view.physicalSize = const Size(390, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(1));
    await settle(tester);
    await goTo(tester, 'Reports');

    Finder cards() => find.text('View Results').hitTestable();
    expect(find.text('26 Oct – 1 Nov 2026').hitTestable(), findsOneWidget);
    expect(cards(), findsNWidgets(2));
    expect(find.text('Review & Calculate').hitTestable(), findsOneWidget);

    await tester.tap(find.descendant(of: find.byType(SegmentedTabs), matching: find.text('Completed')));
    await tester.pumpAndSettle();
    expect(cards(), findsNWidgets(2));
    expect(find.text('Review & Calculate').hitTestable(), findsNothing);

    await tester.tap(find.descendant(of: find.byType(SegmentedTabs), matching: find.text('Processing')));
    await tester.pumpAndSettle();
    expect(cards(), findsNothing);
    expect(find.text('Review & Calculate').hitTestable(), findsOneWidget);
  });
}
