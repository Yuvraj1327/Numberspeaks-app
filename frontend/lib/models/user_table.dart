import 'bonus_result.dart' show toDoubleOrNull;
import 'rm_surplus.dart' show LedgerRow, LedgerStatus;

/// The User-wise Report Table of ONE weekly report (RM REPORT layout). Mirrors app/schemas/user_table.py.
///
/// Surplus Bonus is the Closing Surplus of the RM running surplus ledger; Actual Bonus is the week's existing
/// bonus result (T.B) and Default Bonus the week's snapshot. None of them is part of Final Payable. Missing
/// values stay null — they are never shown as 0.

class UserTableColumnInfo {
  final String key;
  final String label;

  /// False when the app has no defined source for the column (it is shown, but blank).
  final bool available;
  final String? source;

  const UserTableColumnInfo(
      {required this.key,
      required this.label,
      required this.available,
      this.source});

  factory UserTableColumnInfo.fromJson(Map<String, dynamic> json) =>
      UserTableColumnInfo(
        key: json['key'] as String? ?? '',
        label: json['label'] as String? ?? '',
        available: json['available'] as bool? ?? false,
        source: json['source'] as String?,
      );
}

class UserTableRow {
  final String userId;
  final String username;
  final String? clientId;

  /// The Closing Surplus (null = it can't be computed yet; never 0).
  final double? surplusBonus;

  /// [LedgerStatus]: 'ok' | 'needs_master' | 'needs_actual' | 'blocked' | 'before_start' | 'not_calculated'.
  final String surplusStatus;
  final double? openingSurplus;
  final double? surplusAddition;
  final double? closingSurplus;
  final List<String> ledgerFlags;
  final double? weeklyPl;

  /// The week's existing bonus result (T.B), as stored (a win can make it negative).
  final double? actualBonus;
  final double? defaultBonus;
  final bool defaultBonusEdited;

  /// The per-week SURPLUS PDF value (Carry Forward Bonus) — display only, unrelated to the ledger.
  final double? carryForwardBonus;
  final double? transferredBonus;

  const UserTableRow({
    required this.userId,
    required this.username,
    this.clientId,
    this.surplusBonus,
    this.surplusStatus = LedgerStatus.notCalculated,
    this.openingSurplus,
    this.surplusAddition,
    this.closingSurplus,
    this.ledgerFlags = const [],
    this.weeklyPl,
    this.actualBonus,
    this.defaultBonus,
    this.defaultBonusEdited = false,
    this.carryForwardBonus,
    this.transferredBonus,
  });

  /// True when this row has a ledger snapshot (so Default Bonus can be edited).
  bool get hasSnapshot => defaultBonus != null;

  /// This row with the ledger figures the server returned after a Default Bonus edit.
  UserTableRow withLedger(LedgerRow l) => UserTableRow(
        userId: userId,
        username: username,
        clientId: clientId,
        surplusBonus: l.closingSurplus,
        surplusStatus: l.status,
        openingSurplus: l.openingSurplus,
        surplusAddition: l.surplusAddition,
        closingSurplus: l.closingSurplus,
        ledgerFlags: l.flags,
        weeklyPl: weeklyPl,
        actualBonus: l.actualBonus,
        defaultBonus: l.defaultBonus,
        defaultBonusEdited: l.defaultBonusEdited,
        carryForwardBonus: carryForwardBonus,
        transferredBonus: transferredBonus,
      );

  factory UserTableRow.fromJson(Map<String, dynamic> json) => UserTableRow(
        userId: json['user_id'] as String? ?? '',
        username: json['username'] as String? ?? '',
        clientId: json['client_id'] as String?,
        surplusBonus: toDoubleOrNull(json['surplus_bonus']),
        surplusStatus: json['surplus_status'] as String? ?? LedgerStatus.notCalculated,
        openingSurplus: toDoubleOrNull(json['opening_surplus']),
        surplusAddition: toDoubleOrNull(json['surplus_addition']),
        closingSurplus: toDoubleOrNull(json['closing_surplus']),
        ledgerFlags: (json['ledger_flags'] as List<dynamic>? ?? []).cast<String>(),
        weeklyPl: toDoubleOrNull(json['weekly_pl']),
        actualBonus: toDoubleOrNull(json['actual_bonus']),
        defaultBonus: toDoubleOrNull(json['default_bonus']),
        defaultBonusEdited: json['default_bonus_edited'] as bool? ?? false,
        carryForwardBonus: toDoubleOrNull(json['carry_forward_bonus']),
        transferredBonus: toDoubleOrNull(json['transferred_bonus']),
      );
}

