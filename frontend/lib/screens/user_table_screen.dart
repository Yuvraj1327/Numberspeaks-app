import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/file_download.dart';
import '../core/formatters.dart';
import '../models/user_table.dart';
import '../repositories/report_repository.dart';
import '../routing/app_routes.dart';
import '../widgets/carry_forward_widgets.dart' show kCarryForwardColor;
import '../widgets/error_view.dart';
import '../widgets/figures.dart';
import '../widgets/loading_view.dart';
import '../widgets/rm_surplus_widgets.dart';
import '../widgets/transferable_bonus_tab.dart';
import '../widgets/customer_reports_tab.dart';
import '../widgets/info_tip.dart';
import '../widgets/ui_kit.dart';

/// The users of ONE weekly report, laid out as in RM REPORT.pdf: Username, Client Activity, Surplus Bonus,
/// Weekly P/L, Actual Bonus, Default Bonus, Checkbox, Transferred Bonus.
///
/// Surplus is the Closing Surplus of the running surplus ledger (tap it for the opening / default / actual /
/// addition breakdown); Actual Bonus is the week's existing bonus result and Default Bonus the week's snapshot,
/// which the admin can edit per user. None of it is part of Final Payable. Client Activity has no definition in
/// the app and stays blank (with a note) instead of being guessed.
class UserTableScreen extends StatefulWidget {
  final String reportId;

  const UserTableScreen({super.key, required this.reportId});

  @override
  State<UserTableScreen> createState() => _UserTableScreenState();
}

