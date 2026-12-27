import 'package:flutter/foundation.dart';

import '../models/customer_report.dart';
import '../models/date_correction.dart';
import '../models/rm_exemption.dart';
import '../models/bonus_calculation_summary.dart';
import '../models/bonus_result.dart';
import '../models/bonus_settings.dart';
import '../models/carry_forward.dart';
import '../models/calculation_preview.dart';
import '../models/referral_entry.dart';
import '../models/report_summary.dart';
import '../models/rm_surplus.dart';
import '../models/upload_report_response.dart';
import '../models/user_table.dart';
import '../models/user_profile.dart';
import '../models/validation_summary.dart';
import '../services/bonus_api_service.dart';
import '../services/referrals_api_service.dart';
import '../services/reports_api_service.dart';
import '../services/settings_api_service.dart';
import '../services/users_api_service.dart';
import '../services/whatsapp_api_service.dart';

/// Single point of access for everything report / bonus / user / referral /
/// settings / WhatsApp related. Screens depend on this, never on the API
/// services directly.
///
/// Nothing is cached or stored on the device: every list comes from the
/// backend (which keeps it in Supabase, scoped to the logged-in admin), so
/// it is identical after a refresh, a logout/login, or on another device.
class ReportRepository extends ChangeNotifier {
  ReportRepository({
    required ReportsApiService reportsApi,
    required BonusApiService bonusApi,
    required ReferralsApiService referralsApi,
    required UsersApiService usersApi,
    required SettingsApiService settingsApi,
    required WhatsAppApiService whatsappApi,
  })  : _reportsApi = reportsApi,
        _bonusApi = bonusApi,
        _referralsApi = referralsApi,
        _usersApi = usersApi,
        _settingsApi = settingsApi,
        _whatsappApi = whatsappApi;

  final ReportsApiService _reportsApi;
  final BonusApiService _bonusApi;
  final ReferralsApiService _referralsApi;
  final UsersApiService _usersApi;
  final SettingsApiService _settingsApi;
  final WhatsAppApiService _whatsappApi;

  int _revision = 0;
  int _structureRevision = 0;

  /// Bumps on every change made through this repository. Tabs compare it to
  /// the value they last loaded with, to know when to reload.
  int get revision => _revision;

  /// Bumps only when report data / calculations / referrals / rates change
  /// (not for a saved WhatsApp number or a WhatsApp send status, which
  /// the screens already apply locally).
  int get structureRevision => _structureRevision;

  void _changed({bool structural = true}) {
    _revision++;
    if (structural) _structureRevision++;
    notifyListeners();
  }

  // --- Reports ----------------------------------------------------------

  Future<List<ReportSummary>> listReports({bool includeArchived = false}) =>
      _reportsApi.listReports(includeArchived: includeArchived);

  Future<ReportSummary> getReport(String reportId) => _reportsApi.getReport(reportId);

  /// Deletes a report on the backend (ownership is enforced there). Throws an
  /// [ApiException] if it could not be deleted — callers must then keep it.
  Future<void> deleteReport(String reportId) async {
    await _reportsApi.deleteReport(reportId);
    _changed();
  }

  /// Hides a report from the list (reason required). The report keeps feeding every calculation.
  Future<ReportSummary> archiveReport(String reportId, {required String reason}) async {
    final summary = await _reportsApi.archiveReport(reportId, reason: reason);
    _changed();
    return summary;
  }

  Future<ReportSummary> unarchiveReport(String reportId) async {
    final summary = await _reportsApi.unarchiveReport(reportId);
    _changed();
    return summary;
  }

  Future<UserTableData> getUserTable(String reportId) => _reportsApi.getUserTable(reportId);

  /// Saves a tick / untick of the User Table's checkbox for ONE report. Not a calculation input, so it does
  /// not notify listeners (nothing else on screen depends on it).
  Future<List<String>> setUserTableSelection(String reportId, List<String> userIds, {required bool selected}) =>
      _reportsApi.setUserTableSelection(reportId, userIds, selected: selected);

