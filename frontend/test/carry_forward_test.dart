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
import 'package:numberspeaks_app/models/bonus_result.dart';
import 'package:numberspeaks_app/models/carry_forward.dart';
import 'package:numberspeaks_app/models/report_summary.dart';
import 'package:numberspeaks_app/models/user_profile.dart';
import 'package:numberspeaks_app/repositories/report_repository.dart';
import 'package:numberspeaks_app/screens/carry_forward_upload_screen.dart';
import 'package:numberspeaks_app/screens/reports_screen.dart';
import 'package:numberspeaks_app/services/bonus_api_service.dart';
import 'package:numberspeaks_app/services/referrals_api_service.dart';
import 'package:numberspeaks_app/services/reports_api_service.dart';
import 'package:numberspeaks_app/services/settings_api_service.dart';
import 'package:numberspeaks_app/services/users_api_service.dart';
import 'package:numberspeaks_app/services/whatsapp_api_service.dart';
import 'package:numberspeaks_app/widgets/carry_forward_widgets.dart';
import 'package:provider/provider.dart';

// Carry Forward Bonus (SURPLUS PDF): parsing of the new fields, the read-only display, the
// separate button + per-week file status on the Reports tab, and the preview -> confirm flow.
// The imported value is reference data: nothing here may suggest it is part of a payable figure.

Map<String, dynamic> _resultJson({double? cf, String status = 'not_uploaded', double payable = 300}) => {
      'bonus_result_id': 'b1',
      'report_id': 'r1',
      'user_id': 'u1',
      'user_name': 'Sam',
      'calculation_status': 'calculated',
      'personal_adjustment': 300,
      'referral_adjustment': 0,
      'previous_balance': 0,
      'final_balance': payable,
      'payable_bonus': payable,
      'bonus_amount': payable,
      'carry_forward_balance': 0,
      'carry_forward_bonus_amount': cf,
      'carry_forward_bonus_status': status,
      'carry_forward_bonus_version': cf == null ? null : 1,
      'carry_forward_bonus_source_file': cf == null ? null : 'SURPLUS_wk1.pdf',
      'carry_forward_bonus_submitted_at': cf == null ? null : '2026-12-08T17:26:12+05:30',
    };

const _matchedRow = {
  'row_number': 1, 'page': 1, 'username': 'U100', 'raw_amount': '200', 'amount': 200, 'status': 'matched',
};

Map<String, dynamic> _previewJson({bool requiresReplace = false}) => {
      'report_id': 'r1',
      'week_label': '5-11 Oct 2026',
      'file_name': 'surplus.pdf',
      'file_hash': 'abc123',
      'pages_processed': 12,
      'total_rows': 3,
      'matched_count': 2,
      'unmatched_count': 1,
      'duplicate_count': 0,
      'invalid_amount_count': 0,
      'parse_error_count': 0,
      'zero_count': 1,
      'positive_count': 1,
      'total_amount': 200,
      'report_user_count': 4,
      'users_without_entry_count': 2,
      'users_without_entry': ['U300', 'U400'],
      'rows': [
        _matchedRow,
        {'row_number': 2, 'page': 1, 'username': 'U200', 'raw_amount': '0', 'amount': 0, 'status': 'matched'},
        {
          'row_number': 3, 'page': 2, 'username': 'STRANGER', 'raw_amount': '9', 'amount': 9, 'status': 'unmatched',
          'message': 'No user with this exact username in the selected weekly report.',
        },
      ],
      'warnings': [],
      'skipped_count': 1,
      'can_confirm': true,
      'blocking_reasons': [],
      'existing_import': requiresReplace
          ? {
              'import_id': 'i1', 'report_id': 'r1', 'version': 1, 'status': 'active', 'file_name': 'old.pdf',
              'file_hash': 'zzz', 'submitted_at': '2026-12-01T10:00:00+05:30',
            }
          : null,
      'requires_replace': requiresReplace,
      'identical_to_existing': false,
    };

class _FakeBackend implements HttpClientAdapter {
  bool replaceNeeded = false;
  final calls = <String>[];
  final importFields = <String, String>{};

