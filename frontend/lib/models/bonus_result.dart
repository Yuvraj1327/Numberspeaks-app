/// One referral (R.N) behind a client's R.B for the week. Mirrors `ReferralLine`
/// (app/schemas/bonus.py). `rb` is what the app calculated; `sourceRb` is what the
/// imported bonus sheet printed (kept as imported, never overwritten).
class ReferralLine {
  final String entryId;
  final String referredUserId;
  final String? referredName;
  final String? referredClientId;
  final double rate;
  final double? referredPl;

  /// Earned referral bonus for this line, 2 dp: + if the referred user lost, - if they won.
  final double? adjustment;
  final String amountSource;
  final double? rb;
  final double? sourceRb;
  final double? sourceReferredPl;

  const ReferralLine({
    required this.entryId,
    required this.referredUserId,
    this.referredName,
    this.referredClientId,
    required this.rate,
    this.referredPl,
    this.adjustment,
    this.amountSource = 'report',
    this.rb,
    this.sourceRb,
    this.sourceReferredPl,
  });

  /// "809" for a client imported from a sheet, otherwise the user's name.
  String get label => (referredClientId != null && referredClientId!.isNotEmpty)
      ? referredClientId!
      : (referredName ?? '—');

  factory ReferralLine.fromJson(Map<String, dynamic> json) {
    return ReferralLine(
      entryId: json['entry_id'] as String? ?? '',
      referredUserId: json['referred_user_id'] as String? ?? '',
      referredName: json['referred_name'] as String?,
      referredClientId: json['referred_client_id'] as String?,
      rate: toDouble(json['rate']),
      referredPl: toDoubleOrNull(json['referred_pl']),
      adjustment: toDoubleOrNull(json['adjustment']),
      amountSource: json['amount_source'] as String? ?? 'report',
      rb: toDoubleOrNull(json['rb']),
      sourceRb: toDoubleOrNull(json['source_rb']),
      sourceReferredPl: toDoubleOrNull(json['source_referred_pl']),
    );
  }
}

/// Mirrors `LrLedgerEntry` (app/schemas/lr.py): one client's LR Bonus ledger row for one week.
class LrLedgerEntry {
  final String reportId;
  final String userId;
  final double previousLrBonus;
  final String previousLrSource;
  final double totalBonus;
  final double lrSurplus;
  final double? actualTransferred;

  const LrLedgerEntry({
    required this.reportId,
    required this.userId,
    required this.previousLrBonus,
    required this.previousLrSource,
    required this.totalBonus,
    required this.lrSurplus,
    required this.actualTransferred,
  });

  factory LrLedgerEntry.fromJson(Map<String, dynamic> json) {
    return LrLedgerEntry(
      reportId: json['report_id'] as String? ?? '',
      userId: json['user_id'] as String? ?? '',
      previousLrBonus: toDouble(json['previous_lr_bonus']),
      previousLrSource: json['previous_lr_source'] as String? ?? 'none',
      totalBonus: toDouble(json['total_bonus']),
      lrSurplus: toDouble(json['lr_surplus']),
      actualTransferred: toDoubleOrNull(json['actual_transferred']),
    );
  }
}

List<String> toStringList(dynamic value) =>
    value is List ? value.map((e) => e.toString()).toList() : const <String>[];

/// Mirrors `BonusResult` (app/schemas/bonus.py) exactly.
///
/// The calculation fields are all null until the admin has confirmed the
/// calculation — the UI treats null as "not calculated yet" and never
/// substitutes or computes a value for it.
///
/// `payableBonus` is the amount actually owed (never negative). It is the
/// same number the backend also returns as `bonus_amount`.
class BonusResult {
  final String bonusResultId;
  final String reportId;
  final String userId;

  /// The casino user's User ID / Name, as it appears in the report.
  final String userName;
  final String? whatsappNumber;
  final String? level;
  final double casinoPts;
  final double sportPts;
  final double thirdPartyPts;
  final double profitLoss;
  final String? ptype;

  /// 'pending' (not yet calculated), 'calculated', 'invalid' (row failed
  /// validation and was not calculated) or 'excluded' (an Admin row: kept as
  /// imported, never calculated).
  final String calculationStatus;

  /// How the figures were produced: 'weekly_difference', 'baseline' (first
  /// report: totals saved, zero bonus), 'first_report' (first report: bonus on
  /// the full total), 'admin_excluded', or null for older rows.
  final String? calcBasis;

  /// The report the previous total was taken from (audit), and its week label.
  final String? previousReportId;
  final String? previousReportLabel;