  Future<void> clearUserTableSelection(String reportId) => _reportsApi.clearUserTableSelection(reportId);

  // --- RM Report: master SURPLUS, Default Bonus, Transferable Bonus PDF -----------------------------
  // All of it is separate from the bonus figures, so none of it bumps the structural revision (no other
  // tab has anything to reload because of it).

  Future<MasterStatus> getMasterStatus() => _reportsApi.getMasterStatus();

  Future<MasterPreview> previewMaster({
    required List<int> fileBytes,
    required String fileName,
    void Function(double progress)? onProgress,
  }) =>
      _reportsApi.previewMaster(fileBytes: fileBytes, fileName: fileName, onProgress: onProgress);

  Future<MasterImportInfo> importMaster({
    required List<int> fileBytes,
    required String fileName,
    required String expectedFileHash,
    required bool acknowledgeSkipped,
    String? startsOn,
    void Function(double progress)? onProgress,
  }) async {
    final info = await _reportsApi.importMaster(
      fileBytes: fileBytes,
      fileName: fileName,
      expectedFileHash: expectedFileHash,
      acknowledgeSkipped: acknowledgeSkipped,
      startsOn: startsOn,
      onProgress: onProgress,
    );
    _changed(structural: false);
    return info;
  }

  Future<void> setMasterEntry(String userId, double amount, {required String reason}) async {
    await _reportsApi.setMasterEntry(userId, amount, reason: reason);
    _changed(structural: false);
  }

  Future<String?> getApprovalRule() => _reportsApi.getApprovalRule();

  Future<List<ApprovalWeekPreview>> previewApprovalRule(String startsOn) => _reportsApi.previewApprovalRule(startsOn);

  Future<String?> setApprovalRule(String? startsOn) async {
    final saved = await _reportsApi.setApprovalRule(startsOn);
    _changed(structural: false);
    return saved;
  }

  Future<List<Exemption>> getExemptions() => _reportsApi.getExemptions();

  Future<List<ExemptionEvent>> getExemptionHistory() => _reportsApi.getExemptionHistory();

  Future<void> addExemption(String username, ExemptionType type, {String? reason}) async {
    await _reportsApi.addExemption(username, type, reason: reason);
    _changed(structural: false);
  }

  Future<void> changeExemption(String userId, ExemptionType type, {String? reason}) async {
    await _reportsApi.changeExemption(userId, type, reason: reason);
    _changed(structural: false);
  }

  Future<void> removeExemption(String userId, {String? reason}) async {
    await _reportsApi.removeExemption(userId, reason: reason);
    _changed(structural: false);
  }

  Future<double> getGlobalDefaultBonus() => _reportsApi.getGlobalDefaultBonus();

  /// Existing weeks keep their values, so nothing already loaded becomes stale.
  Future<double> setGlobalDefaultBonus(double value, {String? reason}) async {
    final saved = await _reportsApi.setGlobalDefaultBonus(value, reason: reason);
    _changed(structural: false);
    return saved;
  }

  Future<LedgerRow> setDefaultBonus(String reportId, String userId, double value, {String? reason}) async {
    final row = await _reportsApi.setDefaultBonus(reportId, userId, value, reason: reason);
    _changed(structural: false);
    return row;
  }

  Future<TransferablePreview> getTransferablePreview(String reportId) => _reportsApi.getTransferablePreview(reportId);

  Future<TransferablePdf> generateTransferablePdf(String reportId) => _reportsApi.generateTransferablePdf(reportId);

  /// Changes a report's week dates (ISO yyyy-MM-dd). Throws an [ApiException] carrying the backend's
  /// plain-language reason when the change is refused; nothing is changed in that case.
  Future<ReportSummary> updateReportPeriod(String reportId, {required String periodStart, required String periodEnd}) async {
    final updated = await _reportsApi.updatePeriod(reportId, periodStart: periodStart, periodEnd: periodEnd);
    _changed();
    return updated;
  }

