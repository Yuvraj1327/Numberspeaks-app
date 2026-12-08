import 'bonus_result.dart' show toDouble, toDoubleOrNull, toInt;

/// Carry Forward Bonus (SURPLUS PDF) models. Mirror app/schemas/carry_forward.py.
///
/// Everything here is imported reference data. None of it is ever added to, or
/// subtracted from, a bonus / payable figure.

/// What became of one USERNAME / SURPLUS record of the PDF.
enum CarryForwardRowStatus {
  matched,
  unmatched,
  duplicate,
  invalidAmount,
  parseError;

  static CarryForwardRowStatus fromString(String? value) => switch (value) {
        'matched' => matched,
        'unmatched' => unmatched,
        'duplicate' => duplicate,
        'invalid_amount' => invalidAmount,
        _ => parseError,
      };

  String get label => switch (this) {
        matched => 'Matched',
        unmatched => 'Not in this week',
        duplicate => 'Duplicate',
        invalidAmount => 'Invalid amount',
        parseError => 'Unreadable',
      };

  /// Only matched rows are imported.
  bool get isImported => this == matched;
}

class CarryForwardRow {
  final int rowNumber;
  final int page;
  final String username;
  final String rawAmount;

  /// Null when the amount could not be read — never 0.
  final double? amount;
  final CarryForwardRowStatus status;
  final String? message;

  const CarryForwardRow({
    required this.rowNumber,
    required this.page,
    required this.username,
    required this.rawAmount,
    required this.amount,
    required this.status,
    this.message,
  });

  factory CarryForwardRow.fromJson(Map<String, dynamic> json) => CarryForwardRow(
        rowNumber: toInt(json['row_number']),
        page: toInt(json['page']),
        username: json['username'] as String? ?? '',
        rawAmount: json['raw_amount'] as String? ?? '',
        amount: toDoubleOrNull(json['amount']),
        status: CarryForwardRowStatus.fromString(json['status'] as String?),
        message: json['message'] as String?,
      );
}

/// One stored version of the SURPLUS PDF of a weekly report.
class CarryForwardImportInfo {
  final String importId;
  final String reportId;
  final int version;

  /// 'active' (in use) or 'superseded' (replaced by a corrected PDF; kept as history).
  final String status;
  final String fileName;
  final int pagesProcessed;
  final int parsedCount;
  final int matchedCount;
  final int skippedCount;
  final double totalAmount;

  /// ISO-8601 with the Asia/Kolkata (+05:30) offset, recorded by the backend.
  final String submittedAt;
  final String? replaceReason;
  final List<CarryForwardRow> skippedRows;

  const CarryForwardImportInfo({
    required this.importId,
    required this.reportId,
    required this.version,
    required this.status,
    required this.fileName,
    required this.pagesProcessed,
    required this.parsedCount,
    required this.matchedCount,
    required this.skippedCount,
    required this.totalAmount,
    required this.submittedAt,
    this.replaceReason,
    this.skippedRows = const [],
  });

  bool get isActive => status == 'active';

  /// The submission time exactly as recorded (IST), e.g. `08 Dec 2026, 5:26 PM IST`.
  String get submittedLabel => formatIst(submittedAt);