  // --- Calculation breakdown (null until calculated) -------------------

  /// Reports are cumulative. `weeklyChange` = `currentReportTotal` -
  /// `previousReportTotal` is this week's actual win (+) / loss (-), and
  /// `bonusBasis` is the amount the bonus % was applied to. All null for a
  /// week calculated before weekly differences existed.
  final double? previousReportTotal;
  final double? currentReportTotal;
  final double? weeklyChange;
  final double? bonusBasis;
  final double? personalRateUsed;
  final double? personalAdjustment;
  final double? referralAdjustment;
  final double? previousBalance;
  final double? finalBalance;
  final double? payableBonus;
  final double? carryForwardBalance;
  final String? calculatedAt;

  /// Latest WhatsApp send attempt: 'pending' (never attempted), 'sending',
  /// 'queued' (accepted into No1API's queue; NOT yet confirmed sent/delivered),
  /// 'sent' (the provider confirmed), 'failed' (rejected; can be retried) or
  /// 'unknown' (may or may not have been delivered; check WhatsApp first).
  final String sendStatus;
  final String? sendError;
  final String? sentAt;

  final String? createdAt;

  /// Who referred this user in this period, and how many users they referred.
  final String? referrerUserId;
  final String? referrerName;
  final int referredCount;

  // --- Bonus sheet: Client ID, L.B / R.B / T.B (null for classic-format weeks) ---

  /// The CLIENT column of the bonus sheet: the stable identifier of this user.
  final String? clientId;

  /// Own L.B (personal rate x this week's P/L, whole coins), total R.B (rounded sum of
  /// the exact referral bonuses) and T.B = own L.B + total R.B.
  final double? ownLb;
  final double? totalRb;
  final double? totalBonus;

  /// The same figures exactly as printed on the imported sheet (never overwritten).
  final double? sourceOwnLb;
  final double? sourceTotalRb;
  final double? sourceTotalBonus;

  /// Differences between the sheet and the calculation, and missing-data warnings.
  final List<String> importFlags;
  final List<String> calcFlags;
  final List<ReferralLine> referralLines;

  // --- LR Bonus ledger (separate from the Win/Loss carry-forward) ---

  /// 'ledger' (previous week's T.B), 'manual', 'none' (first report) or 'missing'.
  final double? previousLrBonus;
  final String? previousLrSource;
  final double? lrSurplus;

  /// Coins actually transferred, entered by the admin. Null = not recorded yet.
  final double? actualTransferred;

  // --- Carry Forward Bonus (SURPLUS PDF): imported reference data, read-only ---
  // Shown next to the figures above but NEVER part of personal / referral / previous balance /
  // final payable. Null amount = no value (never 0).

  /// The SURPLUS value from the imported PDF; null when none was imported for this user.
  final double? carryForwardBonusAmount;

  /// 'imported', 'not_in_pdf' (a PDF is attached but this user is not in it) or 'not_uploaded'.
  final String carryForwardBonusStatus;
  final int? carryForwardBonusVersion;
  final String? carryForwardBonusSourceFile;

  /// ISO-8601 with the Asia/Kolkata offset.
  final String? carryForwardBonusSubmittedAt;

  const BonusResult({
    required this.bonusResultId,
    required this.reportId,
    required this.userId,
    required this.userName,
    required this.whatsappNumber,
    required this.level,
    required this.casinoPts,
    required this.sportPts,
    required this.thirdPartyPts,
    required this.profitLoss,
    required this.ptype,
    required this.calculationStatus,
    required this.personalRateUsed,
    required this.personalAdjustment,
    required this.referralAdjustment,
    required this.previousBalance,
    required this.finalBalance,
    required this.payableBonus,
    required this.carryForwardBalance,
    required this.calculatedAt,
    required this.sendStatus,
    required this.sendError,
    required this.sentAt,
    required this.createdAt,
    this.calcBasis,
    this.previousReportId,
    this.previousReportLabel,
    this.previousReportTotal,
    this.currentReportTotal,
    this.weeklyChange,
    this.bonusBasis,
    this.referrerUserId,
    this.referrerName,
    this.referredCount = 0,
    this.clientId,
    this.ownLb,
    this.totalRb,
    this.totalBonus,
    this.sourceOwnLb,
    this.sourceTotalRb,
    this.sourceTotalBonus,
    this.importFlags = const [],
    this.calcFlags = const [],
    this.referralLines = const [],
    this.previousLrBonus,
    this.previousLrSource,
    this.lrSurplus,
    this.actualTransferred,
    this.carryForwardBonusAmount,
    this.carryForwardBonusStatus = 'not_uploaded',
    this.carryForwardBonusVersion,
    this.carryForwardBonusSourceFile,
    this.carryForwardBonusSubmittedAt,
  });

