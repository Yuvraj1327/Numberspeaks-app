import '../core/api_client.dart';
import '../models/date_correction.dart';
import '../models/bonus_result.dart';
import '../models/carry_forward.dart';
import '../models/report_summary.dart';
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
  Future<List<ReportSummary>> listReports() async {
    final list = await _client.getList('/reports');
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
}
