import 'bonus_result.dart' show toDoubleOrNull;

/// Smart Date Correction (mirrors app/schemas/date_correction.py): what changing a week's dates would do,
/// shown BEFORE anything is saved, and what a confirmed correction did.

class CorrectionBlocker {
  final String code;
  final String message;
  const CorrectionBlocker({required this.code, required this.message});

  factory CorrectionBlocker.fromJson(Map<String, dynamic> j) =>
      CorrectionBlocker(code: j['code'] as String? ?? '', message: j['message'] as String? ?? '');
}

class ReferralChange {
  final String? referrerName;
  final String? referredName;

  /// 'removed' = the referral stops counting for this week; 'added' = it starts to.
  final String effect;
  const ReferralChange({this.referrerName, this.referredName, required this.effect});

  bool get removed => effect == 'removed';

  factory ReferralChange.fromJson(Map<String, dynamic> j) => ReferralChange(
        referrerName: j['referrer_name'] as String?,
        referredName: j['referred_name'] as String?,
        effect: j['effect'] as String? ?? '',
      );
}

class FirstReportChoice {
  final bool required;
  final String? reportLabel;
  final int userCount;
  final List<String> names;
  const FirstReportChoice({required this.required, this.reportLabel, this.userCount = 0, this.names = const []});

  factory FirstReportChoice.fromJson(Map<String, dynamic> j) => FirstReportChoice(
        required: j['required'] as bool? ?? false,
        reportLabel: j['report_label'] as String?,
        userCount: (j['user_count'] as num?)?.toInt() ?? 0,
        names: (j['names'] as List<dynamic>? ?? []).cast<String>(),
      );
}

class AffectedReport {
  final String reportId;
  final String label;
  final bool isMoved;
  final double oldTotalPayable;
  final double? newTotalPayable;
  final int usersChanged;
  final int transferredUsersAffected;

  const AffectedReport({
    required this.reportId,
    required this.label,
    required this.isMoved,
    required this.oldTotalPayable,
    this.newTotalPayable,
    this.usersChanged = 0,
    this.transferredUsersAffected = 0,
  });

  factory AffectedReport.fromJson(Map<String, dynamic> j) => AffectedReport(
        reportId: j['report_id'] as String? ?? '',
        label: j['label'] as String? ?? '',
        isMoved: j['is_moved'] as bool? ?? false,
        oldTotalPayable: toDoubleOrNull(j['old_total_payable']) ?? 0,
        newTotalPayable: toDoubleOrNull(j['new_total_payable']),
        usersChanged: (j['users_changed'] as num?)?.toInt() ?? 0,
        transferredUsersAffected: (j['transferred_users_affected'] as num?)?.toInt() ?? 0,
      );
}

class UserChange {
  final String reportId;
  final String weekLabel;
  final String userName;
  final double? oldWeekly, newWeekly, oldPrevious, newPrevious, oldReferral, newReferral;
  final double? oldPayable, newPayable, oldTotal, newTotal;
  final double? actualTransferred;
  final double? adjustmentRequired;

  const UserChange({
    required this.reportId,
    required this.weekLabel,
    required this.userName,
    this.oldWeekly,
    this.newWeekly,
    this.oldPrevious,
    this.newPrevious,
    this.oldReferral,
    this.newReferral,
    this.oldPayable,
    this.newPayable,
    this.oldTotal,
    this.newTotal,
    this.actualTransferred,
    this.adjustmentRequired,
  });

  bool get hasTransfer => adjustmentRequired != null;

  factory UserChange.fromJson(Map<String, dynamic> j) => UserChange(
        reportId: j['report_id'] as String? ?? '',
        weekLabel: j['week_label'] as String? ?? '',
        userName: j['user_name'] as String? ?? '',
        oldWeekly: toDoubleOrNull(j['old_weekly_change']),
        newWeekly: toDoubleOrNull(j['new_weekly_change']),
        oldPrevious: toDoubleOrNull(j['old_previous_balance']),
        newPrevious: toDoubleOrNull(j['new_previous_balance']),
        oldReferral: toDoubleOrNull(j['old_referral_adjustment']),
        newReferral: toDoubleOrNull(j['new_referral_adjustment']),
        oldPayable: toDoubleOrNull(j['old_payable_bonus']),
        newPayable: toDoubleOrNull(j['new_payable_bonus']),
        oldTotal: toDoubleOrNull(j['old_total_bonus']),
        newTotal: toDoubleOrNull(j['new_total_bonus']),
        actualTransferred: toDoubleOrNull(j['actual_transferred']),
        adjustmentRequired: toDoubleOrNull(j['adjustment_required']),
      );
}