  /// This week has bonus-sheet figures (a calculation produced T.B).
  bool get hasSheetBonus => isCalculated && totalBonus != null;

  /// The LR ledger has a row for this week.
  bool get hasLrLedger => previousLrBonus != null;

  List<String> get allFlags => [...importFlags, ...calcFlags];

  bool get hasReferrer => referrerName != null && referrerName!.isNotEmpty;

  bool get isCalculated => calculationStatus == 'calculated';

  /// An Admin row: its source data is shown, but it has no bonus / payable / carry-forward.
  bool get isExcluded => calculationStatus == 'excluded';

  /// First report for this client, saved as a baseline (zero bonus).
  bool get isBaseline => calcBasis == 'baseline';

  /// First report for this client, bonus calculated on the full total.
  bool get isFirstReportCalculated => calcBasis == 'first_report';

  /// A one-line explanation of how this row was treated, or null for an ordinary weekly row.
  String? get basisNote => switch (calcBasis) {
        'baseline' => 'Baseline report: cumulative total saved, no bonus generated. Bonuses start from the next report.',
        'first_report' => 'First report: no previous report, so the bonus was calculated on the full total.',
        'admin_excluded' =>
          'Admin row: kept as imported, excluded from bonus, payable and carry-forward calculations.',
        _ => null,
      };

  /// The bonus actually owed (0 when nothing is owed or not calculated yet).
  double get payable => payableBonus ?? 0;

  bool get hasPayableBonus => isCalculated && payable > 0;

  bool get hasWhatsAppNumber => whatsappNumber != null && whatsappNumber!.trim().isNotEmpty;

  bool get isSent => sendStatus == 'sent';
  bool get isSending => sendStatus == 'sending';
  bool get isQueued => sendStatus == 'queued';

  /// The provider has accepted the message but has not confirmed delivery.
  bool get isPendingDelivery => isSending || isQueued;

  /// The provider has the message (queued or sent). Bulk runs skip these; a
  /// deliberate single Resend is still allowed.
  bool get isAccepted => isQueued || isSent;
  bool get isSendFailed => sendStatus == 'failed';
  bool get isSendUnknown => sendStatus == 'unknown';

  /// A previous attempt exists that did not succeed, so the button says "Retry send".
  bool get canRetrySend => isSendFailed || isSendUnknown || isSending;

  /// A copy with the fields the app changes locally after a successful save
  /// (a new WhatsApp number, or a new send status). Everything else
  /// is carried over unchanged. [clearWhatsAppNumber] sets the number to null
  /// (a null [whatsappNumber] argument means "leave as is").
  BonusResult copyWith({
    String? whatsappNumber,
    bool clearWhatsAppNumber = false,
    String? sendStatus,
    String? sendError,
    bool clearSendError = false,
    String? sentAt,
    double? previousLrBonus,
    String? previousLrSource,
    double? lrSurplus,
    double? actualTransferred,
    bool clearActualTransferred = false,
  }) {
    return BonusResult(
      bonusResultId: bonusResultId,
      reportId: reportId,
      userId: userId,
      userName: userName,
      whatsappNumber: clearWhatsAppNumber ? null : (whatsappNumber ?? this.whatsappNumber),
      level: level,
      casinoPts: casinoPts,
      sportPts: sportPts,
      thirdPartyPts: thirdPartyPts,
      profitLoss: profitLoss,
      ptype: ptype,
      calculationStatus: calculationStatus,
      calcBasis: calcBasis,
      previousReportId: previousReportId,
      previousReportLabel: previousReportLabel,
      previousReportTotal: previousReportTotal,
      currentReportTotal: currentReportTotal,
      weeklyChange: weeklyChange,
      bonusBasis: bonusBasis,
      personalRateUsed: personalRateUsed,
      personalAdjustment: personalAdjustment,
      referralAdjustment: referralAdjustment,
      previousBalance: previousBalance,
      finalBalance: finalBalance,
      payableBonus: payableBonus,
      carryForwardBalance: carryForwardBalance,
      calculatedAt: calculatedAt,
      sendStatus: sendStatus ?? this.sendStatus,
      sendError: clearSendError ? null : (sendError ?? this.sendError),
      sentAt: sentAt ?? this.sentAt,
      createdAt: createdAt,
      referrerUserId: referrerUserId,
      referrerName: referrerName,
      referredCount: referredCount,
      clientId: clientId,
      ownLb: ownLb,
      totalRb: totalRb,
      totalBonus: totalBonus,
      sourceOwnLb: sourceOwnLb,
      sourceTotalRb: sourceTotalRb,
      sourceTotalBonus: sourceTotalBonus,
      importFlags: importFlags,
      calcFlags: calcFlags,
      referralLines: referralLines,
      previousLrBonus: previousLrBonus ?? this.previousLrBonus,
      previousLrSource: previousLrSource ?? this.previousLrSource,
      lrSurplus: lrSurplus ?? this.lrSurplus,
      actualTransferred: clearActualTransferred ? null : (actualTransferred ?? this.actualTransferred),
      carryForwardBonusAmount: carryForwardBonusAmount,
      carryForwardBonusStatus: carryForwardBonusStatus,
      carryForwardBonusVersion: carryForwardBonusVersion,
      carryForwardBonusSourceFile: carryForwardBonusSourceFile,
      carryForwardBonusSubmittedAt: carryForwardBonusSubmittedAt,
    );
  }