  final reports = <Map<String, dynamic>>[
    {
      'report_id': 'r1', 'file_name': 'main1.pdf', 'status': 'completed', 'period_start': '2026-10-05',
      'period_end': '2026-10-11', 'user_count': 4, 'uploaded_at': '2026-10-12T10:00:00+00:00',
      'calculated_at': '2026-10-12T10:00:05+00:00', 'total_payable': 300, 'payable_user_count': 1,
    },
    {
      'report_id': 'r2', 'file_name': 'main2.pdf', 'status': 'completed', 'period_start': '2026-10-12',
      'period_end': '2026-10-18', 'user_count': 4, 'uploaded_at': '2026-10-19T10:00:00+00:00',
      'calculated_at': '2026-10-19T10:00:05+00:00', 'total_payable': 0, 'payable_user_count': 0,
      'carry_forward_file_name': 'SURPLUS_wk2.pdf', 'carry_forward_version': 2,
      'carry_forward_submitted_at': '2026-10-20T09:15:00+05:30', 'carry_forward_matched_count': 3,
    },
  ];

  ResponseBody _json(Object body, [int status = 200]) =>
      ResponseBody.fromString(jsonEncode(body), status, headers: {
        Headers.contentTypeHeader: ['application/json'],
      });

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? r, Future<void>? c) async {
    calls.add('${o.method} ${o.path}');
    if (o.method == 'GET') return _json(reports);
    if (o.path.endsWith('/carry-forward/preview')) return _json(_previewJson(requiresReplace: replaceNeeded));
    if (o.path.endsWith('/carry-forward')) {
      final data = o.data;
      if (data is FormData) {
        for (final f in data.fields) {
          importFields[f.key] = f.value;
        }
      }
      return _json({
        'imported': {
          'import_id': 'i2', 'report_id': 'r1', 'version': replaceNeeded ? 2 : 1, 'status': 'active',
          'file_name': 'surplus.pdf', 'file_hash': 'abc123', 'matched_count': 2, 'skipped_count': 1,
          'total_amount': 200, 'submitted_at': '2026-12-08T17:26:12+05:30',
        },
        'replaced_import_id': replaceNeeded ? 'i1' : null,
      }, 201);
    }
    return _json({});
  }

  @override
  void close({bool force = false}) {}
}

class _FakePicker extends FilePicker with MockPlatformInterfaceMixin {
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    return FilePickerResult([PlatformFile(name: 'surplus.pdf', size: bytes.length, bytes: bytes)]);
  }
}