  factory CarryForwardImportInfo.fromJson(Map<String, dynamic> json) => CarryForwardImportInfo(
        importId: json['import_id'] as String? ?? '',
        reportId: json['report_id'] as String? ?? '',
        version: toInt(json['version']),
        status: json['status'] as String? ?? '',
        fileName: json['file_name'] as String? ?? '',
        pagesProcessed: toInt(json['pages_processed']),
        parsedCount: toInt(json['parsed_count']),
        matchedCount: toInt(json['matched_count']),
        skippedCount: toInt(json['skipped_count']),
        totalAmount: toDouble(json['total_amount']),
        submittedAt: json['submitted_at'] as String? ?? '',
        replaceReason: json['replace_reason'] as String?,
        skippedRows: (json['skipped_rows'] as List<dynamic>? ?? [])
            .map((e) => CarryForwardRow.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

/// The validation summary shown BEFORE anything is saved.
class CarryForwardPreview {
  final String reportId;
  final String? weekLabel;
  final String fileName;
  final String fileHash;
  final int pagesProcessed;
  final int totalRows;
  final int matchedCount;
  final int unmatchedCount;
  final int duplicateCount;
  final int invalidAmountCount;
  final int parseErrorCount;
  final int zeroCount;
  final int positiveCount;
  final double totalAmount;
  final int reportUserCount;
  final int usersWithoutEntryCount;
  final List<String> usersWithoutEntry;
  final List<CarryForwardRow> rows;
  final List<String> warnings;
  final int skippedCount;
  final bool canConfirm;
  final List<String> blockingReasons;
  final CarryForwardImportInfo? existingImport;
  final bool requiresReplace;
  final bool identicalToExisting;

  const CarryForwardPreview({
    required this.reportId,
    required this.weekLabel,
    required this.fileName,
    required this.fileHash,
    required this.pagesProcessed,
    required this.totalRows,
    required this.matchedCount,
    required this.unmatchedCount,
    required this.duplicateCount,
    required this.invalidAmountCount,
    required this.parseErrorCount,
    required this.zeroCount,
    required this.positiveCount,
    required this.totalAmount,
    required this.reportUserCount,
    required this.usersWithoutEntryCount,
    required this.usersWithoutEntry,
    required this.rows,
    required this.warnings,
    required this.skippedCount,
    required this.canConfirm,
    required this.blockingReasons,
    required this.existingImport,
    required this.requiresReplace,
    required this.identicalToExisting,
  });

  factory CarryForwardPreview.fromJson(Map<String, dynamic> json) => CarryForwardPreview(
        reportId: json['report_id'] as String? ?? '',
        weekLabel: json['week_label'] as String?,
        fileName: json['file_name'] as String? ?? '',
        fileHash: json['file_hash'] as String? ?? '',
        pagesProcessed: toInt(json['pages_processed']),
        totalRows: toInt(json['total_rows']),
        matchedCount: toInt(json['matched_count']),
        unmatchedCount: toInt(json['unmatched_count']),
        duplicateCount: toInt(json['duplicate_count']),
        invalidAmountCount: toInt(json['invalid_amount_count']),
        parseErrorCount: toInt(json['parse_error_count']),
        zeroCount: toInt(json['zero_count']),
        positiveCount: toInt(json['positive_count']),
        totalAmount: toDouble(json['total_amount']),
        reportUserCount: toInt(json['report_user_count']),
        usersWithoutEntryCount: toInt(json['users_without_entry_count']),
        usersWithoutEntry: (json['users_without_entry'] as List<dynamic>? ?? []).map((e) => e.toString()).toList(),
        rows: (json['rows'] as List<dynamic>? ?? [])
            .map((e) => CarryForwardRow.fromJson(e as Map<String, dynamic>))
            .toList(),
        warnings: (json['warnings'] as List<dynamic>? ?? []).map((e) => e.toString()).toList(),
        skippedCount: toInt(json['skipped_count']),
        canConfirm: json['can_confirm'] as bool? ?? false,
        blockingReasons: (json['blocking_reasons'] as List<dynamic>? ?? []).map((e) => e.toString()).toList(),
        existingImport: json['existing_import'] == null
            ? null
            : CarryForwardImportInfo.fromJson(json['existing_import'] as Map<String, dynamic>),
        requiresReplace: json['requires_replace'] as bool? ?? false,
        identicalToExisting: json['identical_to_existing'] as bool? ?? false,
      );
}

class CarryForwardImportResult {
  final CarryForwardImportInfo imported;
  final String? replacedImportId;

  const CarryForwardImportResult({required this.imported, this.replacedImportId});

  factory CarryForwardImportResult.fromJson(Map<String, dynamic> json) => CarryForwardImportResult(
        imported: CarryForwardImportInfo.fromJson(json['imported'] as Map<String, dynamic>? ?? const {}),
        replacedImportId: json['replaced_import_id'] as String?,
      );
}

/// The Carry Forward PDF attached to a weekly report: the active version and every earlier one.
class CarryForwardReportStatus {
  final bool hasCarryForward;
  final CarryForwardImportInfo? active;
  final List<CarryForwardImportInfo> versions;

  const CarryForwardReportStatus({required this.hasCarryForward, this.active, this.versions = const []});

  factory CarryForwardReportStatus.fromJson(Map<String, dynamic> json) => CarryForwardReportStatus(
        hasCarryForward: json['has_carry_forward'] as bool? ?? false,
        active: json['active'] == null
            ? null
            : CarryForwardImportInfo.fromJson(json['active'] as Map<String, dynamic>),
        versions: (json['versions'] as List<dynamic>? ?? [])
            .map((e) => CarryForwardImportInfo.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

/// Renders a backend timestamp (ISO-8601, Asia/Kolkata offset) as the wall-clock time recorded in
/// India — NOT converted to the device's zone — e.g. `8 Dec 2026, 5:26 PM IST`.
String formatIst(String? iso) {
  if (iso == null || iso.isEmpty) return '—';
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})').firstMatch(iso);
  if (match == null) return iso;
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final month = int.parse(match.group(2)!);
  final hour24 = int.parse(match.group(4)!);
  final hour12 = hour24 % 12 == 0 ? 12 : hour24 % 12;
  final ampm = hour24 >= 12 ? 'PM' : 'AM';
  return '${int.parse(match.group(3)!)} ${months[month - 1]} ${match.group(1)}, '
      '$hour12:${match.group(5)} $ampm IST';
}

/// How a user's Carry Forward Bonus should be shown. Never invents a 0: a user missing from the
/// PDF, or a week with no PDF, shows a dash with the reason.
class CarryForwardDisplay {
  final String value;
  final String? note;
  final bool hasAmount;

  const CarryForwardDisplay(this.value, this.note, this.hasAmount);

  factory CarryForwardDisplay.from({
    required double? amount,
    required String status,
    required String Function(double) money,
  }) {
    if (status == 'imported' && amount != null) return CarryForwardDisplay(money(amount), null, true);
    if (status == 'not_in_pdf') return const CarryForwardDisplay('—', 'Not listed in the SURPLUS PDF', false);
    return const CarryForwardDisplay('—', 'No SURPLUS PDF uploaded for this week', false);
  }
}
