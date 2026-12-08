import '../core/formatters.dart';
import 'bonus_result.dart' show toDouble, toDoubleOrNull, toInt;

/// Mirrors `UserProfile` (app/schemas/users.py): a casino user (a bonus
/// recipient — they never log in), with the WhatsApp number the admin saved
/// and the balance currently carried forward for them.
class UserProfile {
  final String userId;
  final String name;

  /// The Client ID from the bonus-sheet format (null for classic-format users).
  final String? clientId;
  final String? level;
  final String? whatsappNumber;

  /// Latest carried-forward balance (negative = owed against future
  /// bonuses), or null if no bonus has ever been calculated for them.
  final double? carryForwardBalance;
  final String? createdAt;

  const UserProfile({
    required this.userId,
    required this.name,
    required this.level,
    required this.whatsappNumber,
    required this.carryForwardBalance,
    required this.createdAt,
    this.clientId,
  });

  bool get hasWhatsAppNumber => whatsappNumber != null && whatsappNumber!.trim().isNotEmpty;

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      userId: json['user_id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      clientId: json['client_id'] as String?,
      level: json['level'] as String?,
      whatsappNumber: json['whatsapp_number'] as String?,
      carryForwardBalance: toDoubleOrNull(json['carry_forward_balance']),
      createdAt: json['created_at'] as String?,
    );
  }
}

/// Mirrors `HistoryEntry` (app/schemas/users.py): one saved calculation of
/// one user in one report, with its full breakdown.
class HistoryEntry {
  final String historyId;
  final String runId;
  final String reportId;
  final String? reportFileName;
  final String? periodStart;
  final String? periodEnd;
  final DateTime? calculatedAt;
  final double profitLoss;
  final double? previousReportTotal;
  final double? weeklyChange;
  final double personalRate;
  final double personalAdjustment;
  final double referralAdjustment;
  final double previousBalance;
  final double finalBalance;
  final double payableBonus;
  final double carryForwardBalance;

  const HistoryEntry({
    required this.historyId,
    required this.runId,
    required this.reportId,
    required this.reportFileName,
    this.periodStart,
    this.periodEnd,
    required this.calculatedAt,
    required this.profitLoss,
    this.previousReportTotal,
    this.weeklyChange,
    required this.personalRate,
    required this.personalAdjustment,
    required this.referralAdjustment,
    required this.previousBalance,
    required this.finalBalance,
    required this.payableBonus,
    required this.carryForwardBalance,
  });

  factory HistoryEntry.fromJson(Map<String, dynamic> json) {
    return HistoryEntry(
      historyId: json['history_id'] as String? ?? '',
      runId: json['run_id'] as String? ?? '',
      reportId: json['report_id'] as String? ?? '',
      reportFileName: json['report_file_name'] as String?,
      periodStart: json['period_start'] as String?,
      periodEnd: json['period_end'] as String?,
      calculatedAt: DateTime.tryParse(json['calculated_at'] as String? ?? '')?.toLocal(),
      profitLoss: toDouble(json['profit_loss']),
      previousReportTotal: toDoubleOrNull(json['previous_report_total']),
      weeklyChange: toDoubleOrNull(json['weekly_change']),
      personalRate: toDouble(json['personal_rate']),
      personalAdjustment: toDouble(json['personal_adjustment']),
      referralAdjustment: toDouble(json['referral_adjustment']),
      previousBalance: toDouble(json['previous_balance']),
      finalBalance: toDouble(json['final_balance']),
      payableBonus: toDouble(json['payable_bonus']),
      carryForwardBalance: toDouble(json['carry_forward_balance']),
    );
  }
}

/// Mirrors `UserHistory` (app/schemas/users.py).
class UserHistory {
  final UserProfile user;
  final List<HistoryEntry> history;

  const UserHistory({required this.user, required this.history});

