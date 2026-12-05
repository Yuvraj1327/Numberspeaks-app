/// GET /api/v1/reports/{report_id}/calculation-preview — what the admin must know before confirming
/// a calculation: how many players have no earlier report (and so need a Baseline / First-report
/// choice) and how many Admin rows are excluded.
class CalculationPreview {
  final String reportId;
  final int playerCount;
  final int adminExcludedCount;
  final int firstReportUserCount;
  final List<String> firstReportUsers;
  final bool needsFirstReportChoice;
  final String? previousReportLabel;

  /// Set when the report dated just before this one is not calculated: it must be calculated (or
  /// deleted) first, otherwise this week would be compared with an older report.
  final String? blockedByReportLabel;

  const CalculationPreview({
    required this.reportId,
    required this.playerCount,
    required this.adminExcludedCount,
    required this.firstReportUserCount,
    required this.firstReportUsers,
    required this.needsFirstReportChoice,
    this.previousReportLabel,
    this.blockedByReportLabel,
  });

  factory CalculationPreview.fromJson(Map<String, dynamic> json) => CalculationPreview(
        reportId: json['report_id'] as String? ?? '',
        playerCount: (json['player_count'] as num?)?.toInt() ?? 0,
        adminExcludedCount: (json['admin_excluded_count'] as num?)?.toInt() ?? 0,
        firstReportUserCount: (json['first_report_user_count'] as num?)?.toInt() ?? 0,
        firstReportUsers: [for (final n in (json['first_report_users'] as List<dynamic>? ?? [])) n.toString()],
        needsFirstReportChoice: json['needs_first_report_choice'] as bool? ?? false,
        previousReportLabel: json['previous_report_label'] as String?,
        blockedByReportLabel: json['blocked_by_report_label'] as String?,
      );
}

/// How users with no earlier report are treated (sent as `first_report_mode`).
enum FirstReportMode {
  /// Save cumulative totals, generate zero bonus.
  baseline('baseline'),

  /// Apply the existing 3% formula to the full first-report P/L.
  calculate('calculate');

  const FirstReportMode(this.wire);
  final String wire;
}
