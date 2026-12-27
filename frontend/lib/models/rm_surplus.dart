import 'bonus_result.dart' show toDoubleOrNull;

/// RM Report additions: the master SURPLUS, the running surplus ledger, the Default Bonus edit and the
/// Transferable Bonus PDF. Mirrors app/schemas/rm_surplus.py.
///
/// All of it is separate from the bonus engine's figures: none of it is part of Final Payable. A missing
/// value stays null — it is never shown, or treated, as 0.

/// Why a user's surplus can't be computed (admin review) — or why it is simply not there.
class LedgerStatus {
  LedgerStatus._();

  static const ok = 'ok';
  static const needsMaster = 'needs_master';
  static const needsActual = 'needs_actual';
  static const blocked = 'blocked';
  static const beforeStart = 'before_start';
  static const notCalculated = 'not_calculated';

  /// True when the admin has to do something for this user.
  static bool needsReview(String status) =>
      status == needsMaster || status == needsActual || status == blocked;

  static String explain(String status) => switch (status) {
        needsMaster => 'No initial surplus for this user. Set it in Master SURPLUS (an explicit 0 is a decision).',
        needsActual => 'This week has no bonus result for this user, so the surplus can\'t be computed.',
        blocked => 'An earlier week of this user is unresolved, so this week can\'t be computed yet.',
        beforeStart => 'This week is before the first week of the surplus ledger.',
        notCalculated => 'This week has not been calculated yet.',
        _ => '',
      };
}

class MasterImportInfo {
  final String importId;
  final String fileName;
  final String fileHash;
  final String? startsOn;
  final int matchedCount;
  final int unmatchedCount;
  final int skippedCount;
  final double totalAmount;
  final String submittedAt;
  final String submittedTimezone;

  const MasterImportInfo({
    required this.importId,
    required this.fileName,
    required this.fileHash,
    this.startsOn,
    this.matchedCount = 0,
    this.unmatchedCount = 0,
    this.skippedCount = 0,
    this.totalAmount = 0,
    this.submittedAt = '',
    this.submittedTimezone = 'Asia/Kolkata',
  });

  factory MasterImportInfo.fromJson(Map<String, dynamic> json) => MasterImportInfo(
        importId: json['import_id'] as String? ?? '',
        fileName: json['file_name'] as String? ?? '',
        fileHash: json['file_hash'] as String? ?? '',
        startsOn: json['starts_on'] as String?,
        matchedCount: (json['matched_count'] as num?)?.toInt() ?? 0,
        unmatchedCount: (json['unmatched_count'] as num?)?.toInt() ?? 0,
        skippedCount: (json['skipped_count'] as num?)?.toInt() ?? 0,
        totalAmount: toDoubleOrNull(json['total_amount']) ?? 0,
        submittedAt: json['submitted_at'] as String? ?? '',
        submittedTimezone: json['submitted_timezone'] as String? ?? 'Asia/Kolkata',
      );
}

class UnresolvedUser {
  final String userId;
  final String username;
  final String reason;
  final String? firstWeek;
  final int weeksAffected;

  const UnresolvedUser({
    required this.userId,
    required this.username,
    required this.reason,
    this.firstWeek,
    this.weeksAffected = 0,
  });

  factory UnresolvedUser.fromJson(Map<String, dynamic> json) => UnresolvedUser(
        userId: json['user_id'] as String? ?? '',
        username: json['username'] as String? ?? '',
        reason: json['reason'] as String? ?? LedgerStatus.needsMaster,
        firstWeek: json['first_week'] as String?,
        weeksAffected: (json['weeks_affected'] as num?)?.toInt() ?? 0,
      );
}

class PendingMasterEntry {
  final String username;
  final double amount;

  const PendingMasterEntry({required this.username, required this.amount});

  factory PendingMasterEntry.fromJson(Map<String, dynamic> json) => PendingMasterEntry(
        username: json['username'] as String? ?? '',
        amount: toDoubleOrNull(json['amount']) ?? 0,
      );
}

class MasterStatus {
  final bool imported;
  final MasterImportInfo? importInfo;
  final int entryCount;
  final int manualCount;
  final List<PendingMasterEntry> pendingUnmatched;
  final List<UnresolvedUser> unresolved;

  const MasterStatus({
    required this.imported,
    this.importInfo,
    this.entryCount = 0,
    this.manualCount = 0,
    this.pendingUnmatched = const [],
    this.unresolved = const [],
  });