  factory UserHistory.fromJson(Map<String, dynamic> json) {
    return UserHistory(
      user: UserProfile.fromJson(json['user'] as Map<String, dynamic>? ?? const {}),
      history: (json['history'] as List<dynamic>? ?? [])
          .map((e) => HistoryEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

/// Mirrors `WeekEntry` (app/schemas/users.py): one user's settled result for
/// one weekly report. One row per week; the newest is the current week.
class WeekEntry {
  final String reportId;
  final String bonusResultId;
  final String? periodStart;
  final String? periodEnd;
  final bool isCurrent;
  final double profitLoss;
  final double? previousReportTotal;
  final double? weeklyChange;

  /// 'weekly_difference' | 'baseline' | 'first_report' | null (older weeks).
  final String? calcBasis;

  /// The week the previous total was taken from.
  final String? previousReportLabel;
  final double personalAdjustment;
  final double referralAdjustment;
  final double previousBalance;
  final double finalBalance;
  final double payableBonus;
  final double carryForwardBalance;
  final String sendStatus;

  // Bonus sheet + LR ledger (null for weeks calculated before this existed)
  final double? ownLb;
  final double? totalRb;
  final double? totalBonus;
  final double? previousLrBonus;
  final String? previousLrSource;
  final double? lrSurplus;
  final double? actualTransferred;

  // Carry Forward Bonus (SURPLUS PDF): imported history, never part of the figures above.
  final double? carryForwardBonusAmount;

  /// 'imported' | 'not_in_pdf' | 'not_uploaded'
  final String carryForwardBonusStatus;
  final int? carryForwardBonusVersion;
  final String? carryForwardBonusSourceFile;
  final String? carryForwardBonusSubmittedAt;
  final List<String> flags;

  const WeekEntry({
    required this.reportId,
    required this.bonusResultId,
    required this.periodStart,
    required this.periodEnd,
    required this.isCurrent,
    required this.profitLoss,
    this.previousReportTotal,
    this.weeklyChange,
    this.calcBasis,
    this.previousReportLabel,
    required this.personalAdjustment,
    required this.referralAdjustment,
    required this.previousBalance,
    required this.finalBalance,
    required this.payableBonus,
    required this.carryForwardBalance,
    required this.sendStatus,
    this.ownLb,
    this.totalRb,
    this.totalBonus,
    this.previousLrBonus,
    this.previousLrSource,
    this.lrSurplus,
    this.actualTransferred,
    this.carryForwardBonusAmount,
    this.carryForwardBonusStatus = 'not_uploaded',
    this.carryForwardBonusVersion,
    this.carryForwardBonusSourceFile,
    this.carryForwardBonusSubmittedAt,
    this.flags = const [],
  });

  bool get hasLr => previousLrBonus != null;

  /// e.g. `5–11 Oct 2026`, or `—` for a legacy report with no dates.
  String get weekLabel => Formatters.periodLabel(periodStart, periodEnd);

  factory WeekEntry.fromJson(Map<String, dynamic> json) {
    return WeekEntry(
      reportId: json['report_id'] as String? ?? '',
      bonusResultId: json['bonus_result_id'] as String? ?? '',
      periodStart: json['period_start'] as String?,
      periodEnd: json['period_end'] as String?,
      isCurrent: json['is_current'] as bool? ?? false,
      profitLoss: toDouble(json['profit_loss']),
      previousReportTotal: toDoubleOrNull(json['previous_report_total']),
      weeklyChange: toDoubleOrNull(json['weekly_change']),
      calcBasis: json['calc_basis'] as String?,
      previousReportLabel: json['previous_report_label'] as String?,
      personalAdjustment: toDouble(json['personal_adjustment']),
      referralAdjustment: toDouble(json['referral_adjustment']),
      previousBalance: toDouble(json['previous_balance']),
      finalBalance: toDouble(json['final_balance']),
      payableBonus: toDouble(json['payable_bonus']),
      carryForwardBalance: toDouble(json['carry_forward_balance']),
      sendStatus: json['send_status'] as String? ?? 'pending',
      ownLb: toDoubleOrNull(json['own_lb']),
      totalRb: toDoubleOrNull(json['total_rb']),
      totalBonus: toDoubleOrNull(json['total_bonus']),
      previousLrBonus: toDoubleOrNull(json['previous_lr_bonus']),
      previousLrSource: json['previous_lr_source'] as String?,
      lrSurplus: toDoubleOrNull(json['lr_surplus']),
      actualTransferred: toDoubleOrNull(json['actual_transferred']),
      carryForwardBonusAmount: toDoubleOrNull(json['carry_forward_bonus_amount']),
      carryForwardBonusStatus: json['carry_forward_bonus_status'] as String? ?? 'not_uploaded',
      carryForwardBonusVersion:
          json['carry_forward_bonus_version'] == null ? null : toInt(json['carry_forward_bonus_version']),
      carryForwardBonusSourceFile: json['carry_forward_bonus_source_file'] as String?,
      carryForwardBonusSubmittedAt: json['carry_forward_bonus_submitted_at'] as String?,
      flags: (json['flags'] as List<dynamic>? ?? []).map((e) => e.toString()).toList(),
    );
  }
}

/// Mirrors `UserWeeks` (app/schemas/users.py).
class UserWeeks {
  final UserProfile user;
  final List<WeekEntry> weeks;

  const UserWeeks({required this.user, required this.weeks});

  /// The latest calculated week, or null if none yet.
  WeekEntry? get current => weeks.isEmpty ? null : weeks.first;

  factory UserWeeks.fromJson(Map<String, dynamic> json) {
    return UserWeeks(
      user: UserProfile.fromJson(json['user'] as Map<String, dynamic>? ?? const {}),
      weeks: (json['weeks'] as List<dynamic>? ?? [])
          .map((e) => WeekEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}