/// How a Surplus value is shown: the amount, or a dash with the reason it is missing.
class SurplusDisplay {
  final String value;
  final String? note;
  final bool hasAmount;

  const SurplusDisplay(this.value, this.note, this.hasAmount);

  factory SurplusDisplay.from({
    required double? amount,
    required String status,
    required String Function(double) money,
  }) {
    if (amount != null) {
      return SurplusDisplay(money(amount), 'Closing Surplus of the running surplus ledger', true);
    }
    final why = LedgerStatus.explain(status);
    return SurplusDisplay('—', why.isEmpty ? 'No surplus value yet' : why, false);
  }
}

class UserTableData {
  final String reportId;
  final String? weekLabel;
  final String? periodStart;
  final String? periodEnd;
  final String fileName;
  final String status;
  final String? carryForwardFileName;

  /// The master SURPLUS PDF has been imported.
  final bool masterImported;

  /// Users of this week the ledger can't compute (admin review).
  final int ledgerReviewCount;
  final List<UserTableColumnInfo> columns;
  final List<UserTableRow> rows;

  /// Users ticked in the Checkbox column, as saved on the server for this owner + report. Only a
  /// tick-mark: not a payment or transfer status.
  final List<String> selectedUserIds;

  /// This week is under the Bonus Approval rule: the surplus counts approved bonuses only.
  final bool approvalRuleApplies;

  const UserTableData({
    required this.reportId,
    required this.weekLabel,
    required this.periodStart,
    required this.periodEnd,
    required this.fileName,
    required this.status,
    required this.carryForwardFileName,
    this.masterImported = true,
    this.ledgerReviewCount = 0,
    required this.columns,
    required this.rows,
    this.selectedUserIds = const [],
    this.approvalRuleApplies = false,
  });

  factory UserTableData.fromJson(Map<String, dynamic> json) => UserTableData(
        reportId: json['report_id'] as String? ?? '',
        weekLabel: json['week_label'] as String?,
        periodStart: json['period_start'] as String?,
        periodEnd: json['period_end'] as String?,
        fileName: json['file_name'] as String? ?? '',
        status: json['status'] as String? ?? '',
        carryForwardFileName: json['carry_forward_file_name'] as String?,
        masterImported: json['master_imported'] as bool? ?? true,
        ledgerReviewCount: (json['ledger_review_count'] as num?)?.toInt() ?? 0,
        columns: (json['columns'] as List<dynamic>? ?? [])
            .map((e) => UserTableColumnInfo.fromJson(e as Map<String, dynamic>))
            .toList(),
        rows: (json['rows'] as List<dynamic>? ?? [])
            .map((e) => UserTableRow.fromJson(e as Map<String, dynamic>))
            .toList(),
        approvalRuleApplies: json['approval_rule_applies'] as bool? ?? false,
        selectedUserIds: (json['selected_user_ids'] as List<dynamic>? ?? [])
            .map((e) => e as String)
            .toList(),
      );

  /// The column info for [key] (e.g. to explain why a column is blank).
  UserTableColumnInfo? column(String key) {
    for (final c in columns) {
      if (c.key == key) return c;
    }
    return null;
  }
}

/// Sums over a set of rows. A missing value is not counted (and never counted as 0).
class UserTableTotals {
  final int users;
  final double surplus;
  final int surplusCount;
  final double weeklyPl;
  final int weeklyPlCount;
  final double transferred;
  final int transferredCount;
  final double defaultBonus;
  final int defaultBonusCount;
  final double actualBonus;
  final int actualBonusCount;

  const UserTableTotals({
    required this.users,
    required this.surplus,
    required this.surplusCount,
    required this.weeklyPl,
    required this.weeklyPlCount,
    required this.transferred,
    required this.transferredCount,
    this.defaultBonus = 0,
    this.defaultBonusCount = 0,
    this.actualBonus = 0,
    this.actualBonusCount = 0,
  });