void main() {
  group('models', () {
    test('a BonusResult without an import has NO amount (null, never 0)', () {
      final r = BonusResult.fromJson(_resultJson());
      expect(r.carryForwardBonusAmount, isNull);
      expect(r.carryForwardBonusStatus, 'not_uploaded');
    });

    test('an old backend response without the new keys still parses', () {
      final json = _resultJson()..removeWhere((k, _) => k.startsWith('carry_forward_bonus'));
      final r = BonusResult.fromJson(json);
      expect(r.carryForwardBonusAmount, isNull);
      expect(r.carryForwardBonusStatus, 'not_uploaded');
    });

    test('the imported amount is parsed separately from every payable figure', () {
      final r = BonusResult.fromJson(_resultJson(cf: 200, status: 'imported'));
      expect(r.carryForwardBonusAmount, 200);
      expect(r.carryForwardBonusSourceFile, 'SURPLUS_wk1.pdf');
      // 300 personal bonus + 200 carry forward: the payable stays 300 (not 500, not 100)
      expect(r.payableBonus, 300);
      expect(r.finalBalance, 300);
      expect(r.payable, 300);
      expect(r.personalAdjustment, 300);
      expect(r.previousBalance, 0);
      expect(r.carryForwardBalance, 0);
    });

    test('an explicit 0 is kept as 0, distinct from no value', () {
      final r = BonusResult.fromJson(_resultJson(cf: 0, status: 'imported'));
      expect(r.carryForwardBonusAmount, 0);
      expect(r.carryForwardBonusAmount, isNot(isNull));
    });

    test('copyWith (e.g. after a WhatsApp send) keeps the imported value', () {
      final r = BonusResult.fromJson(_resultJson(cf: 200, status: 'imported'));
      final sent = r.copyWith(sendStatus: 'sent');
      expect(sent.carryForwardBonusAmount, 200);
      expect(sent.carryForwardBonusStatus, 'imported');
      expect(sent.carryForwardBonusVersion, 1);
      expect(sent.carryForwardBonusSubmittedAt, '2026-12-08T17:26:12+05:30');
      expect(sent.payable, 300);
    });

    test('weekly history entries carry the value per week', () {
      final w = UserWeeks.fromJson({
        'user': {'user_id': 'u', 'name': 'Amy'},
        'weeks': [
          {
            'report_id': 'r2', 'bonus_result_id': 'b2', 'is_current': true, 'profit_loss': -2000,
            'personal_adjustment': 60, 'referral_adjustment': 0, 'previous_balance': 0, 'final_balance': 60,
            'payable_bonus': 60, 'carry_forward_balance': 0, 'carry_forward_bonus_amount': 222,
            'carry_forward_bonus_status': 'imported', 'carry_forward_bonus_version': 2,
            'carry_forward_bonus_source_file': 's2.pdf',
          },
          {
            'report_id': 'r1', 'bonus_result_id': 'b1', 'is_current': false, 'profit_loss': -1000,
            'personal_adjustment': 30, 'referral_adjustment': 0, 'previous_balance': 0, 'final_balance': 30,
            'payable_bonus': 30, 'carry_forward_balance': 0,
          },
        ],
      });
      expect(w.weeks[0].carryForwardBonusAmount, 222);
      expect(w.weeks[0].payableBonus, 60);
      expect(w.weeks[1].carryForwardBonusAmount, isNull);
      expect(w.weeks[1].carryForwardBonusStatus, 'not_uploaded');
    });

    test('ReportSummary shows the attached SURPLUS PDF', () {
      final s = ReportSummary.fromJson(_FakeBackend().reports[1]);
      expect(s.hasCarryForward, isTrue);
      expect(s.carryForwardFileName, 'SURPLUS_wk2.pdf');
      expect(s.carryForwardVersion, 2);
      expect(ReportSummary.fromJson(_FakeBackend().reports[0]).hasCarryForward, isFalse);
    });

    test('the submission time is shown as recorded in India, not shifted to the device zone', () {
      expect(formatIst('2026-12-08T17:26:12+05:30'), '8 Dec 2026, 5:26 PM IST');
      expect(formatIst('2026-12-08T00:05:00+05:30'), '8 Dec 2026, 12:05 AM IST');
      expect(formatIst('2026-12-08T12:00:00+05:30'), '8 Dec 2026, 12:00 PM IST');
      expect(formatIst(null), '—');
    });

    test('preview parses counts, rows and the replace flag', () {
      final p = CarryForwardPreview.fromJson(_previewJson(requiresReplace: true));
      expect(p.matchedCount, 2);
      expect(p.zeroCount, 1);
      expect(p.rows.map((r) => r.status), [
        CarryForwardRowStatus.matched,
        CarryForwardRowStatus.matched,
        CarryForwardRowStatus.unmatched,
      ]);
      expect(p.rows[1].amount, 0);
      expect(p.requiresReplace, isTrue);
      expect(p.existingImport!.version, 1);
    });
  });

  group('CarryForwardBlock', () {
    Future<void> pump(WidgetTester tester, {double? amount, required String status}) => tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: Scaffold(body: CarryForwardBlock(amount: amount, status: status, version: 1, sourceFile: 'f.pdf')),
          ),
        );

    testWidgets('shows the label, the amount and that it is reference only', (tester) async {
      await pump(tester, amount: 200, status: 'imported');
      expect(find.text('Carry Forward Bonus (SURPLUS PDF)'), findsOneWidget);
      expect(find.text('₹200.00'), findsOneWidget);
      expect(find.textContaining('not part of Final Payable'), findsOneWidget);
    });

    testWidgets('an explicit zero shows ₹0.00', (tester) async {
      await pump(tester, amount: 0, status: 'imported');
      expect(find.text('₹0.00'), findsOneWidget);
    });

    testWidgets('a user missing from the PDF shows a dash and why, never 0', (tester) async {
      await pump(tester, amount: null, status: 'not_in_pdf');
      expect(find.text('—'), findsOneWidget);
      expect(find.text('₹0.00'), findsNothing);
      expect(find.textContaining('Not listed in the SURPLUS PDF'), findsOneWidget);
    });

    testWidgets('a week without a PDF shows a dash and says so', (tester) async {
      await pump(tester, amount: null, status: 'not_uploaded');
      expect(find.text('—'), findsOneWidget);
      expect(find.textContaining('No SURPLUS PDF uploaded'), findsOneWidget);
    });
  });

  group('screens', () {
    late _FakeBackend backend;
    late ReportRepository repo;

    setUp(() {
      dotenv.testLoad(fileInput: '');
      FilePicker.platform = _FakePicker();
      backend = _FakeBackend();
      final api = ApiClient(dio: Dio(BaseOptions(baseUrl: 'http://fake/api/v1'))..httpClientAdapter = backend);
      repo = ReportRepository(
        reportsApi: ReportsApiService(api),
        bonusApi: BonusApiService(api),
        referralsApi: ReferralsApiService(api),
        usersApi: UsersApiService(api),
        settingsApi: SettingsApiService(api),
        whatsappApi: WhatsAppApiService(api),
      );
    });

    Future<void> pump(WidgetTester tester, Widget home) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ChangeNotifierProvider<ReportRepository>.value(
        value: repo,
        child: MaterialApp(theme: AppTheme.light, home: home),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('Reports tab: a separate Carry Forward Bonus button sits beside Upload Report', (tester) async {
      await pump(tester, const Scaffold(body: ReportsTab()));
      expect(find.text('Upload Report'), findsOneWidget);
      expect(find.byKey(const Key('carry-forward-button')), findsOneWidget);
      expect(find.text('Carry Forward Bonus'), findsOneWidget);
    });

    testWidgets('Reports tab: each week shows BOTH PDF names and their upload status', (tester) async {
      await pump(tester, const Scaffold(body: ReportsTab()));
      final week1 = find.byKey(const Key('report-files-r1'));
      final week2 = find.byKey(const Key('report-files-r2'));
      expect(find.descendant(of: week1, matching: find.text('main1.pdf')), findsOneWidget);
      expect(find.descendant(of: week1, matching: find.text('No Carry Forward PDF')), findsOneWidget);
      expect(find.descendant(of: week1, matching: find.text('Attach')), findsOneWidget);
      expect(find.descendant(of: week2, matching: find.text('main2.pdf')), findsOneWidget);
      expect(find.descendant(of: week2, matching: find.text('SURPLUS_wk2.pdf  •  v2')), findsOneWidget);
      expect(find.descendant(of: week2, matching: find.text('Replace')), findsOneWidget);
      // uploaded = a tick on each uploaded file (main + Carry Forward on week 2, main only on week 1)
      expect(find.descendant(of: week1, matching: find.byIcon(Icons.check_circle)), findsOneWidget);
      expect(find.descendant(of: week2, matching: find.byIcon(Icons.check_circle)), findsNWidgets(2));
      // the submission details live in the tooltip of the Carry Forward line, in IST
      expect(find.byTooltip('Version 2  •  3 user(s)  •  submitted 20 Oct 2026, 9:15 AM IST'), findsOneWidget);
    });

    testWidgets('no week is pre-selected: the preview stays disabled until a week AND a PDF are chosen', (tester) async {
      await pump(tester, const CarryForwardUploadScreen());
      ElevatedButton button() => tester.widget<ElevatedButton>(find.byKey(const Key('carry-forward-preview-button')));
      expect(button().onPressed, isNull);
      expect(find.text('Select the week this PDF belongs to'), findsOneWidget);

      await tester.tap(find.byKey(const Key('carry-forward-pick-file')));
      await tester.pumpAndSettle();
      expect(button().onPressed, isNull, reason: 'a PDF alone is not enough: the week must be chosen');
      expect(backend.calls.where((c) => c.contains('carry-forward')), isEmpty);
    });

    testWidgets('preview -> acknowledge -> confirmation names the week -> import (nothing saved before)', (tester) async {
      await pump(tester, const CarryForwardUploadScreen());
      await tester.tap(find.byKey(const Key('carry-forward-week-dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('main1.pdf').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('carry-forward-pick-file')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('carry-forward-preview-button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('carry-forward-preview')), findsOneWidget);
      expect(backend.calls, contains('POST /reports/r1/carry-forward/preview'));
      expect(backend.calls, isNot(contains('POST /reports/r1/carry-forward')), reason: 'a preview saves nothing');
      expect(find.textContaining('not in this PDF'), findsOneWidget);

      // The skipped row must be acknowledged before Confirm is available.
      ElevatedButton confirm() => tester.widget<ElevatedButton>(find.byKey(const Key('carry-forward-confirm-button')));
      expect(confirm().onPressed, isNull);
      await tester.ensureVisible(find.byKey(const Key('carry-forward-acknowledge')));
      await tester.tap(find.byKey(const Key('carry-forward-acknowledge')));
      await tester.pumpAndSettle();
      expect(confirm().onPressed, isNotNull);

      await tester.ensureVisible(find.byKey(const Key('carry-forward-confirm-button')));
      await tester.tap(find.byKey(const Key('carry-forward-confirm-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('carry-forward-confirm-dialog')), findsOneWidget);
      expect(find.textContaining('5–11 Oct 2026'), findsWidgets);
      expect(find.textContaining('Final Payable are not changed'), findsOneWidget);
      expect(backend.calls, isNot(contains('POST /reports/r1/carry-forward')), reason: 'still nothing saved');

      await tester.tap(find.byKey(const Key('carry-forward-confirm-yes')));
      await tester.pumpAndSettle();
      expect(backend.calls, contains('POST /reports/r1/carry-forward'));
      expect(backend.importFields['expected_file_hash'], 'abc123');
      expect(backend.importFields['acknowledge_skipped'], 'true');
      expect(backend.importFields.containsKey('replace'), isFalse);
      // never an amount, an owner or a timestamp from the client
      expect(backend.importFields.keys.toSet(), {'expected_file_hash', 'acknowledge_skipped'});
      expect(find.byKey(const Key('carry-forward-done')), findsOneWidget);
      expect(find.textContaining('IST'), findsWidgets);
    });

    testWidgets('a second PDF for the week needs a reason and is sent as an explicit replacement', (tester) async {
      backend.replaceNeeded = true;
      await pump(tester, const CarryForwardUploadScreen(initialReportId: 'r1'));
      await tester.tap(find.byKey(const Key('carry-forward-pick-file')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('carry-forward-preview-button')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('carry-forward-acknowledge')));
      await tester.tap(find.byKey(const Key('carry-forward-acknowledge')));
      await tester.pumpAndSettle();
      ElevatedButton confirm() => tester.widget<ElevatedButton>(find.byKey(const Key('carry-forward-confirm-button')));
      expect(confirm().onPressed, isNull, reason: 'a replacement needs a reason');

      await tester.enterText(find.byKey(const Key('carry-forward-replace-reason')), 'amount typo in v1');
      await tester.pumpAndSettle();
      expect(confirm().onPressed, isNotNull);
      await tester.ensureVisible(find.byKey(const Key('carry-forward-confirm-button')));
      await tester.tap(find.byKey(const Key('carry-forward-confirm-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('carry-forward-confirm-yes')));
      await tester.pumpAndSettle();

      expect(backend.importFields['replace'], 'true');
      expect(backend.importFields['replace_reason'], 'amount typo in v1');
      expect(find.textContaining('Replaced with version 2'), findsOneWidget);
    });
  });
}