class CorrectionPreview {
  final bool blocked;
  final List<CorrectionBlocker> blockers;
  final bool needsConfirmation;
  final bool orderChanged;
  final List<String> movedPast;
  final List<ReferralChange> referralChanges;
  final FirstReportChoice? firstReportChoice;
  final List<AffectedReport> affectedReports;
  final List<UserChange> userChanges;
  final int userChangesTotal;
  final bool truncated;
  final int transferredUsersAffected;
  final String? token;

  const CorrectionPreview({
    this.blocked = false,
    this.blockers = const [],
    this.needsConfirmation = false,
    this.orderChanged = false,
    this.movedPast = const [],
    this.referralChanges = const [],
    this.firstReportChoice,
    this.affectedReports = const [],
    this.userChanges = const [],
    this.userChangesTotal = 0,
    this.truncated = false,
    this.transferredUsersAffected = 0,
    this.token,
  });

  bool get needsFirstReportChoice => firstReportChoice?.required ?? false;

  factory CorrectionPreview.fromJson(Map<String, dynamic> j) => CorrectionPreview(
        blocked: j['blocked'] as bool? ?? false,
        blockers: (j['blockers'] as List<dynamic>? ?? [])
            .map((e) => CorrectionBlocker.fromJson(e as Map<String, dynamic>))
            .toList(),
        needsConfirmation: j['needs_confirmation'] as bool? ?? false,
        orderChanged: j['order_changed'] as bool? ?? false,
        movedPast: (j['moved_past'] as List<dynamic>? ?? []).cast<String>(),
        referralChanges: (j['referral_changes'] as List<dynamic>? ?? [])
            .map((e) => ReferralChange.fromJson(e as Map<String, dynamic>))
            .toList(),
        firstReportChoice: j['first_report_choice'] == null
            ? null
            : FirstReportChoice.fromJson(j['first_report_choice'] as Map<String, dynamic>),
        affectedReports: (j['affected_reports'] as List<dynamic>? ?? [])
            .map((e) => AffectedReport.fromJson(e as Map<String, dynamic>))
            .toList(),
        userChanges: (j['user_changes'] as List<dynamic>? ?? [])
            .map((e) => UserChange.fromJson(e as Map<String, dynamic>))
            .toList(),
        userChangesTotal: (j['user_changes_total'] as num?)?.toInt() ?? 0,
        truncated: j['user_changes_truncated'] as bool? ?? false,
        transferredUsersAffected: (j['transferred_users_affected'] as num?)?.toInt() ?? 0,
        token: j['preview_token'] as String?,
      );
}

class AdjustmentRecord {
  final String weekLabel;
  final String userName;
  final double actualTransferred;
  final double oldTotal;
  final double newTotal;
  final double adjustment;
  const AdjustmentRecord({
    required this.weekLabel,
    required this.userName,
    required this.actualTransferred,
    required this.oldTotal,
    required this.newTotal,
    required this.adjustment,
  });

  factory AdjustmentRecord.fromJson(Map<String, dynamic> j) => AdjustmentRecord(
        weekLabel: j['week_label'] as String? ?? '',
        userName: j['user_name'] as String? ?? '',
        actualTransferred: toDoubleOrNull(j['actual_transferred']) ?? 0,
        oldTotal: toDoubleOrNull(j['old_total_bonus']) ?? 0,
        newTotal: toDoubleOrNull(j['new_total_bonus']) ?? 0,
        adjustment: toDoubleOrNull(j['adjustment_required']) ?? 0,
      );
}

class CorrectionResult {
  final String status;
  final List<AffectedReport> recalculated;
  final List<AdjustmentRecord> adjustments;
  final String? message;
  const CorrectionResult({
    required this.status,
    this.recalculated = const [],
    this.adjustments = const [],
    this.message,
  });

  factory CorrectionResult.fromJson(Map<String, dynamic> j) => CorrectionResult(
        status: j['status'] as String? ?? '',
        recalculated: (j['recalculated_reports'] as List<dynamic>? ?? [])
            .map((e) => AffectedReport.fromJson(e as Map<String, dynamic>))
            .toList(),
        adjustments: (j['adjustments'] as List<dynamic>? ?? [])
            .map((e) => AdjustmentRecord.fromJson(e as Map<String, dynamic>))
            .toList(),
        message: j['message'] as String?,
      );
}
