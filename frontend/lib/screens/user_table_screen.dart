import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/file_download.dart';
import '../core/formatters.dart';
import '../models/carry_forward.dart' show CarryForwardDisplay;
import '../models/user_table.dart';
import '../repositories/report_repository.dart';
import '../widgets/carry_forward_widgets.dart';
import '../widgets/error_view.dart';
import '../widgets/figures.dart';
import '../widgets/loading_view.dart';
import '../widgets/ui_kit.dart';

/// The users of ONE weekly report, laid out as in RM REPORT.pdf: Username, Client Activity, Surplus Bonus,
/// Weekly P/L, Actual Bonus, Default Bonus, Checkbox, Transferred Bonus.
///
/// Read-only. Values come from the report's own results, its linked SURPLUS PDF and the coins recorded as
/// transferred; the columns the app has no definition for stay blank (with a note) instead of being guessed.
class UserTableScreen extends StatefulWidget {
  final String reportId;

  const UserTableScreen({super.key, required this.reportId});

  @override
  State<UserTableScreen> createState() => _UserTableScreenState();
}

class _UserTableScreenState extends State<UserTableScreen> {
  UserTableData? _data;
  UserTableView? _view;
  bool _loading = true;
  String? _error;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data =
          await context.read<ReportRepository>().getUserTable(widget.reportId);
      if (!mounted) return;
      setState(() {
        _data = data;
        _view = UserTableView(data.rows);
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.userMessage;
        _loading = false;
      });
    }
  }

  void _change(VoidCallback fn) => setState(fn);

  Future<void> _export() {
    final d = _data!;
    final dates = d.periodStart != null && d.periodEnd != null
        ? '-${d.periodStart}_${d.periodEnd}'
        : '';
    return downloadAndSave(
      context,
      apiPath: '/reports/${widget.reportId}/user-table.csv',
      fileName: 'user-table$dates.csv',
      allowedExtension: 'csv',
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    return Scaffold(
      appBar: AppBar(title: const Text('User Table')),
      body: _loading
          ? const LoadingView(message: 'Loading users…')
          : _error != null || data == null
              ? ErrorView(
                  message: _error ?? 'Could not load the table.',
                  onRetry: _load)
              : _content(data, _view!),
    );
  }

  Widget _content(UserTableData data, UserTableView view) {
    final rows = view.pageRows; // also clamps the page
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(AppSpacing.md),
        children: [
          _header(data),
          const SizedBox(height: AppSpacing.md),
          _totals(view),
          const SizedBox(height: AppSpacing.md),
          _toolbar(data, view),
          const SizedBox(height: AppSpacing.sm),
          _selectionBar(view),
          AppCard(
            padding: EdgeInsets.zero,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: _table(data, view, rows),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          _pager(view),
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }

  // --- header -----------------------------------------------------------------------------------------

  Widget _header(UserTableData d) {
    final small = Theme.of(context).textTheme.bodySmall;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            d.weekLabel ?? 'Report',
            key: const Key('user-table-week'),
            style: Theme.of(context)
                .textTheme
                .titleLarge
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text('Weekly report: ${d.fileName.isEmpty ? '—' : d.fileName}',
              style: small),
          Text(
            d.carryForwardFileName == null
                ? 'Surplus PDF: not uploaded for this week'
                : 'Surplus PDF: ${d.carryForwardFileName}',
            style: small?.copyWith(
                color: d.carryForwardFileName == null
                    ? AppTheme.textMuted
                    : kCarryForwardColor),
          ),
        ],
      ),
    );
  }

  // --- totals ----------------------------------------------------------------------------------------

  Widget _totals(UserTableView view) {
    final lines = <(String, UserTableTotals)>[
      ('All users in this week', view.totalsAll),
      if (view.filtersActive)
        ('Matching search / filters', view.totalsFiltered),
      if (view.selected.isNotEmpty) ('Selected', view.totalsSelected),
    ];
    Widget cell(String text,
            {bool bold = false,
            Color? color,
            Alignment align = Alignment.centerRight}) =>
        Align(
          alignment: align,
          child: Text(text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
                  color: color)),
        );
    return AppCard(
      key: const Key('user-table-totals'),
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md, vertical: AppSpacing.sm + 2),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 560),
          child: Table(
            columnWidths: const {
              0: FlexColumnWidth(2.4),
              1: FlexColumnWidth(0.9)
            },
            defaultColumnWidth: const FlexColumnWidth(1.6),
            children: [
              TableRow(children: [
                for (final (i, h) in [
                  'Totals',
                  'Users',
                  'Surplus Bonus',
                  'Weekly P/L',
                  'Transferred Bonus'
                ].indexed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: cell(h.toUpperCase(),
                        color: AppTheme.textMuted,
                        align: i == 0
                            ? Alignment.centerLeft
                            : Alignment.centerRight),
                  ),
              ]),
              for (final (label, t) in lines)
                TableRow(
                  key: ValueKey('totals-$label'),
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child:
                          cell(label, bold: true, align: Alignment.centerLeft),
                    ),
                    cell('${t.users}'),
                    cell(
                        t.surplusCount == 0
                            ? '—'
                            : Formatters.rupees(t.surplus),
                        color: kCarryForwardColor,
                        bold: true),
                    cell(
                        t.weeklyPlCount == 0
                            ? '—'
                            : Formatters.signed(t.weeklyPl),
                        color: t.weeklyPlCount == 0
                            ? null
                            : Figure.signColor(t.weeklyPl),
                        bold: true),
                    cell(
                        t.transferredCount == 0
                            ? '—'
                            : Formatters.points(t.transferred),
                        color: t.transferredCount == 0 ? null : AppTheme.blue,
                        bold: true),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  // --- search + filters + export --------------------------------------------------------------------------

  Widget _toolbar(UserTableData data, UserTableView view) {
    Widget dropdown<T extends Enum>(Key key, String label, T value,
        List<T> values, String Function(T) text, void Function(T) onChanged) {
      return SizedBox(
        width: 170,
        child: DropdownButtonFormField<T>(
          key: key,
          initialValue: value,
          isExpanded: true,
          decoration: InputDecoration(labelText: label, isDense: true),
          items: [
            for (final v in values)
              DropdownMenuItem(
                  value: v,
                  child: Text(text(v), overflow: TextOverflow.ellipsis))
          ],
          onChanged: (v) {
            if (v != null) _change(() => onChanged(v));
          },
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Expanded(
            child: TextField(
              key: const Key('user-table-search'),
              controller: _search,
              decoration: InputDecoration(
                hintText: 'Search username / client ID',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: view.query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _search.clear();
                          _change(() {
                            view.query = '';
                            view.resetPage();
                          });
                        },
                      ),
              ),
              onChanged: (v) => _change(() {
                view.query = v;
                view.resetPage();
              }),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Tooltip(
            message:
                'Exports the whole week (${data.rows.length} users) as CSV',
            child: OutlinedButton.icon(
              key: const Key('user-table-export'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
              onPressed: data.rows.isEmpty ? null : _export,
              icon: const Icon(Icons.download_outlined, size: 20),
              label: const Text('CSV'),
            ),
          ),
        ]),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            dropdown<SurplusFilter>(
                const Key('filter-surplus'),
                'Surplus Bonus',
                view.surplusFilter,
                SurplusFilter.values,
                (v) => v.label, (v) {
              view.surplusFilter = v;
              view.resetPage();
            }),
            dropdown<PlFilter>(const Key('filter-pl'), 'Weekly P/L',
                view.plFilter, PlFilter.values, (v) => v.label, (v) {
              view.plFilter = v;
              view.resetPage();
            }),
            dropdown<TransferFilter>(
                const Key('filter-transfer'),
                'Transferred',
                view.transferFilter,
                TransferFilter.values,
                (v) => v.label, (v) {
              view.transferFilter = v;
              view.resetPage();
            }),
            FilterChip(
              key: const Key('filter-selected'),
              label: const Text('Selected only'),
              selected: view.selectedOnly,
              onSelected: (v) => _change(() {
                view.selectedOnly = v;
                view.resetPage();
              }),
            ),
            if (view.filtersActive)
              TextButton.icon(
                key: const Key('filters-clear'),
                onPressed: () {
                  _search.clear();
                  _change(() {
                    view.query = '';
                    view.surplusFilter = SurplusFilter.all;
                    view.plFilter = PlFilter.all;
                    view.transferFilter = TransferFilter.all;
                    view.selectedOnly = false;
                    view.resetPage();
                  });
                },
                icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                label: const Text('Clear filters'),
              ),
          ],
        ),
      ],
    );
  }

  Widget _selectionBar(UserTableView view) {
    final n = view.selected.length;
    final matching = view.filtered.length;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Wrap(
        spacing: AppSpacing.sm,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            n == 0
                ? '$matching of ${view.all.length} users'
                : '$n selected  •  $matching of ${view.all.length} users shown',
            key: const Key('user-table-count'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (matching > 0)
            TextButton(
              key: const Key('select-all-filtered'),
              onPressed: () => _change(view.selectAllFiltered),
              child: Text(view.filtersActive
                  ? 'Select all $matching shown'
                  : 'Select all $matching'),
            ),
          if (n > 0)
            TextButton(
              key: const Key('clear-selection'),
              onPressed: () => _change(view.clearSelection),
              child: const Text('Clear selection'),
            ),
        ],
      ),
    );
  }

  // --- the table ------------------------------------------------------------------------------------------

  // The RM REPORT order. The widths add up to the minimum table width; wider screens stretch the columns.
  static const _keys = [
    'username',
    'client_activity',
    'surplus_bonus',
    'weekly_pl',
    'actual_bonus',
    'default_bonus',
    'checkbox',
    'transferred_bonus',
  ];
  static const _widths = [
    200.0,
    130.0,
    140.0,
    130.0,
    120.0,
    120.0,
    90.0,
    150.0
  ];
  static const _numeric = {'surplus_bonus', 'weekly_pl', 'transferred_bonus'};
  static const _sortFor = {
    'username': UserSort.username,
    'surplus_bonus': UserSort.surplus,
    'weekly_pl': UserSort.weeklyPl,
    'transferred_bonus': UserSort.transferred,
  };

  Widget _table(
      UserTableData data, UserTableView view, List<UserTableRow> rows) {
    final base = _widths.fold<double>(0, (s, w) => s + w);
    return LayoutBuilder(builder: (context, constraints) {
      final scale =
          constraints.maxWidth > base ? constraints.maxWidth / base : 1.0;
      final widths = [for (final w in _widths) w * scale];
      final total = base * scale;
      return SingleChildScrollView(
        key: const Key('user-table-scroll'),
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: total,
          child: Column(
            children: [
              _headerRow(data, view, widths),
              if (rows.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: Text(
                    view.all.isEmpty
                        ? 'This report has no users.'
                        : 'No users match the search and filters.',
                    key: const Key('user-table-empty'),
                    style: const TextStyle(color: AppTheme.textMuted),
                  ),
                )
              else
                for (final (i, r) in rows.indexed) _dataRow(view, r, i, widths),
            ],
          ),
        ),
      );
    });
  }

  Widget _headerRow(
      UserTableData data, UserTableView view, List<double> widths) {
    return Container(
      height: 52,
      decoration: BoxDecoration(
        color: AppTheme.surfaceMuted,
        border: Border(
            bottom: BorderSide(color: AppTheme.navy.withValues(alpha: 0.12))),
      ),
      child: Row(children: [
        for (var i = 0; i < _keys.length; i++)
          SizedBox(width: widths[i], child: _headerCell(data, view, _keys[i])),
      ]),
    );
  }

  Widget _headerCell(UserTableData data, UserTableView view, String key) {
    final info = data.column(key);
    final label = info?.label ?? key;
    final numeric = _numeric.contains(key);
    if (key == 'checkbox') {
      return Center(
        child: Tooltip(
          message: 'Select / clear every user on this page',
          child: Checkbox(
            key: const Key('select-page'),
            tristate: true,
            value: view.pageSelection,
            onChanged: view.pageRows.isEmpty
                ? null
                : (_) => _change(
                    () => view.setPageSelected(view.pageSelection != true)),
          ),
        ),
      );
    }
    final sort = _sortFor[key];
    final unavailable = info != null && !info.available;
    final active = sort != null && view.sort == sort;
    final text = Text(
      label.toUpperCase(),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: numeric ? TextAlign.right : TextAlign.left,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.4,
        color: active ? AppTheme.blue : AppTheme.textMuted,
      ),
    );
    final content = Row(
      mainAxisAlignment:
          numeric ? MainAxisAlignment.end : MainAxisAlignment.start,
      children: [
        Flexible(child: text),
        if (active)
          Icon(view.ascending ? Icons.arrow_upward : Icons.arrow_downward,
              size: 14, color: AppTheme.blue),
        if (unavailable)
          const Padding(
            padding: EdgeInsets.only(left: 4),
            child:
                Icon(Icons.info_outline, size: 14, color: AppTheme.textMuted),
          ),
      ],
    );
    final padded = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12), child: content);
    if (unavailable) {
      return Tooltip(message: info.source ?? 'Not defined yet', child: padded);
    }
    if (sort == null) return padded;
    return InkWell(
      key: Key('sort-$key'),
      onTap: () => _change(() => view.toggleSort(sort)),
      child: padded,
    );
  }

  Widget _dataRow(
      UserTableView view, UserTableRow r, int index, List<double> widths) {
    final isSelected = view.selected.contains(r.userId);
    const muted = TextStyle(color: AppTheme.textMuted);
    final surplus = CarryForwardDisplay.from(
        amount: r.surplusBonus,
        status: r.surplusStatus,
        money: Formatters.rupees);

    Widget cell(int i, Widget child, {bool right = false}) => SizedBox(
          width: widths[i],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Align(
                alignment: right ? Alignment.centerRight : Alignment.centerLeft,
                child: child),
          ),
        );

    return InkWell(
      key: Key('user-row-${r.userId}'),
      onTap: () => _change(() => view.toggle(r.userId)),
      child: Container(
        height: 56,
        decoration: BoxDecoration(
          color: isSelected
              ? AppTheme.blue.withValues(alpha: 0.07)
              : (index.isOdd
                  ? AppTheme.surfaceMuted.withValues(alpha: 0.45)
                  : null),
          border: Border(
              bottom: BorderSide(color: AppTheme.navy.withValues(alpha: 0.07))),
        ),
        child: Row(children: [
          cell(
            0,
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(r.username,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                if (r.clientId != null && r.clientId!.isNotEmpty)
                  Text('Client ID ${r.clientId}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 11, color: AppTheme.textMuted)),
              ],
            ),
          ),
          cell(
              1,
              const Text('—',
                  style: muted)), // Client Activity: not defined in the app
          cell(
            2,
            Tooltip(
              message: surplus.note ?? 'Carry Forward Bonus (SURPLUS PDF)',
              child: Text(
                surplus.value,
                key: Key('surplus-${r.userId}'),
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: surplus.hasAmount
                      ? kCarryForwardColor
                      : AppTheme.textMuted,
                ),
              ),
            ),
            right: true,
          ),
          cell(
              3,
              r.weeklyPl == null
                  ? const Text('—', style: muted)
                  : Figure.signed(r.weeklyPl),
              right: true),
          cell(
              4,
              const Text('—',
                  style: muted)), // Actual Bonus: not defined in the app
          cell(
              5,
              const Text('—',
                  style: muted)), // Default Bonus: not defined in the app
          cell(
            6,
            Checkbox(
              key: Key('check-${r.userId}'),
              value: isSelected,
              onChanged: (_) => _change(() => view.toggle(r.userId)),
            ),
          ),
          cell(
            7,
            r.transferredBonus == null
                ? const Tooltip(
                    message: 'Not recorded', child: Text('—', style: muted))
                : Text(Formatters.points(r.transferredBonus!),
                    style: const TextStyle(
                        fontWeight: FontWeight.w600, color: AppTheme.blue)),
            right: true,
          ),
        ]),
      ),
    );
  }

  // --- pagination --------------------------------------------------------------------------------------

  Widget _pager(UserTableView view) {
    final total = view.filtered.length;
    final from = total == 0 ? 0 : view.page * view.pageSize + 1;
    final to = (view.page * view.pageSize + view.pageSize).clamp(0, total);
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.xs,
      children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          const Text('Rows per page  ',
              style: TextStyle(fontSize: 13, color: AppTheme.textMuted)),
          DropdownButton<int>(
            key: const Key('page-size'),
            value: view.pageSize,
            underline: const SizedBox.shrink(),
            items: [
              for (final n in UserTableView.pageSizes)
                DropdownMenuItem(value: n, child: Text('$n'))
            ],
            onChanged: (n) {
              if (n != null) {
                _change(() {
                  view.pageSize = n;
                  view.resetPage();
                });
              }
            },
          ),
        ]),
        Row(mainAxisSize: MainAxisSize.min, children: [
          Text('$from–$to of $total',
              key: const Key('page-range'),
              style: const TextStyle(fontSize: 13)),
          IconButton(
            key: const Key('page-prev'),
            tooltip: 'Previous page',
            onPressed: view.page > 0 ? () => _change(() => view.page--) : null,
            icon: const Icon(Icons.chevron_left),
          ),
          IconButton(
            key: const Key('page-next'),
            tooltip: 'Next page',
            onPressed: view.page < view.pageCount - 1
                ? () => _change(() => view.page++)
                : null,
            icon: const Icon(Icons.chevron_right),
          ),
        ]),
      ],
    );
  }
}