class _UserTableScreenState extends State<UserTableScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);
  UserTableData? _data;
  UserTableView? _view;
  bool _loading = true;
  String? _error;
  final _search = TextEditingController();

  /// Saves of the approval checkboxes run one after another (in the order the admin made them).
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
    _tabs.dispose();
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

  /// Re-reads the figures without a spinner (an approval changed the surplus).
  Future<void> _refreshFigures() async {
    try {
      final data = await context.read<ReportRepository>().getUserTable(widget.reportId);
      if (!mounted || _saving > 0) return; // a newer save will refresh again
      setState(() {
        _data = data;
        _view = _view!.reloaded(data.rows, data.selectedUserIds);
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Saved, but the surplus could not be refreshed: ${e.userMessage}')));
    }
  }

  /// A change of many approvals at once is always confirmed.
  Future<bool> _confirmBulk(String title) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          key: const Key('approval-confirm'),
          scrollable: true,
          title: Text(title),
          content: Text(_data!.approvalRuleApplies
              ? 'This changes who is in the Transferable Bonus and the Closing Surplus of this and later weeks. '
                  'It does not record any payment.'
              : 'This changes who is in the Transferable Bonus. It does not record any payment.'),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: const Text('Cancel')),
            FilledButton(
                key: const Key('approval-confirm-yes'),
                onPressed: () => Navigator.of(dialog).pop(true),
                child: const Text('Confirm')),
          ],
        ),
      ) ??
      false;

  Future<void> _approveAll(int count) async {
    if (!await _confirmBulk('Approve $count user${count == 1 ? '' : 's'}?') || !mounted) return;
    _select((v) => v.selectAllFiltered(), on: true);
  }

  Future<void> _removeAll() async {
    if (!await _confirmBulk('Remove all approvals of this week?') || !mounted) return;
    _deselectAll();
  }

  Future<void> _approvePage() async {
    final on = _view!.pageSelection != true;
    final count = _view!.pageRows.length;
    final title = on ? 'Approve the $count users on this page?' : 'Remove the approvals of this page?';
    if (!await _confirmBulk(title) || !mounted) return;
    _select((v) => v.setPageSelected(on), on: on);
  }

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
        if (!mounted) return;
        setState(() => _saving--);
        if (_saving == 0 && (_data?.approvalRuleApplies ?? false)) await _refreshFigures();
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
              'Could not save the approval (${e is ApiException ? e.userMessage : 'no connection'}). Please try again.',
            ),
          ));
      }
    });
  }

  /// Opens the Master SURPLUS screen (one-time import, users to resolve), then refreshes this table.
  Future<void> _openMaster() async {
    await Navigator.of(context).pushNamed(AppRoutes.masterSurplus);
    if (mounted) _load();
  }

  Future<void> _editDefault(UserTableRow r) async {
    final result = await showEditDefaultBonusDialog(context, r);
    if (result == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final ledger = await context
          .read<ReportRepository>()
          .setDefaultBonus(widget.reportId, r.userId, result.value, reason: result.reason);
      if (!mounted) return;
      setState(() {
        final data = _data!;
        final rows = [for (final x in data.rows) x.userId == r.userId ? x.withLedger(ledger) : x];
        _view = _view!.reloaded(rows, _view!.selected);
        _data = UserTableData(
          reportId: data.reportId,
          weekLabel: data.weekLabel,
          periodStart: data.periodStart,
          periodEnd: data.periodEnd,
          fileName: data.fileName,
          status: data.status,
          carryForwardFileName: data.carryForwardFileName,
          masterImported: data.masterImported,
          ledgerReviewCount: data.ledgerReviewCount,
          columns: data.columns,
          rows: rows,
          selectedUserIds: _view!.selected.toList(),
          approvalRuleApplies: data.approvalRuleApplies,
        );
      });
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Default Bonus of ${r.username} saved: ${Formatters.rupees(ledger.defaultBonus)}.')));
    } on ApiException catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Could not save the Default Bonus: ${e.userMessage}')));
    }
  }

  void _openBreakdown(UserTableRow r) => showSurplusBreakdown(
        context,
        r,
        onEditDefault: r.hasSnapshot ? () => _editDefault(r) : null,
      );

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

  /// Three equal tabs, each always whole: on a phone the long title takes two lines, and a word that is still
  /// too wide (very large text) is scaled down instead of being cut off.
  TabBar _tabBar(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final narrow = MediaQuery.sizeOf(context).width < 480 * scaler.scale(1);
    final height = narrow ? math.max(46.0, scaler.scale(14) * 2.5 + 12) : null;
    Tab tab(String key, String label) => Tab(
        key: Key(key),
        height: height,
        child: FittedBox(fit: BoxFit.scaleDown, child: Text(label, textAlign: TextAlign.center)));
    return TabBar(
      controller: _tabs,
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      tabs: [
        tab('tab-users', 'Users'),
        tab('tab-transferable', narrow ? 'Transferable\nBonus' : 'Transferable Bonus'),
        tab('tab-reports', 'Reports'),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    return Scaffold(
      appBar: AppBar(
        title: const Text('User Table'),
        bottom: _tabBar(context),
        actions: [
          IconButton(
            key: const Key('rm-master-appbar'),
            tooltip: 'Master SURPLUS',
            icon: const Icon(Icons.account_balance_wallet_outlined),
            onPressed: _openMaster,
          ),
        ],
      ),
      body: _loading
          ? const LoadingView(message: 'Loading users…')
          : _error != null || data == null
              ? ErrorView(message: _error ?? 'Could not load the table.', onRetry: _load)
              : TabBarView(
                  controller: _tabs,
                  physics: const NeverScrollableScrollPhysics(), // the wide table scrolls sideways itself
                  children: [
                    LayoutBuilder(
                      builder: (context, constraints) =>
                          _content(data, _view!, wide: constraints.maxWidth >= _tableMinWidth),
                    ),
                    TransferableBonusTab(reportId: widget.reportId, pendingSaves: () => _saveQueue),
                    CustomerReportsTab(reportId: widget.reportId),
                  ],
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
          _masterBanner(data),
          const SizedBox(height: AppSpacing.sm + 2),
          _totals(view),
          const SizedBox(height: AppSpacing.sm + 2),
          wide ? _toolbarWide(view) : _toolbarCompact(view),
          const SizedBox(height: AppSpacing.xs),
          _selectionBar(view),
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Text(
              data.approvalRuleApplies
                  ? 'Checkbox = bonus approval. Only approved bonuses add to the surplus and the Transferable Bonus.'
                  : 'Checkbox = bonus approval for the Transferable Bonus. The approval rule for the surplus does '
                      'not apply to this week (Settings → Bonus Approval Rule).',
              key: const Key('approval-rule-note'),
              style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
            ),
          ),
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
            message: 'The Transferable Bonus of the approved users, and its PDF',
            child: wide
                ? FilledButton.tonalIcon(
                    key: const Key('user-table-transferable'),
                    style: FilledButton.styleFrom(minimumSize: const Size(0, 44), padding: const EdgeInsets.symmetric(horizontal: 14)),
                    onPressed: () => _tabs.animateTo(1),
                    icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                    label: const Text('Transferable'),
                  )
                : IconButton.filledTonal(
                    key: const Key('user-table-transferable'),
                    onPressed: () => _tabs.animateTo(1),
                    icon: const Icon(Icons.picture_as_pdf_outlined, size: 20),
                  ),
          ),
          const SizedBox(width: AppSpacing.xs),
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

  /// The master SURPLUS is the starting point of every surplus; until it is imported (or for users it does
  /// not list) the Surplus column stays blank rather than guessing.
  Widget _masterBanner(UserTableData d) {
    if (d.masterImported && d.ledgerReviewCount == 0) return const SizedBox.shrink();
    final text = !d.masterImported
        ? 'The master SURPLUS has not been imported yet, so Surplus is blank. It is imported once.'
        : '${d.ledgerReviewCount} user(s) have no surplus value yet and need your review.';
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: AppCard(
        key: const Key('rm-master-banner'),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm),
        child: Row(children: [
          const Icon(Icons.info_outline, size: 18, color: Colors.deepOrange),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12.5))),
          TextButton(key: const Key('rm-master-open'), onPressed: _openMaster, child: Text(d.masterImported ? 'Review' : 'Import')),
        ]),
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
      if (view.selected.isNotEmpty) ('Approved', view.totalsSelected),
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
              stat('Surplus', t.surplusCount == 0 ? '—' : Formatters.rupees(t.surplus), color: kSurplusColor),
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
          label: const Text('Approved only'),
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

  /// The bonus figure of one user for this week. A payment recorded for this user in this week is shown as
  /// "Transferred". Otherwise, in weeks on or after the Bonus Approval start week, it is what is available to
  /// transfer: the Default Bonus when approved, else 0. Earlier weeks show only what was recorded.
  /// Display only: nothing here records or changes a payment.
  ({String caption, String? amount}) _bonusFigure(UserTableView view, UserTableRow r) {
    final paid = r.transferredBonus;
    if (!_data!.approvalRuleApplies || (paid ?? 0) > 0) {
      return (caption: 'Transferred', amount: paid == null ? null : Formatters.points(paid));
    }
    final due = r.defaultBonus == null ? null : (view.selected.contains(r.userId) ? r.defaultBonus! : 0.0);
    return (caption: 'Transferable', amount: due == null ? null : Formatters.rupees(due));
  }

  Widget _bonusValue(UserTableRow r, ({String caption, String? amount}) figure) {
    if (figure.amount == null) {
      return Tooltip(
        message: figure.caption == 'Transferred' ? 'Not recorded' : 'No Default Bonus yet',
        child: const Text('—', style: TextStyle(color: AppTheme.textMuted, fontWeight: FontWeight.w600)),
      );
    }
    return Text(figure.amount!,
        key: Key('bonus-figure-${r.userId}'), style: const TextStyle(fontWeight: FontWeight.w600, color: AppTheme.blue));
  }

  Widget _userCard(UserTableView view, UserTableRow r) {
    final isSelected = view.selected.contains(r.userId);
    final open = _expanded.contains(r.userId);
    final surplus = SurplusDisplay.from(amount: r.surplusBonus, status: r.surplusStatus, money: Formatters.rupees);
    final bonus = _bonusFigure(view, r);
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
          onTap: () => _change(() => open ? _expanded.remove(r.userId) : _expanded.add(r.userId)),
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
                        Text(isSelected ? 'Approved' : 'Not approved',
                            key: Key('approval-${r.userId}'),
                            style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: isSelected ? AppTheme.blue : AppTheme.textMuted)),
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
                      InkWell(
                        key: Key('surplus-open-${r.userId}'),
                        onTap: () => _openBreakdown(r),
                        child: Tooltip(
                          message: surplus.note ?? 'Closing Surplus',
                          child: Text(
                            surplus.value,
                            key: Key('surplus-${r.userId}'),
                            style: TextStyle(fontWeight: FontWeight.w600, color: surplus.hasAmount ? kSurplusColor : AppTheme.textMuted),
                          ),
                        ),
                      ),
                    ),
                    stat('Weekly P/L', r.weeklyPl == null ? const Text('—', style: muted) : Figure.signed(r.weeklyPl)),
                    stat(bonus.caption, _bonusValue(r, bonus)),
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
    Widget line(String key, String label, Widget value, {String? explanation}) {
      final info = d.column(key);
      final undefined = info != null && !info.available;
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(children: [
          Expanded(
            child: Row(children: [
              Flexible(child: Text(label, style: const TextStyle(fontSize: 12.5, color: AppTheme.textMuted))),
              if (explanation != null) InfoTip(explanation),
            ]),
          ),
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
    Widget money(String key, double? v) => v == null
        ? dash
        : Text(Formatters.rupees(v), key: Key('$key-${r.userId}'), style: const TextStyle(fontWeight: FontWeight.w600));
    return Container(
      key: Key('details-${r.userId}'),
      margin: const EdgeInsets.only(left: AppSpacing.sm + 4, top: AppSpacing.sm),
      padding: const EdgeInsets.only(top: 2),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: AppTheme.navy.withValues(alpha: 0.08)))),
      child: Column(children: [
        line('client_activity', 'Client Activity', dash),
        line('actual_bonus', 'Actual Bonus', money('actual', r.actualBonus)),
        line(
            'default_bonus',
            r.defaultBonus == null ? 'Default Bonus' : 'Default Bonus · ${defaultBonusSource(r.defaultBonusEdited)}',
            money('default', r.defaultBonus)),
        line('opening', rmSurplusOpeningLabel, money('opening', r.openingSurplus),
            explanation: rmSurplusOpeningInfo),
        line('addition', 'Surplus Addition', money('addition', r.surplusAddition)),
        line('closing', 'Closing Surplus', money('closing', r.closingSurplus)),
        if (r.hasSnapshot)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              key: Key('edit-default-${r.userId}'),
              onPressed: () => _editDefault(r),
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: const Text('Edit Default Bonus'),
            ),
          ),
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
                : '$n approved  •  $matching of ${view.all.length} users shown',
            key: const Key('user-table-count'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (n > 0 && view.totalsSelected.defaultBonusCount > 0)
            Text('Default total ${Formatters.rupees(view.totalsSelected.defaultBonus)}',
                key: const Key('selection-default-total'),
                style: const TextStyle(fontSize: 11.5, color: kSurplusColor, fontWeight: FontWeight.w600)),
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
              onPressed: _saving > 0 ? null : () => _approveAll(matching),
              child: Text(view.filtersActive
                  ? 'Approve all $matching shown'
                  : 'Approve all $matching'),
            ),
          if (n > 0)
            TextButton(
              key: const Key('clear-selection'),
              onPressed: _saving > 0 ? null : _removeAll,
              child: const Text('Remove all approvals'),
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
    140.0,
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
    final label = key == 'transferred_bonus' && data.approvalRuleApplies ? 'Bonus Transfer' : info?.label ?? key;
    final numeric = _numeric.contains(key);
    if (key == 'checkbox') {
      return Center(
        child: Tooltip(
          message: 'Approve / remove approval of every user on this page',
          child: Checkbox(
            key: const Key('select-page'),
            tristate: true,
            value: view.pageSelection,
            onChanged: view.pageRows.isEmpty || _saving > 0 ? null : (_) => _approvePage(),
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
    final bonus = _bonusFigure(view, r);
    const muted = TextStyle(color: AppTheme.textMuted);
    final surplus = SurplusDisplay.from(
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
      onTap: () => _openBreakdown(r),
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
            InkWell(
              key: Key('surplus-open-${r.userId}'),
              onTap: () => _openBreakdown(r),
              child: Tooltip(
                message: surplus.note ?? 'Closing Surplus',
                child: Text(
                  surplus.value,
                  key: Key('surplus-${r.userId}'),
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: surplus.hasAmount ? kSurplusColor : AppTheme.textMuted,
                  ),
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
              r.actualBonus == null
                  ? const Text('—', style: muted)
                  : Text(Formatters.rupees(r.actualBonus!),
                      key: Key('actual-${r.userId}'),
                      style: const TextStyle(fontWeight: FontWeight.w600)),
              right: true),
          cell(
            5,
            r.defaultBonus == null
                ? const Text('—', style: muted)
                : InkWell(
                    key: Key('edit-default-${r.userId}'),
                    onTap: () => _editDefault(r),
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        Flexible(child: Text(Formatters.rupees(r.defaultBonus!),
                            key: Key('default-${r.userId}'),
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: r.defaultBonusEdited ? kSurplusColor : null))),
                        const SizedBox(width: 4),
                        Icon(Icons.edit_outlined, size: 14, color: AppTheme.textMuted.withValues(alpha: 0.8)),
                      ]),
                      Tooltip(
                        message: defaultBonusSource(r.defaultBonusEdited),
                        child: Text(r.defaultBonusEdited ? 'Override' : 'Global',
                            key: Key('default-source-${r.userId}'),
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 10.5,
                                color: r.defaultBonusEdited ? kSurplusColor : AppTheme.textMuted)),
                      ),
                    ]),
                  ),
            right: true,
          ),
          cell(
            6,
            Column(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                height: 30,
                child: Checkbox(
                  key: Key('check-${r.userId}'),
                  value: isSelected,
                  onChanged: (_) => _toggle(r.userId),
                ),
              ),
              Text(isSelected ? 'Approved' : 'Not approved',
                  key: Key('approval-${r.userId}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: isSelected ? AppTheme.blue : AppTheme.textMuted)),
            ]),
          ),
          cell(
            7,
            !_data!.approvalRuleApplies
                ? _bonusValue(r, bonus)
                : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                    _bonusValue(r, bonus),
                    Text(bonus.caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 10.5, color: AppTheme.textMuted)),
                  ]),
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
        // A Wrap, so on a narrow phone with large text the dropdown drops below its label.
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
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
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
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