  factory BonusResult.fromJson(Map<String, dynamic> json) {
    return BonusResult(
      bonusResultId: json['bonus_result_id'] as String? ?? '',
      reportId: json['report_id'] as String? ?? '',
      userId: json['user_id'] as String? ?? '',
      userName: json['user_name'] as String? ?? '',
      whatsappNumber: json['whatsapp_number'] as String?,
      level: json['level'] as String?,
      casinoPts: toDouble(json['casino_pts']),
      sportPts: toDouble(json['sport_pts']),
      thirdPartyPts: toDouble(json['third_party_pts']),
      profitLoss: toDouble(json['profit_loss']),
      ptype: json['ptype'] as String?,
      calculationStatus: json['calculation_status'] as String? ?? 'pending',
      calcBasis: json['calc_basis'] as String?,
      previousReportId: json['previous_report_id'] as String?,
      previousReportLabel: json['previous_report_label'] as String?,
      previousReportTotal: toDoubleOrNull(json['previous_report_total']),
      currentReportTotal: toDoubleOrNull(json['current_report_total']),
      weeklyChange: toDoubleOrNull(json['weekly_change']),
      bonusBasis: toDoubleOrNull(json['bonus_basis']),
      personalRateUsed: toDoubleOrNull(json['personal_rate_used']),
      personalAdjustment: toDoubleOrNull(json['personal_adjustment']),
      referralAdjustment: toDoubleOrNull(json['referral_adjustment']),
      previousBalance: toDoubleOrNull(json['previous_balance']),
      finalBalance: toDoubleOrNull(json['final_balance']),
      payableBonus: toDoubleOrNull(json['payable_bonus']) ?? toDoubleOrNull(json['bonus_amount']),
      carryForwardBalance: toDoubleOrNull(json['carry_forward_balance']),
      calculatedAt: json['calculated_at'] as String?,
      sendStatus: json['send_status'] as String? ?? 'pending',
      sendError: json['send_error'] as String?,
      sentAt: json['sent_at'] as String?,
      createdAt: json['created_at'] as String?,
      referrerUserId: json['referrer_user_id'] as String?,
      referrerName: json['referrer_name'] as String?,
      referredCount: toInt(json['referred_count']),
      clientId: json['client_id'] as String?,
      ownLb: toDoubleOrNull(json['own_lb']),
      totalRb: toDoubleOrNull(json['total_rb']),
      totalBonus: toDoubleOrNull(json['total_bonus']),
      sourceOwnLb: toDoubleOrNull(json['source_own_lb']),
      sourceTotalRb: toDoubleOrNull(json['source_total_rb']),
      sourceTotalBonus: toDoubleOrNull(json['source_total_bonus']),
      importFlags: toStringList(json['import_flags']),
      calcFlags: toStringList(json['calc_flags']),
      referralLines: (json['referral_lines'] as List<dynamic>? ?? [])
          .map((e) => ReferralLine.fromJson(e as Map<String, dynamic>))
          .toList(),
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
    );
  }
}

/// JSON numbers may arrive as int or double (or, defensively, a string).
double toDouble(dynamic value) {
  if (value == null) return 0;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString()) ?? 0;
}

double? toDoubleOrNull(dynamic value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString());
}

int toInt(dynamic value) {
  if (value == null) return 0;
  if (value is num) return value.toInt();
  return int.tryParse(value.toString()) ?? 0;
}