  factory UserTableTotals.of(Iterable<UserTableRow> rows) {
    var users = 0, surplusN = 0, plN = 0, sentN = 0, defaultN = 0, actualN = 0;
    var surplus = 0.0, pl = 0.0, sent = 0.0, defaults = 0.0, actual = 0.0;
    for (final r in rows) {
      users++;
      if (r.surplusBonus != null) {
        surplus += r.surplusBonus!;
        surplusN++;
      }
      if (r.weeklyPl != null) {
        pl += r.weeklyPl!;
        plN++;
      }
      if (r.transferredBonus != null) {
        sent += r.transferredBonus!;
        sentN++;
      }
      if (r.defaultBonus != null) {
        defaults += r.defaultBonus!;
        defaultN++;
      }
      if (r.actualBonus != null) {
        actual += r.actualBonus!;
        actualN++;
      }
    }
    // Rounded to 2 dp so repeated float additions never show 0.30000000000000004.
    double two(double v) => (v * 100).roundToDouble() / 100;
    return UserTableTotals(
      users: users,
      surplus: two(surplus),
      surplusCount: surplusN,
      weeklyPl: two(pl),
      weeklyPlCount: plN,
      transferred: two(sent),
      transferredCount: sentN,
      defaultBonus: two(defaults),
      defaultBonusCount: defaultN,
      actualBonus: two(actual),
      actualBonusCount: actualN,
    );
  }
}

enum UserSort { username, surplus, weeklyPl, transferred }

enum SurplusFilter {
  all('Any surplus'),
  hasValue('Above 0'),
  zero('Exactly 0'),
  missing('No value');

  final String label;
  const SurplusFilter(this.label);
}

enum PlFilter {
  all('Any P/L'),
  win('Win'),
  loss('Loss'),
  even('No change'),
  missing('No value');

  final String label;
  const PlFilter(this.label);
}

enum TransferFilter {
  all('Any transfer'),
  recorded('Recorded'),
  notRecorded('Not recorded');

  final String label;
  const TransferFilter(this.label);
}

/// Search / sort / filter / pagination / selection of the table. Pure (no Flutter), so it is unit-tested.
class UserTableView {
  static const pageSizes = [25, 50, 100];

  final List<UserTableRow> all;
  String query = '';
  UserSort sort = UserSort.username;
  bool ascending = true;
  SurplusFilter surplusFilter = SurplusFilter.all;
  PlFilter plFilter = PlFilter.all;
  TransferFilter transferFilter = TransferFilter.all;
  bool selectedOnly = false;
  int pageSize = 25;
  int page = 0;
  final Set<String> selected = {};

  /// [initialSelected] = the saved selection; ids of users that are not in [all] are dropped.
  UserTableView(this.all, {Iterable<String> initialSelected = const []}) {
    final known = {for (final r in all) r.userId};
    selected.addAll(initialSelected.where(known.contains));
  }

  /// A fresh view over newly loaded rows that keeps this view's search, sort, filters and page size, and
  /// takes the saved selection from the server. A refresh therefore never resets what the admin set up.
  UserTableView reloaded(List<UserTableRow> rows, Iterable<String> savedSelection) =>
      UserTableView(rows, initialSelected: savedSelection)
        ..query = query
        ..sort = sort
        ..ascending = ascending
        ..surplusFilter = surplusFilter
        ..plFilter = plFilter
        ..transferFilter = transferFilter
        ..selectedOnly = selectedOnly
        ..pageSize = pageSize
        ..page = page;

  bool get filtersActive =>
      query.trim().isNotEmpty ||
      surplusFilter != SurplusFilter.all ||
      plFilter != PlFilter.all ||
      transferFilter != TransferFilter.all ||
      selectedOnly;