  factory MasterStatus.fromJson(Map<String, dynamic> json) => MasterStatus(
        imported: json['imported'] as bool? ?? false,
        importInfo: json['import_info'] == null
            ? null
            : MasterImportInfo.fromJson(json['import_info'] as Map<String, dynamic>),
        entryCount: (json['entry_count'] as num?)?.toInt() ?? 0,
        manualCount: (json['manual_count'] as num?)?.toInt() ?? 0,
        pendingUnmatched: (json['pending_unmatched'] as List<dynamic>? ?? [])
            .map((e) => PendingMasterEntry.fromJson(e as Map<String, dynamic>))
            .toList(),
        unresolved: (json['unresolved'] as List<dynamic>? ?? [])
            .map((e) => UnresolvedUser.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

/// What importing the master SURPLUS PDF would do (nothing is saved yet).
class MasterPreview {
  final String fileName;
  final String fileHash;
  final int totalRows;
  final int matchedCount;
  final int unmatchedCount;
  final int duplicateCount;
  final int invalidCount;
  final int skippedCount;
  final double totalAmount;
  final int usersWithoutEntryCount;
  final List<String> usersWithoutEntry;
  final List<String> warnings;
  final bool canConfirm;
  final List<String> blockingReasons;

  const MasterPreview({
    required this.fileName,
    required this.fileHash,
    required this.totalRows,
    required this.matchedCount,
    required this.unmatchedCount,
    required this.duplicateCount,
    required this.invalidCount,
    required this.skippedCount,
    required this.totalAmount,
    required this.usersWithoutEntryCount,
    required this.usersWithoutEntry,
    required this.warnings,
    required this.canConfirm,
    required this.blockingReasons,
  });

  /// True when something will not be imported cleanly and the admin must accept that.
  bool get needsAcknowledgement => skippedCount > 0 || unmatchedCount > 0 || usersWithoutEntryCount > 0;

  factory MasterPreview.fromJson(Map<String, dynamic> json) => MasterPreview(
        fileName: json['file_name'] as String? ?? '',
        fileHash: json['file_hash'] as String? ?? '',
        totalRows: (json['total_rows'] as num?)?.toInt() ?? 0,
        matchedCount: (json['matched_count'] as num?)?.toInt() ?? 0,
        unmatchedCount: (json['unmatched_count'] as num?)?.toInt() ?? 0,
        duplicateCount: (json['duplicate_count'] as num?)?.toInt() ?? 0,
        invalidCount: ((json['invalid_amount_count'] as num?)?.toInt() ?? 0) +
            ((json['parse_error_count'] as num?)?.toInt() ?? 0),
        skippedCount: (json['skipped_count'] as num?)?.toInt() ?? 0,
        totalAmount: toDoubleOrNull(json['total_amount']) ?? 0,
        usersWithoutEntryCount: (json['users_without_entry_count'] as num?)?.toInt() ?? 0,
        usersWithoutEntry: (json['users_without_entry'] as List<dynamic>? ?? []).cast<String>(),
        warnings: (json['warnings'] as List<dynamic>? ?? []).cast<String>(),
        canConfirm: json['can_confirm'] as bool? ?? false,
        blockingReasons: (json['blocking_reasons'] as List<dynamic>? ?? []).cast<String>(),
      );
}

/// One user's lines in the week's ledger (the response of a Default Bonus edit).
class LedgerRow {
  final String userId;
  final String username;
  final double? openingSurplus;
  final double defaultBonus;
  final bool defaultBonusEdited;
  final double? actualBonus;
  final double? surplusAddition;
  final double? closingSurplus;
  final String status;
  final List<String> flags;

  const LedgerRow({
    required this.userId,
    required this.username,
    this.openingSurplus,
    required this.defaultBonus,
    this.defaultBonusEdited = false,
    this.actualBonus,
    this.surplusAddition,
    this.closingSurplus,
    this.status = LedgerStatus.ok,
    this.flags = const [],
  });

  factory LedgerRow.fromJson(Map<String, dynamic> json) => LedgerRow(
        userId: json['user_id'] as String? ?? '',
        username: json['username'] as String? ?? '',
        openingSurplus: toDoubleOrNull(json['opening_surplus']),
        defaultBonus: toDoubleOrNull(json['default_bonus']) ?? 100,
        defaultBonusEdited: json['default_bonus_edited'] as bool? ?? false,
        actualBonus: toDoubleOrNull(json['actual_bonus']),
        surplusAddition: toDoubleOrNull(json['surplus_addition']),
        closingSurplus: toDoubleOrNull(json['closing_surplus']),
        status: json['status'] as String? ?? LedgerStatus.ok,
        flags: (json['flags'] as List<dynamic>? ?? []).cast<String>(),
      );
}

class TransferableLine {
  final String userId;
  final String username;
  final double defaultBonus;

  /// The recorded transfer of this week; null = none recorded. Display only.
  final double? actualTransferred;

  /// Used for users hidden from the table: whether their bonus is approved.
  final bool approved;

  const TransferableLine({
    required this.userId,
    required this.username,
    required this.defaultBonus,
    this.actualTransferred,
    this.approved = false,
  });

  factory TransferableLine.fromJson(Map<String, dynamic> json) => TransferableLine(
        userId: json['user_id'] as String? ?? '',
        username: json['username'] as String? ?? '',
        defaultBonus: toDoubleOrNull(json['default_bonus']) ?? 0,
        actualTransferred: toDoubleOrNull(json['actual_transferred']),
        approved: json['approved'] as bool? ?? false,
      );
}

/// What the Transferable Bonus PDF would contain right now. Previewing writes nothing and marks nothing as
/// transferred.
class TransferablePreview {
  final String? weekLabel;
  final String? periodStart;
  final String? periodEnd;
  final List<TransferableLine> lines;

  /// Customer Report Exempt users: not in the table, approved from the Transferable Bonus tab.
  final List<TransferableLine> hiddenUsers;
  final int userCount;
  final double totalAmount;
  final int skippedUntickedCount;
  final int? previousExportNumber;
  final bool identicalToPrevious;

  const TransferablePreview({
    this.weekLabel,
    this.periodStart,
    this.periodEnd,
    required this.lines,
    this.hiddenUsers = const [],
    required this.userCount,
    required this.totalAmount,
    this.skippedUntickedCount = 0,
    this.previousExportNumber,
    this.identicalToPrevious = false,
  });

  factory TransferablePreview.fromJson(Map<String, dynamic> json) => TransferablePreview(
        weekLabel: json['week_label'] as String?,
        periodStart: json['period_start'] as String?,
        periodEnd: json['period_end'] as String?,
        lines: (json['lines'] as List<dynamic>? ?? [])
            .map((e) => TransferableLine.fromJson(e as Map<String, dynamic>))
            .toList(),
        hiddenUsers: (json['hidden_users'] as List<dynamic>? ?? [])
            .map((e) => TransferableLine.fromJson(e as Map<String, dynamic>))
            .toList(),
        userCount: (json['user_count'] as num?)?.toInt() ?? 0,
        totalAmount: toDoubleOrNull(json['total_amount']) ?? 0,
        skippedUntickedCount: (json['skipped_unticked_count'] as num?)?.toInt() ?? 0,
        previousExportNumber: (json['previous_export_number'] as num?)?.toInt(),
        identicalToPrevious: json['identical_to_previous'] as bool? ?? false,
      );
}

/// The generated PDF and what the server said about it.
class TransferablePdf {
  final List<int> bytes;
  final String fileName;
  final int exportNumber;
  final bool reissued;
  final int userCount;
  final double total;

  const TransferablePdf({
    required this.bytes,
    required this.fileName,
    required this.exportNumber,
    required this.reissued,
    required this.userCount,
    required this.total,
  });
}

/// Old versus new surplus of one week, if the Bonus Approval rule started on a given date.
class ApprovalWeekPreview {
  final String weekLabel;
  final int approved;
  final int notApproved;
  final double oldClosingTotal;
  final double newClosingTotal;
  final int changedUsers;

  const ApprovalWeekPreview({
    required this.weekLabel,
    required this.approved,
    required this.notApproved,
    required this.oldClosingTotal,
    required this.newClosingTotal,
    required this.changedUsers,
  });

  factory ApprovalWeekPreview.fromJson(Map<String, dynamic> json) => ApprovalWeekPreview(
        weekLabel: json['week_label'] as String? ?? '',
        approved: (json['approved'] as num?)?.toInt() ?? 0,
        notApproved: (json['not_approved'] as num?)?.toInt() ?? 0,
        oldClosingTotal: toDoubleOrNull(json['old_closing_total']) ?? 0,
        newClosingTotal: toDoubleOrNull(json['new_closing_total']) ?? 0,
        changedUsers: (json['changed'] as List<dynamic>? ?? []).length,
      );
}