  /// Old vs new figures for a date change (writes nothing).
  Future<CorrectionPreview> previewReportPeriod(String reportId,
          {required String periodStart, required String periodEnd, String? firstReportMode}) =>
      _reportsApi.previewPeriod(reportId, periodStart: periodStart, periodEnd: periodEnd, firstReportMode: firstReportMode);

  /// Saves reviewed dates and recalculates every affected week. Results and reports change, so listeners are told.
  Future<CorrectionResult> applyReportPeriod(String reportId,
      {required String periodStart,
      required String periodEnd,
      required bool confirm,
      String? token,
      String? firstReportMode}) async {
    try {
      return await _reportsApi.applyPeriod(reportId,
          periodStart: periodStart, periodEnd: periodEnd, confirm: confirm, token: token, firstReportMode: firstReportMode);
    } finally {
      _changed(); // even a stopped recalculation changed the dates / reopened weeks
    }
  }

  Future<UploadReportResponse> uploadReport({
    required List<int> fileBytes,
    required String fileName,
    String? periodStart,
    String? periodEnd,
    bool replace = false,
    void Function(double progress)? onProgress,
  }) async {
    final response = await _reportsApi.uploadReport(
      fileBytes: fileBytes,
      fileName: fileName,
      periodStart: periodStart,
      periodEnd: periodEnd,
      replace: replace,
      onProgress: onProgress,
    );
    _changed();
    return response;
  }

  // --- Carry Forward Bonus (SURPLUS PDF): imported reference data -----------------------------