  bool _matches(UserTableRow r) {
    final q = query.trim().toLowerCase();
    if (q.isNotEmpty &&
        !r.username.toLowerCase().contains(q) &&
        !(r.clientId ?? '').toLowerCase().contains(q)) {
      return false;
    }
    final s = r.surplusBonus;
    switch (surplusFilter) {
      case SurplusFilter.all:
        break;
      case SurplusFilter.hasValue:
        if (s == null || s <= 0) return false;
      case SurplusFilter.zero:
        if (s != 0) return false;
      case SurplusFilter.missing:
        if (s != null) return false;
    }
    final p = r.weeklyPl;
    switch (plFilter) {
      case PlFilter.all:
        break;
      case PlFilter.win:
        if (p == null || p <= 0) return false;
      case PlFilter.loss:
        if (p == null || p >= 0) return false;
      case PlFilter.even:
        if (p != 0) return false;
      case PlFilter.missing:
        if (p != null) return false;
    }
    final t = r.transferredBonus;
    switch (transferFilter) {
      case TransferFilter.all:
        break;
      case TransferFilter.recorded:
        if (t == null) return false;
      case TransferFilter.notRecorded:
        if (t != null) return false;
    }
    if (selectedOnly && !selected.contains(r.userId)) return false;
    return true;
  }

  double? _value(UserTableRow r) => switch (sort) {
        UserSort.surplus => r.surplusBonus,
        UserSort.weeklyPl => r.weeklyPl,
        UserSort.transferred => r.transferredBonus,
        UserSort.username => null,
      };

  /// Every row that passes search + filters, in the chosen order. Missing values always sort last.
  List<UserTableRow> get filtered {
    final rows = all.where(_matches).toList();
    int byName(UserTableRow a, UserTableRow b) {
      final c = a.username.toLowerCase().compareTo(b.username.toLowerCase());
      return c != 0 ? c : a.userId.compareTo(b.userId);
    }

    if (sort == UserSort.username) {
      rows.sort((a, b) => ascending ? byName(a, b) : byName(b, a));
    } else {
      rows.sort((a, b) {
        final x = _value(a), y = _value(b);
        if (x == null && y == null) return byName(a, b);
        if (x == null) return 1;
        if (y == null) return -1;
        final c = ascending ? x.compareTo(y) : y.compareTo(x);
        return c != 0 ? c : byName(a, b);
      });
    }
    return rows;
  }

  int get pageCount {
    final n = filtered.length;
    return n == 0 ? 1 : (n + pageSize - 1) ~/ pageSize;
  }

  /// The rows of the current page (the page is clamped if filters shrank the list).
  List<UserTableRow> get pageRows {
    final rows = filtered;
    final last = pageCount - 1;
    if (page > last) page = last;
    if (page < 0) page = 0;
    final start = page * pageSize;
    return rows.sublist(start, (start + pageSize).clamp(0, rows.length));
  }

  void toggleSort(UserSort column) {
    if (sort == column) {
      ascending = !ascending;
    } else {
      sort = column;
      ascending = true;
    }
    page = 0;
  }

  void resetPage() => page = 0;

  void toggle(String userId) {
    if (!selected.remove(userId)) selected.add(userId);
  }

  /// True / false / null (some) for the "select page" checkbox.
  bool? get pageSelection {
    final rows = pageRows;
    if (rows.isEmpty) return false;
    final n = rows.where((r) => selected.contains(r.userId)).length;
    return n == 0 ? false : (n == rows.length ? true : null);
  }

  /// Ticks / unticks every row of the current page; returns the ids whose state changed.
  List<String> setPageSelected(bool on) => _set(pageRows.map((r) => r.userId), on);

  /// Ticks every row that passes search + filters (all pages). Rows hidden by a filter keep their state.
  /// Returns the ids that were newly ticked.
  List<String> selectAllFiltered() => _set(filtered.map((r) => r.userId), true);

  /// Deselect all: unticks every selected user of the report (also those hidden by a filter). Returns them.
  List<String> clearSelection() {
    final removed = selected.toList();
    selected.clear();
    if (selectedOnly) selectedOnly = false;
    return removed;
  }

  /// Applies [on] to [ids]; returns the ids that actually changed.
  List<String> _set(Iterable<String> ids, bool on) {
    final changed = [for (final id in ids) if (selected.contains(id) != on) id];
    on ? selected.addAll(changed) : selected.removeAll(changed);
    return changed;
  }

  UserTableTotals get totalsAll => UserTableTotals.of(all);
  UserTableTotals get totalsFiltered => UserTableTotals.of(filtered);
  UserTableTotals get totalsSelected =>
      UserTableTotals.of(all.where((r) => selected.contains(r.userId)));
}
