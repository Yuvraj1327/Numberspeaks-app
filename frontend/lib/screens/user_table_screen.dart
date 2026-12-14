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

  /// Saves of the checkbox selection run one after another (in the order the admin made them).
  Future<void> _saveQueue = Future<void>.value();
  int _saving = 0;

  /// Cards whose extra RM REPORT columns are open (phone layout).
  final Set<String> _expanded = {};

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
      final repo = context.read<ReportRepository>();
      await _saveQueue; // never read the saved selection while a tick of ours is still on its way
      final data = await repo.getUserTable(widget.reportId);
      if (!mounted) return;
      setState(() {
        _data = data;
        // The ticks always come from the server (they survive leaving the screen, a restart and a new login);
        // the admin's search / sort / filters survive a refresh.
        _view = _view?.reloaded(data.rows, data.selectedUserIds) ??
            UserTableView(data.rows, initialSelected: data.selectedUserIds);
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

  /// Ticks / unticks on screen at once, then saves it (so a change is never lost by leaving the screen).
  /// [mutate] changes the view and returns the ids it changed. If the save fails the change is undone and
  /// the admin is told, so the screen never shows a tick that is not stored.
  void _select(List<String> Function(UserTableView v) mutate, {required bool on}) {
    final view = _view!;
    late List<String> ids;
    setState(() {
      ids = mutate(view);
      if (ids.isNotEmpty) _saving++;
    });
    if (ids.isEmpty) return;
    _persist(ids, on: on, clearAll: false);
  }

  void _toggle(String userId) {
    final on = !_view!.selected.contains(userId);
    _select((v) {
      v.toggle(userId);
      return [userId];
    }, on: on);
  }

  /// Deselect all: unticks every user of THIS report (also those a filter is hiding).
  void _deselectAll() {
    late List<String> ids;
    setState(() {
      ids = _view!.clearSelection();
      if (ids.isNotEmpty) _saving++;
    });
    if (ids.isEmpty) return;
    _persist(ids, on: false, clearAll: true);
  }

  void _persist(List<String> ids, {required bool on, required bool clearAll}) {
    final repo = context.read<ReportRepository>();
    final reportId = widget.reportId;
    _saveQueue = _saveQueue.then((_) async {
      try {
        if (clearAll) {
          await repo.clearUserTableSelection(reportId);
        } else {
          await repo.setUserTableSelection(reportId, ids, selected: on);
        }
        if (mounted) setState(() => _saving--);
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _saving--;
          final v = _view;
          if (v != null) {
            // undo exactly what this save would have stored
            on ? v.selected.removeAll(ids) : v.selected.addAll(ids);
          }
        });
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
            content: Text(
              'Could not save the selection (${e is ApiException ? e.userMessage : 'no connection'}). Please try again.',
            ),
          ));
      }
    });
  }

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

  /// At least this wide, the RM REPORT table (8 columns) fits without sideways scrolling. Narrower
  /// screens (every phone, small tablets) get one card per user instead, so nothing is ever cut off.
  static const _tableMinWidth = 1000.0;

  @override
  Widget build(BuildContext context) {
    final data = _data;
    return Scaffold(
      appBar: AppBar(title: const Text('User Table')),
      body: _loading
          ? const LoadingView(message: 'Loading users…')
          : _error != null || data == null
              ? ErrorView(message: _error ?? 'Could not load the table.', onRetry: _load)
              : LayoutBuilder(
                  builder: (context, constraints) =>
                      _content(data, _view!, wide: constraints.maxWidth >= _tableMinWidth),
                ),
    );
  }

  Widget _content(UserTableData data, UserTableView view, {required bool wide}) {
    final rows = view.pageRows; // also clamps the page
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        // Pull-to-refresh must also work when few rows (a search) make the list shorter than the screen.
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.all(wide ? AppSpacing.md : AppSpacing.sm + 4),
        children: [
          _header(data, wide: wide),
          const SizedBox(height: AppSpacing.sm + 2),
          _totals(view),
          const SizedBox(height: AppSpacing.sm + 2),
          wide ? _toolbarWide(view) : _toolbarCompact(view),
          const SizedBox(height: AppSpacing.xs),
          _selectionBar(view),
          if (wide)
            AppCard(
              padding: EdgeInsets.zero,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(22),
                child: _table(data, view, rows),
              ),
            )
          else
            _cardList(data, view, rows),
          const SizedBox(height: AppSpacing.sm),
          _pager(view),
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }

  // --- header -----------------------------------------------------------------------------------------

  Widget _header(UserTableData d, {required bool wide}) {
    final small = Theme.of(context).textTheme.bodySmall;
    return AppCard(
      padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.sm + 4, AppSpacing.sm + 4, AppSpacing.sm + 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  d.weekLabel ?? 'Report',
                  key: const Key('user-table-week'),
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text('Weekly report: ${d.fileName.isEmpty ? '—' : d.fileName}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: small),
                Text(
                  d.carryForwardFileName == null
                      ? 'Surplus PDF: not uploaded'
                      : 'Surplus PDF: ${d.carryForwardFileName}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: small?.copyWith(color: d.carryForwardFileName == null ? AppTheme.textMuted : kCarryForwardColor),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Tooltip(
            message: 'Exports the whole week (${d.rows.length} users) as CSV',
            child: OutlinedButton.icon(
              key: const Key('user-table-export'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44), padding: const EdgeInsets.symmetric(horizontal: 14)),
              onPressed: d.rows.isEmpty ? null : _export,
              icon: const Icon(Icons.download_outlined, size: 18),
              label: const Text('CSV'),
            ),
          ),
        ],
      ),
    );
  }

  // --- totals ----------------------------------------------------------------------------------------

  /// One block per scope (all / matching the filters / selected): a small title, then four figures that
  /// always fit the screen (a long figure scales down instead of being cut off).
  Widget _totals(UserTableView view) {
    final scopes = <(String, UserTableTotals)>[
      ('All users in this week', view.totalsAll),
      if (view.filtersActive) ('Matching search / filters', view.totalsFiltered),
      if (view.selected.isNotEmpty) ('Selected', view.totalsSelected),
    ];

    Widget stat(String caption, String value, {Color? color}) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(caption, maxLines: 1, style: const TextStyle(fontSize: 11, color: AppTheme.textMuted)),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(value, maxLines: 1, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: color)),
              ),
            ],
          ),
        );

    return AppCard(
      key: const Key('user-table-totals'),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm + 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, (label, t)) in scopes.indexed) ...[
            if (i > 0) const Divider(height: AppSpacing.md),
            Text(label, key: ValueKey('totals-$label'), style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              stat('Users', '${t.users}'),
              stat('Surplus', t.surplusCount == 0 ? '—' : Formatters.rupees(t.surplus), color: kCarryForwardColor),
              stat('Weekly P/L', t.weeklyPlCount == 0 ? '—' : Formatters.signed(t.weeklyPl),
                  color: t.weeklyPlCount == 0 ? null : Figure.signColor(t.weeklyPl)),
              stat('Transferred', t.transferredCount == 0 ? '—' : Formatters.points(t.transferred),
                  color: t.transferredCount == 0 ? null : AppTheme.blue),
            ]),
          ],
        ],
      ),
    );
  }

  // --- search + filters + sort -------------------------------------------------------------------------

  Widget _searchField(UserTableView view) => TextField(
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
      );

  /// The three filter dropdowns and "Selected only", shared by the wide toolbar and the phone sheet.
  /// [apply] runs the change (and refreshes whoever shows these controls).
  List<Widget> _filterControls(UserTableView view, void Function(VoidCallback) apply) {
    Widget dropdown<T extends Enum>(
        Key key, String label, T value, List<T> values, String Function(T) text, void Function(T) onChanged) {
      return DropdownButtonFormField<T>(
        key: key,
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label, isDense: true),
        items: [for (final v in values) DropdownMenuItem(value: v, child: Text(text(v), overflow: TextOverflow.ellipsis))],
        onChanged: (v) {
          if (v != null) apply(() => onChanged(v));
        },
      );
    }

    return [
      dropdown<SurplusFilter>(const Key('filter-surplus'), 'Surplus Bonus', view.surplusFilter, SurplusFilter.values,
          (v) => v.label, (v) {
        view.surplusFilter = v;
        view.resetPage();
      }),
      dropdown<PlFilter>(const Key('filter-pl'), 'Weekly P/L', view.plFilter, PlFilter.values, (v) => v.label, (v) {
        view.plFilter = v;
        view.resetPage();
      }),
      dropdown<TransferFilter>(
          const Key('filter-transfer'), 'Transferred', view.transferFilter, TransferFilter.values, (v) => v.label, (v) {
        view.transferFilter = v;
        view.resetPage();
      }),
      Align(
        alignment: Alignment.centerLeft,
        child: FilterChip(
          key: const Key('filter-selected'),
          label: const Text('Selected only'),
          selected: view.selectedOnly,
          onSelected: (v) => apply(() {
            view.selectedOnly = v;
            view.resetPage();
          }),
        ),
      ),
    ];
  }

  void _clearFilters(UserTableView view) {
    _search.clear();
    view
      ..query = ''
      ..surplusFilter = SurplusFilter.all
      ..plFilter = PlFilter.all
      ..transferFilter = TransferFilter.all
      ..selectedOnly = false
      ..resetPage();
  }

  /// Desktop: search on one line, the filters inline underneath.
  Widget _toolbarWide(UserTableView view) {
    final controls = _filterControls(view, _change);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _searchField(view),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final c in controls.take(3)) SizedBox(width: 190, child: c),
            controls.last,
            if (view.filtersActive)
              TextButton.icon(
                key: const Key('filters-clear'),
                onPressed: () => _change(() => _clearFilters(view)),
                icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                label: const Text('Clear filters'),
              ),
          ],
        ),
      ],
    );
  }

  int _activeFilters(UserTableView v) =>
      (v.surplusFilter != SurplusFilter.all ? 1 : 0) +
      (v.plFilter != PlFilter.all ? 1 : 0) +
      (v.transferFilter != TransferFilter.all ? 1 : 0) +
      (v.selectedOnly ? 1 : 0);

  /// Phone: search plus two icon buttons (sort, filters). The filters live in a bottom sheet, so they take
  /// no room on the page.
  Widget _toolbarCompact(UserTableView view) {
    final active = _activeFilters(view);
    return Row(children: [
      Expanded(child: _searchField(view)),
      const SizedBox(width: AppSpacing.xs),
      PopupMenuButton<UserSort>(
        key: const Key('sort-menu'),
        tooltip: 'Sort',
        icon: const Icon(Icons.swap_vert),
        onSelected: (c) => _change(() => view.toggleSort(c)),
        itemBuilder: (_) => [
          for (final (c, label) in const [
            (UserSort.username, 'Username'),
            (UserSort.surplus, 'Surplus Bonus'),
            (UserSort.weeklyPl, 'Weekly P/L'),
            (UserSort.transferred, 'Transferred Bonus'),
          ])
            PopupMenuItem(
              key: Key('sort-menu-${c.name}'),
              value: c,
              child: Row(children: [
                Expanded(child: Text(label)),
                if (view.sort == c) Icon(view.ascending ? Icons.arrow_upward : Icons.arrow_downward, size: 16, color: AppTheme.blue),
              ]),
            ),
        ],
      ),
      Badge(
        isLabelVisible: active > 0,
        label: Text('$active'),
        child: IconButton(
          key: const Key('filters-button'),
          tooltip: 'Filters',
          icon: const Icon(Icons.tune),
          onPressed: () => _openFilterSheet(view),
        ),
      ),
    ]);
  }

  Future<void> _openFilterSheet(UserTableView view) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheet) {
          void apply(VoidCallback fn) {
            _change(fn); // the list behind the sheet updates as you change a filter
            setSheet(() {});
          }

          final controls = _filterControls(view, apply);
          return Padding(
            padding: EdgeInsets.fromLTRB(
                AppSpacing.md, 0, AppSpacing.md, AppSpacing.md + MediaQuery.of(sheetContext).viewInsets.bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  const Expanded(child: Text('Filters', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
                  TextButton(
                    key: const Key('filters-clear'),
                    onPressed: view.filtersActive ? () => apply(() => _clearFilters(view)) : null,
                    child: const Text('Clear all'),
                  ),
                ]),
                const SizedBox(height: AppSpacing.sm),
                for (final c in controls.take(3)) ...[c, const SizedBox(height: AppSpacing.sm + 2)],
                controls.last,
                const SizedBox(height: AppSpacing.sm),
                FilledButton(
                  key: const Key('filters-done'),
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  child: Text('Show ${view.filtered.length} users'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // --- phone: one card per user ---------------------------------------------------------------------------

  Widget _cardList(UserTableData data, UserTableView view, List<UserTableRow> rows) {
    if (rows.isEmpty) {
      return AppCard(
        child: Text(
          view.all.isEmpty ? 'This report has no users.' : 'No users match the search and filters.',
          key: const Key('user-table-empty'),
          style: const TextStyle(color: AppTheme.textMuted),
        ),
      );
    }
    final missing = [for (final c in data.columns) if (!c.available) c.label];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final r in rows) _userCard(view, r),
        if (missing.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.info_outline, size: 14, color: AppTheme.textMuted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${missing.join(', ')}: not defined in the app yet (blank in each card\'s details).',
                  key: const Key('user-table-missing-columns'),
                  style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                ),
              ),
            ]),
          ),
      ],
    );
  }

  Widget _userCard(UserTableView view, UserTableRow r) {
    final isSelected = view.selected.contains(r.userId);
    final open = _expanded.contains(r.userId);
    final surplus = CarryForwardDisplay.from(amount: r.surplusBonus, status: r.surplusStatus, money: Formatters.rupees);
    const muted = TextStyle(color: AppTheme.textMuted, fontWeight: FontWeight.w600);

    Widget stat(String caption, Widget value) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(caption, maxLines: 1, style: const TextStyle(fontSize: 11, color: AppTheme.textMuted)),
              const SizedBox(height: 2),
              FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: value),
            ],
          ),
        );

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Material(
        color: isSelected ? AppTheme.blue.withValues(alpha: 0.07) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          key: Key('user-row-${r.userId}'),
          borderRadius: BorderRadius.circular(16),
          onTap: () => _toggle(r.userId),
          child: Container(
            padding: const EdgeInsets.fromLTRB(4, 8, AppSpacing.sm + 4, AppSpacing.sm + 4),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: isSelected ? AppTheme.blue.withValues(alpha: 0.35) : AppTheme.navy.withValues(alpha: 0.08)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Checkbox(
                    key: Key('check-${r.userId}'),
                    value: isSelected,
                    visualDensity: VisualDensity.compact,
                    onChanged: (_) => _toggle(r.userId),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(r.username,
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600)),
                        if (r.clientId != null && r.clientId!.isNotEmpty)
                          Text('Client ID ${r.clientId}',
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted)),
                      ],
                    ),
                  ),
                  IconButton(
                    key: Key('expand-${r.userId}'),
                    tooltip: open ? 'Hide details' : 'All RM Report columns',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(open ? Icons.expand_less : Icons.expand_more, color: AppTheme.textMuted),
                    onPressed: () => _change(() => open ? _expanded.remove(r.userId) : _expanded.add(r.userId)),
                  ),
                ]),
                Padding(
                  padding: const EdgeInsets.only(left: AppSpacing.sm + 4, top: 2),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    stat(
                      'Surplus',
                      Tooltip(
                        message: surplus.note ?? 'Carry Forward Bonus (SURPLUS PDF)',
                        child: Text(
                          surplus.value,
                          key: Key('surplus-${r.userId}'),
                          style: TextStyle(fontWeight: FontWeight.w600, color: surplus.hasAmount ? kCarryForwardColor : AppTheme.textMuted),
                        ),
                      ),
                    ),
                    stat('Weekly P/L', r.weeklyPl == null ? const Text('—', style: muted) : Figure.signed(r.weeklyPl)),
                    stat(
                      'Transferred',
                      r.transferredBonus == null
                          ? const Tooltip(message: 'Not recorded', child: Text('—', style: muted))
                          : Text(Formatters.points(r.transferredBonus!),
                              style: const TextStyle(fontWeight: FontWeight.w600, color: AppTheme.blue)),
                    ),
                  ]),
                ),
                if (open) _cardDetails(r),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The rest of the RM REPORT columns for one user (phone). The three the app has no definition for are
  /// shown blank, with the reason, so every column of the report is visible and none is guessed.
  Widget _cardDetails(UserTableRow r) {
    final d = _data!;
    Widget line(String key, String label, Widget value) {
      final info = d.column(key);
      final undefined = info != null && !info.available;
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(children: [
          Expanded(child: Text(label, style: const TextStyle(fontSize: 12.5, color: AppTheme.textMuted))),
          if (undefined)
            Tooltip(
              message: info.source ?? 'Not defined in the app yet',
              child: const Padding(
                padding: EdgeInsets.only(right: 6),
                child: Icon(Icons.info_outline, size: 14, color: AppTheme.textMuted),
              ),
            ),
          value,
        ]),
      );
    }

    const dash = Text('—', style: TextStyle(color: AppTheme.textMuted, fontWeight: FontWeight.w600));
    return Container(
      key: Key('details-${r.userId}'),
      margin: const EdgeInsets.only(left: AppSpacing.sm + 4, top: AppSpacing.sm),
      padding: const EdgeInsets.only(top: 2),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: AppTheme.navy.withValues(alpha: 0.08)))),
      child: Column(children: [
        line('client_activity', 'Client Activity', dash),
        line('actual_bonus', 'Actual Bonus', dash),
        line('default_bonus', 'Default Bonus', dash),
      ]),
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
          if (_saving > 0 || n > 0)
            Row(mainAxisSize: MainAxisSize.min, key: const Key('selection-save-state'), children: [
              Icon(_saving > 0 ? Icons.sync : Icons.cloud_done_outlined, size: 14, color: AppTheme.textMuted),
              const SizedBox(width: 4),
              Text(_saving > 0 ? 'Saving…' : 'Saved',
                  style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted)),
            ]),
          if (matching > 0)
            TextButton(
              key: const Key('select-all-filtered'),
              onPressed: () => _select((v) => v.selectAllFiltered(), on: true),
              child: Text(view.filtersActive
                  ? 'Select all $matching shown'
                  : 'Select all $matching'),
            ),
          if (n > 0)
            TextButton(
              key: const Key('clear-selection'),
              onPressed: _deselectAll,
              child: const Text('Deselect all'),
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
                : (_) {
                    final on = view.pageSelection != true;
                    _select((v) => v.setPageSelected(on), on: on);
                  },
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
      onTap: () => _toggle(r.userId),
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
              onChanged: (_) => _toggle(r.userId),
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