  Future<CarryForwardPreview> previewCarryForward({
    required String reportId,
    required List<int> fileBytes,
    required String fileName,
    void Function(double progress)? onProgress,
  }) =>
      _reportsApi.previewCarryForward(
          reportId: reportId, fileBytes: fileBytes, fileName: fileName, onProgress: onProgress);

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
    final result = await _reportsApi.importCarryForward(
      reportId: reportId,
      fileBytes: fileBytes,
      fileName: fileName,
      expectedFileHash: expectedFileHash,
      acknowledgeSkipped: acknowledgeSkipped,
      replace: replace,
      replaceReason: replaceReason,
      onProgress: onProgress,
    );
    // Display data only: lists reload, but nothing about the calculation is touched.
    _changed();
    return result;
  }

  Future<CarryForwardReportStatus> getCarryForward(String reportId) => _reportsApi.getCarryForward(reportId);

  /// Extracted rows (before calculation) or calculated results (after) —
  /// the same endpoint serves both.
  Future<List<BonusResult>> getResults(String reportId) async {
    final results = await _bonusApi.getResults(reportId);
    results.sort((a, b) => a.userName.toLowerCase().compareTo(b.userName.toLowerCase()));
    return results;
  }

  Future<BonusResult> getUserResult(String reportId, String userId) =>
      _bonusApi.getUserResult(reportId, userId);

  /// Saves the coins the admin actually transferred (and/or a manual Previous LR Bonus)
  /// for one client in one week. These never change the calculation; screens apply the
  /// returned ledger row locally.
  Future<LrLedgerEntry> updateLrLedger(
    String reportId,
    String userId,
    Map<String, dynamic> changes,
  ) async {
    final entry = await _bonusApi.updateLrLedger(reportId, userId, changes);
    _changed(structural: false);
    return entry;
  }

  /// Saves admin corrections to one extracted row. Only the keys in
  /// [changes] are sent.
  Future<BonusResult> correctRow(
    String reportId,
    String bonusResultId,
    Map<String, dynamic> changes,
  ) async {
    final row = await _reportsApi.correctRow(reportId, bonusResultId, changes);
    _changed();
    return row;
  }

  Future<ValidationSummary> validateReport(String reportId) async {
    final summary = await _reportsApi.validateReport(reportId);
    _changed();
    return summary;
  }

  Future<BonusCalculationSummary> calculateBonus(String reportId, {FirstReportMode? firstReportMode}) async {
    final summary = await _bonusApi.calculateBonus(reportId, firstReportMode: firstReportMode);
    _changed();
    return summary;
  }

  Future<CalculationPreview> getCalculationPreview(String reportId) => _bonusApi.getCalculationPreview(reportId);

  // --- Referrals --------------------------------------------------------

  Future<List<ReferralEntry>> listReferrals(String reportId) => _referralsApi.list(reportId);

  Future<ReferralEntry> addReferral(
    String reportId, {
    required String referrerUserId,
    required String referredUserId,
    double? rate,
  }) async {
    final entry = await _referralsApi.add(
      reportId,
      referrerUserId: referrerUserId,
      referredUserId: referredUserId,
      rate: rate,
    );
    _changed();
    return entry;
  }

  /// Assigns the referred user to the referrer from this report's week onward (a standing referral).
  Future<void> addReferralLink(
    String reportId, {
    required String referrerUserId,
    required String referredUserId,
    double? rate,
  }) async {
    await _referralsApi.createLink(
      referrerUserId: referrerUserId,
      referredUserId: referredUserId,
      rate: rate,
      fromReportId: reportId,
    );
    _changed();
  }

  Future<void> removeReferral(String reportId, String entryId) async {
    await _referralsApi.remove(reportId, entryId);
    _changed();
  }

  // --- Referral ledger & referrers -----------------------------------------

  Future<List<ReferralEntry>> ledger() => _referralsApi.ledger();

  Future<ReferralEntry> addLedgerEntry({
    required String reportId,
    required String referrerUserId,
    required String referredUserId,
    double? rate,
    double? amount,
    String? note,
  }) async {
    final entry = await _referralsApi.addToLedger(
      reportId: reportId,
      referrerUserId: referrerUserId,
      referredUserId: referredUserId,
      rate: rate,
      amount: amount,
      note: note,
    );
    _changed();
    return entry;
  }

  Future<ReferralEntry> updateLedgerEntry(String entryId, Map<String, dynamic> changes) async {
    final entry = await _referralsApi.updateLedgerEntry(entryId, changes);
    _changed();
    return entry;
  }

  Future<void> deleteLedgerEntry(String entryId) async {
    await _referralsApi.deleteLedgerEntry(entryId);
    _changed();
  }

  Future<List<Referrer>> referrers() => _referralsApi.referrers();

  Future<Referrer> addReferrer(Map<String, dynamic> body) async {
    final r = await _referralsApi.addReferrer(body);
    _changed(structural: false);
    return r;
  }

  Future<Referrer> updateReferrer(String id, Map<String, dynamic> changes) async {
    final r = await _referralsApi.updateReferrer(id, changes);
    _changed(structural: false);
    return r;
  }

  Future<void> deleteReferrer(String id) async {
    await _referralsApi.deleteReferrer(id);
    _changed(structural: false);
  }

  // --- Export / backup ---------------------------------------------------------

  /// The raw bytes of a CSV export or the JSON backup.
  Future<List<int>> download(String path) => _referralsApi.download(path);

  Future<Map<String, dynamic>> restoreBackup(Map<String, dynamic> backup) async {
    final result = await _referralsApi.restore(backup);
    _changed();
    return result;
  }

  // --- Users ------------------------------------------------------------

  Future<List<UserProfile>> listUsers({String? query}) => _usersApi.list(query: query);

  Future<UserProfile> getUser(String userId) => _usersApi.get(userId);

  Future<UserHistory> getUserHistory(String userId) => _usersApi.history(userId);

  /// The user's week-by-week bonus ledger (one row per week, newest first).
  Future<UserWeeks> getUserWeeks(String userId) => _usersApi.weeks(userId);

  /// Edits a user's name and/or level (only the keys given).
  Future<UserProfile> updateUser(String userId, Map<String, dynamic> changes) async {
    final user = await _usersApi.update(userId, changes);
    _changed();
    return user;
  }

  /// Saves the WhatsApp number permanently (an empty string clears it).
  /// Throws an [ApiException] if it is not a valid number or could not be
  /// saved — callers must not show it as saved in that case.
  Future<UserProfile> saveWhatsAppNumber(String userId, String number) async {
    final user = await _usersApi.saveWhatsAppNumber(userId, number);
    _changed(structural: false);
    return user;
  }

  // --- Settings ---------------------------------------------------------

  Future<BonusSettings> getSettings() => _settingsApi.get();

  Future<BonusSettings> saveSettings({
    required double personalRate,
    required double referralRate,
    String? whatsappTemplate,
  }) async {
    final settings = await _settingsApi.save(
      personalRate: personalRate,
      referralRate: referralRate,
      whatsappTemplate: whatsappTemplate,
    );
    _changed();
    return settings;
  }

  // --- WhatsApp ---------------------------------------------------------

  /// Sends the reviewed message through the backend (No1API). The backend
  /// refuses a second send while one is in flight or already sent.
  Future<WhatsAppSendResult> sendWhatsApp({
    required String reportId,
    required String bonusResultId,
    required String message,
    bool acknowledgeUnknown = false,
  }) async {
    final result = await _whatsappApi.send(
      reportId: reportId,
      bonusResultId: bonusResultId,
      message: message,
      acknowledgeUnknown: acknowledgeUnknown,
    );
    _changed(structural: false);
    return result;
  }

  /// Starts a confirmed bulk send (the backend processes it in the background).
  Future<BulkProgress> startWhatsAppBulk({
    required String reportId,
    required List<({String bonusResultId, String message})> items,
  }) async {
    final p = await _whatsappApi.startBulk(reportId: reportId, items: items);
    _changed(structural: false);
    return p;
  }

  Future<BulkProgress> whatsAppBulkProgress(String reportId, String batchId) =>
      _whatsappApi.bulkProgress(reportId, batchId);

  Future<bool> whatsAppTestPassed() => _whatsappApi.testPassed();

  Future<(String, String?)> sendWhatsAppTest({required String number, required String message}) =>
      _whatsappApi.sendTest(number: number, message: message);

  // --- customer reports (they read figures; nothing here changes one) ------------------------------
  Future<CustomerList> getCustomerReports(String reportId) => _reportsApi.getCustomerReports(reportId);
  Future<List<SendRecord>> getCustomerReportHistory(String reportId) => _reportsApi.getCustomerReportHistory(reportId);
  Future<CustomerReport> getCustomerReport(String reportId, String userId) =>
      _reportsApi.getCustomerReport(reportId, userId);
  Future<CustomerReport> saveCustomerReport(String reportId, String userId,
          {required String title, required String message, required String note, required List<String> shownRows}) =>
      _reportsApi.saveCustomerReport(reportId, userId,
          title: title, message: message, note: note, shownRows: shownRows);
  Future<void> resetCustomerReport(String reportId, String userId) => _reportsApi.resetCustomerReport(reportId, userId);
  Future<List<int>> getCustomerReportPdf(String reportId, String userId) =>
      _reportsApi.getCustomerReportPdf(reportId, userId);
  Future<SendRecord> sendCustomerReport(String reportId, String userId,
          {required String channel, required String previewHash, bool resend = false, bool acknowledgeUnknown = false}) =>
      _reportsApi.sendCustomerReport(reportId, userId,
          channel: channel, previewHash: previewHash, resend: resend, acknowledgeUnknown: acknowledgeUnknown);
  Future<SendRecord> recordCustomerReportOpened(String reportId, String userId, String previewHash) =>
      _reportsApi.recordCustomerReportOpened(reportId, userId, previewHash);
  Future<BulkSummary> customerReportBulkSummary(String reportId, List<String> userIds, String channel) =>
      _reportsApi.customerReportBulkSummary(reportId, userIds, channel);
  Future<ReportBulkProgress> startCustomerReportBulk(String reportId, String channel, List<Recipient> recipients) =>
      _reportsApi.startCustomerReportBulk(reportId, channel, recipients);
  Future<ReportBulkProgress> customerReportBulkProgress(String reportId, String batchId) =>
      _reportsApi.customerReportBulkProgress(reportId, batchId);
  Future<SendRecord> sendReportPdfTest(String number) => _reportsApi.sendReportPdfTest(number);
  Future<void> confirmReportPdfTest() => _reportsApi.confirmReportPdfTest();

}
