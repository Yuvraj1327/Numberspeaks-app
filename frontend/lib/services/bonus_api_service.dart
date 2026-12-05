import '../core/api_client.dart';
import '../core/app_config.dart';
import '../models/bonus_calculation_summary.dart';
import '../models/bonus_result.dart';
import '../models/calculation_preview.dart';

/// Talks to the /reports/{id}/calculate-bonus and /results endpoints. The
/// bonus rules never run here — this only calls the backend and parses what
/// it returns.
class BonusApiService {
  BonusApiService(this._client);

  final ApiClient _client;

  /// POST /api/v1/reports/{report_id}/calculate-bonus
  ///
  /// [firstReportMode] is how users with no earlier report are treated; the backend requires it
  /// whenever such users exist (409 `first_report_choice_required` otherwise).
  Future<BonusCalculationSummary> calculateBonus(String reportId, {FirstReportMode? firstReportMode}) async {
    final json = await _client.post(
      '/reports/$reportId/calculate-bonus',
      body: firstReportMode == null ? null : {'first_report_mode': firstReportMode.wire},
      receiveTimeout: AppConfig.apiCalculateTimeout,
    );
    return BonusCalculationSummary.fromJson(json);
  }

  /// GET /api/v1/reports/{report_id}/calculation-preview
  Future<CalculationPreview> getCalculationPreview(String reportId) async {
    final json = await _client.get('/reports/$reportId/calculation-preview');
    return CalculationPreview.fromJson(json);
  }

  /// GET /api/v1/reports/{report_id}/results
  Future<List<BonusResult>> getResults(String reportId) async {
    final list = await _client.getList('/reports/$reportId/results');
    return list.map((e) => BonusResult.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// GET /api/v1/reports/{report_id}/results/{user_id}
  Future<BonusResult> getUserResult(String reportId, String userId) async {
    final json = await _client.get('/reports/$reportId/results/$userId');
    return BonusResult.fromJson(json);
  }

  /// PATCH /api/v1/reports/{report_id}/lr-ledger/{user_id} — records the coins actually
  /// transferred and/or a manual Previous LR Bonus. Only the keys in [changes] are sent;
  /// a null value clears that field.
  Future<LrLedgerEntry> updateLrLedger(
    String reportId,
    String userId,
    Map<String, dynamic> changes,
  ) async {
    final json = await _client.patch('/reports/$reportId/lr-ledger/$userId', body: changes);
    return LrLedgerEntry.fromJson(json);
  }
}
