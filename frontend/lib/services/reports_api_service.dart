import '../core/api_client.dart';
import '../core/api_exception.dart';
import '../models/customer_report.dart';
import '../models/date_correction.dart';
import '../models/rm_exemption.dart';
import '../models/bonus_result.dart';
import '../models/carry_forward.dart';
import '../models/report_summary.dart';
import '../models/rm_surplus.dart';
import '../models/user_table.dart';
import '../models/upload_report_response.dart';
import '../models/validation_summary.dart';

/// Talks to the /reports endpoints: history, upload, review/correction and
/// validation. One method per endpoint, no business logic — just request
/// shaping and response parsing. Which admin's data is returned is decided
/// by the backend from the login token, never by anything sent here.
class ReportsApiService {
  ReportsApiService(this._client);

  final ApiClient _client;

  /// GET /api/v1/reports — this admin's report history, newest first.
  /// Archived reports are left out unless [includeArchived] is true.
  Future<List<ReportSummary>> listReports({bool includeArchived = false}) async {
    final list = await _client.getList('/reports', query: includeArchived ? {'include_archived': 'true'} : null);
    return list.map((e) => ReportSummary.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// GET /api/v1/reports/{report_id}
  Future<ReportSummary> getReport(String reportId) async {
    final json = await _client.get('/reports/$reportId');
    return ReportSummary.fromJson(json);
  }

  /// DELETE /api/v1/reports/{report_id} — removes the report, its results,
  /// referral/history records and stored PDF. Answers 204.
  Future<void> deleteReport(String reportId) => _client.delete('/reports/$reportId');

  /// POST /api/v1/reports/{report_id}/archive — hides the report from the list. Nothing is deleted or recalculated.
  Future<ReportSummary> archiveReport(String reportId, {required String reason}) async {
    final json = await _client.post('/reports/$reportId/archive', body: {'reason': reason});
    return ReportSummary.fromJson(json);
  }

  /// POST /api/v1/reports/{report_id}/unarchive — shows it in the list again.
  Future<ReportSummary> unarchiveReport(String reportId) async {
    final json = await _client.post('/reports/$reportId/unarchive');
    return ReportSummary.fromJson(json);
  }

  /// PATCH /api/v1/reports/{report_id}/period — changes the week's start / end dates only. The backend
  /// refuses (409) a change that repeats another week's exact dates or would make a saved calculation wrong;
  /// overlapping another week is allowed.
  Future<ReportSummary> updatePeriod(String reportId, {required String periodStart, required String periodEnd}) async {
    final json = await _client.patch(
      '/reports/$reportId/period',
      body: {'period_start': periodStart, 'period_end': periodEnd},
    );
    return ReportSummary.fromJson(json);
  }

  /// POST /api/v1/reports/{id}/period/preview — old vs new figures if the dates were changed. Writes nothing.
  Future<CorrectionPreview> previewPeriod(String reportId,
      {required String periodStart, required String periodEnd, String? firstReportMode}) async {
    final json = await _client.post('/reports/$reportId/period/preview', body: {
      'period_start': periodStart,
      'period_end': periodEnd,
      if (firstReportMode != null) 'first_report_mode': firstReportMode,
    });
    return CorrectionPreview.fromJson(json);
  }

  /// POST /api/v1/reports/{id}/period/apply — saves the dates and recalculates every affected week. When the
  /// change affects other figures the admin must have reviewed it: [confirm] and the preview's [token].
  Future<CorrectionResult> applyPeriod(String reportId,
      {required String periodStart,
      required String periodEnd,
      required bool confirm,
      String? token,
      String? firstReportMode}) async {
    final json = await _client.post('/reports/$reportId/period/apply', body: {
      'period_start': periodStart,
      'period_end': periodEnd,
      'confirm': confirm,
      if (token != null) 'preview_token': token,
      if (firstReportMode != null) 'first_report_mode': firstReportMode,
    });
    return CorrectionResult.fromJson(json);
  }

  /// GET /api/v1/reports/{report_id}/user-table — the users of this one report, laid out as the RM REPORT table.
  Future<UserTableData> getUserTable(String reportId) async =>
      UserTableData.fromJson(await _client.get('/reports/$reportId/user-table'));

  /// PUT /api/v1/reports/{id}/user-table/selection — ticks (or unticks) users of this one report and
  /// saves it immediately. Returns the report's whole saved selection.
  Future<List<String>> setUserTableSelection(String reportId, List<String> userIds, {required bool selected}) async {
    final json = await _client.put('/reports/$reportId/user-table/selection',
        body: {'user_ids': userIds, 'selected': selected});
    return (json['user_ids'] as List<dynamic>).cast<String>();
  }

  /// DELETE /api/v1/reports/{id}/user-table/selection — Deselect all (this report only).
  Future<void> clearUserTableSelection(String reportId) =>
      _client.delete('/reports/$reportId/user-table/selection');

  // --- RM Report: master SURPLUS, Default Bonus, Transferable Bonus PDF ---------------------------

  /// GET /rm-surplus/master — the one-time import record, pending PDF rows and users that need review.
  Future<MasterStatus> getMasterStatus() async => MasterStatus.fromJson(await _client.get('/rm-surplus/master'));

  /// POST /rm-surplus/master/preview — reads the master SURPLUS PDF, saves nothing.
  Future<MasterPreview> previewMaster({
    required List<int> fileBytes,
    required String fileName,
    void Function(double progress)? onProgress,
  }) async =>
      MasterPreview.fromJson(await _client.uploadPdf('/rm-surplus/master/preview',
          fileBytes: fileBytes, fileName: fileName, onProgress: onProgress));

  /// POST /rm-surplus/master — confirms the one-time import of the previewed PDF.
  Future<MasterImportInfo> importMaster({
    required List<int> fileBytes,
    required String fileName,
    required String expectedFileHash,
    required bool acknowledgeSkipped,
    String? startsOn,
    void Function(double progress)? onProgress,
  }) async {
    final json = await _client.uploadPdf(
      '/rm-surplus/master',
      fileBytes: fileBytes,
      fileName: fileName,
      fields: {
        'expected_file_hash': expectedFileHash,
        'acknowledge_skipped': acknowledgeSkipped ? 'true' : 'false',
        if (startsOn != null) 'starts_on': startsOn,
      },
      onProgress: onProgress,
    );
    return MasterImportInfo.fromJson(json['imported'] as Map<String, dynamic>);
  }

  /// PUT /rm-surplus/master/users/{id} — the admin's explicit initial surplus (or correction) for one user.
  /// The reason is mandatory: the server refuses a value without one and keeps it in the audit log.
  Future<void> setMasterEntry(String userId, double amount, {required String reason}) =>
      _client.put('/rm-surplus/master/users/$userId', body: {'amount': amount, 'reason': reason});

  // --- Bonus Approval rule -----------------------------------------------------------------------

  /// The date from which approval decides the surplus; null = rule off.
  Future<String?> getApprovalRule() async => _ruleDate(await _client.get('/rm-surplus/approval-rule'));

  Future<List<ApprovalWeekPreview>> previewApprovalRule(String startsOn) async =>
      ((await _client.get('/rm-surplus/approval-rule/preview', query: {'starts_on': startsOn}))['weeks']
              as List<dynamic>? ??
              [])
          .map((e) => ApprovalWeekPreview.fromJson(e as Map<String, dynamic>))
          .toList();

  Future<String?> setApprovalRule(String? startsOn) async =>
      _ruleDate(await _client.put('/rm-surplus/approval-rule', body: {'starts_on': startsOn}));

  static String? _ruleDate(Map<String, dynamic> json) {
    if (!json.containsKey('starts_on')) {
      throw const ApiException(kind: ApiErrorKind.unknown, message: 'Could not read the approval rule.');
    }
    return json['starts_on'] as String?;
  }

  // --- Exempted IDs ------------------------------------------------------------------------------

  Future<List<Exemption>> getExemptions() async =>
      (await _client.getList('/rm-exemptions')).map((e) => Exemption.fromJson(e as Map<String, dynamic>)).toList();

  Future<List<ExemptionEvent>> getExemptionHistory() async => (await _client.getList('/rm-exemptions/history'))
      .map((e) => ExemptionEvent.fromJson(e as Map<String, dynamic>))
      .toList();

  Future<void> addExemption(String username, ExemptionType type, {String? reason}) => _client.post('/rm-exemptions',
      body: {'username': username, 'exemption_type': type.wire, if (reason != null) 'reason': reason});

  Future<void> changeExemption(String userId, ExemptionType type, {String? reason}) =>
      _client.put('/rm-exemptions/$userId', body: {'exemption_type': type.wire, if (reason != null) 'reason': reason});

  Future<void> removeExemption(String userId, {String? reason}) => _client.delete(
      '/rm-exemptions/$userId${reason == null ? '' : '?reason=${Uri.encodeQueryComponent(reason)}'}');

  /// GET /rm-surplus/default-bonus — the Global Default Bonus. A reply without it is an error, never assumed.
  Future<double> getGlobalDefaultBonus() async => _globalDefault(await _client.get('/rm-surplus/default-bonus'));

  /// PUT /rm-surplus/default-bonus — applies to report weeks calculated from now on.
  Future<double> setGlobalDefaultBonus(double value, {String? reason}) async =>
      _globalDefault(await _client.put('/rm-surplus/default-bonus',
          body: {'default_bonus': value, if (reason != null && reason.isNotEmpty) 'reason': reason}));

  static double _globalDefault(Map<String, dynamic> json) {
    final value = json['default_bonus'];
    if (value is! num) {
      throw const ApiException(kind: ApiErrorKind.unknown, message: 'Could not read the Global Default Bonus.');
    }
    return value.toDouble();
  }

  /// PUT /reports/{id}/rm-surplus/{user}/default-bonus — edits ONE user's Default Bonus for ONE week.
  Future<LedgerRow> setDefaultBonus(String reportId, String userId, double value, {String? reason}) async =>
      LedgerRow.fromJson(await _client.put('/reports/$reportId/rm-surplus/$userId/default-bonus',
          body: {'default_bonus': value, if (reason != null && reason.isNotEmpty) 'reason': reason}));

  /// GET /reports/{id}/transferable-bonus/preview — what the PDF would contain (writes nothing).
  Future<TransferablePreview> getTransferablePreview(String reportId) async =>
      TransferablePreview.fromJson(await _client.get('/reports/$reportId/transferable-bonus/preview'));

  /// POST /reports/{id}/transferable-bonus/pdf — generates the PDF. Never marks anything as transferred.
  Future<TransferablePdf> generateTransferablePdf(String reportId) async {
    final res = await _client.postForBytes('/reports/$reportId/transferable-bonus/pdf');
    final disposition = res.headers['content-disposition'] ?? '';
    final name = RegExp(r'filename="([^"]+)"').firstMatch(disposition)?.group(1) ?? 'transferable-bonus.pdf';
    return TransferablePdf(
      bytes: res.bytes,
      fileName: name,
      exportNumber: int.tryParse(res.headers['x-export-number'] ?? '') ?? 1,
      reissued: res.headers['x-export-reissued'] == 'true',
      userCount: int.tryParse(res.headers['x-export-users'] ?? '') ?? 0,
      total: double.tryParse(res.headers['x-export-total'] ?? '') ?? 0,
    );
  }

  /// POST /api/v1/reports/upload
  Future<UploadReportResponse> uploadReport({
    required List<int> fileBytes,
    required String fileName,
    String? periodStart,
    String? periodEnd,
    bool replace = false,
    void Function(double progress)? onProgress,
  }) async {
    final json = await _client.uploadPdf(
      '/reports/upload',
      fileBytes: fileBytes,
      fileName: fileName,
      fields: {
        if (periodStart != null) 'period_start': periodStart,
        if (periodEnd != null) 'period_end': periodEnd,
        if (replace) 'replace': 'true',
      },
      onProgress: onProgress,
    );
    return UploadReportResponse.fromJson(json);
  }

  // --- Carry Forward Bonus (SURPLUS PDF) ----------------------------------------------------
  // The target week is always part of the URL: nothing is attached to "the latest report".
  // There is no call that sends an amount; values only ever come from the PDF.

  /// POST /reports/{id}/carry-forward/preview — reads and validates the PDF, saves nothing.
  Future<CarryForwardPreview> previewCarryForward({
    required String reportId,
    required List<int> fileBytes,
    required String fileName,
    void Function(double progress)? onProgress,
  }) async {
    final json = await _client.uploadPdf(
      '/reports/$reportId/carry-forward/preview',
      fileBytes: fileBytes,
      fileName: fileName,
      onProgress: onProgress,
    );
    return CarryForwardPreview.fromJson(json);
  }

  /// POST /reports/{id}/carry-forward — confirms the import of the previewed PDF.
  Future<CarryForwardImportResult> importCarryForward({
    required String reportId,
    required List<int> fileBytes,
    required String fileName,
    required String expectedFileHash,
    required bool acknowledgeSkipped,
    bool replace = false,
    String? replaceReason,
    void Function(double progress)? onProgress,
  }) async {
    final json = await _client.uploadPdf(
      '/reports/$reportId/carry-forward',
      fileBytes: fileBytes,
      fileName: fileName,
      fields: {
        'expected_file_hash': expectedFileHash,
        'acknowledge_skipped': acknowledgeSkipped ? 'true' : 'false',
        if (replace) 'replace': 'true',
        if (replace && replaceReason != null) 'replace_reason': replaceReason,
      },
      onProgress: onProgress,
    );
    return CarryForwardImportResult.fromJson(json);
  }

  /// GET /reports/{id}/carry-forward — the active PDF of a week and its earlier versions.
  Future<CarryForwardReportStatus> getCarryForward(String reportId) async {
    final json = await _client.get('/reports/$reportId/carry-forward');
    return CarryForwardReportStatus.fromJson(json);
  }

  /// PATCH /api/v1/reports/{report_id}/rows/{bonus_result_id} — corrects a
  /// misread value. Only the keys present in [changes] are sent/changed.
  Future<BonusResult> correctRow(
    String reportId,
    String bonusResultId,
    Map<String, dynamic> changes,
  ) async {
    final json = await _client.patch('/reports/$reportId/rows/$bonusResultId', body: changes);
    return BonusResult.fromJson(json);
  }

  /// POST /api/v1/reports/{report_id}/validate
  Future<ValidationSummary> validateReport(String reportId) async {
    final json = await _client.post('/reports/$reportId/validate');
    return ValidationSummary.fromJson(json);
  }

  // --- customer reports ---------------------------------------------------------------------------
  String _customers(String reportId) => '/reports/$reportId/customer-reports';

  Future<CustomerList> getCustomerReports(String reportId) async =>
      CustomerList.fromJson(await _client.get(_customers(reportId)));

  Future<List<SendRecord>> getCustomerReportHistory(String reportId) async =>
      (await _client.getList('${_customers(reportId)}/history'))
          .map((e) => SendRecord.fromJson(e as Map<String, dynamic>))
          .toList();

  Future<CustomerReport> getCustomerReport(String reportId, String userId) async =>
      CustomerReport.fromJson(await _client.get('${_customers(reportId)}/$userId'));

  Future<CustomerReport> saveCustomerReport(String reportId, String userId,
          {required String title, required String message, required String note, required List<String> shownRows}) async =>
      CustomerReport.fromJson(await _client.put('${_customers(reportId)}/$userId',
          body: {'title': title, 'message': message, 'note': note, 'shown_rows': shownRows}));

  Future<void> resetCustomerReport(String reportId, String userId) =>
      _client.delete('${_customers(reportId)}/$userId');

  Future<List<int>> getCustomerReportPdf(String reportId, String userId) =>
      _client.getBytes('${_customers(reportId)}/$userId/pdf');

  Future<SendRecord> sendCustomerReport(String reportId, String userId,
          {required String channel, required String previewHash, bool resend = false, bool acknowledgeUnknown = false}) async =>
      SendRecord.fromJson(await _client.post('${_customers(reportId)}/$userId/send', body: {
        'channel': channel,
        'preview_hash': previewHash,
        'confirmed': true,
        'resend': resend,
        'acknowledge_unknown': acknowledgeUnknown,
      }));

  Future<SendRecord> recordCustomerReportOpened(String reportId, String userId, String previewHash) async =>
      SendRecord.fromJson(
          await _client.post('${_customers(reportId)}/$userId/opened', body: {'preview_hash': previewHash}));

  Future<BulkSummary> customerReportBulkSummary(String reportId, List<String> userIds, String channel) async =>
      BulkSummary.fromJson(await _client.post('${_customers(reportId)}/bulk-summary',
          body: {'user_ids': userIds, 'channel': channel}));

  Future<ReportBulkProgress> startCustomerReportBulk(
          String reportId, String channel, List<Recipient> recipients) async =>
      ReportBulkProgress.fromJson(await _client.post('${_customers(reportId)}/bulk', body: {
        'channel': channel,
        'confirmed': true,
        'items': [
          for (final r in recipients) {'user_id': r.userId, 'preview_hash': r.previewHash}
        ],
      }));

  Future<ReportBulkProgress> customerReportBulkProgress(String reportId, String batchId) async =>
      ReportBulkProgress.fromJson(await _client.get('${_customers(reportId)}/bulk/$batchId'));

  Future<SendRecord> sendReportPdfTest(String number) async => SendRecord.fromJson(await _client
      .post('/customer-reports/document-test', body: {'whatsapp_number': number, 'authorized': true}));

  Future<void> confirmReportPdfTest() => _client.post('/customer-reports/document-test/confirm');

}
