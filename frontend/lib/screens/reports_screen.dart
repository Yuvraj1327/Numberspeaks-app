import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/responsive.dart';
import '../core/formatters.dart';
import '../core/report_actions.dart';
import '../models/report_status.dart';
import '../models/report_summary.dart';
import '../repositories/report_repository.dart';
import '../routing/app_routes.dart';
import '../models/carry_forward.dart' show formatIst;
import '../widgets/carry_forward_widgets.dart';
import '../widgets/edit_week_dates_dialog.dart';
import '../widgets/empty_view.dart';
import '../widgets/error_view.dart';
import '../widgets/loading_view.dart';
import '../widgets/screen_header.dart';
import '../widgets/status_pill.dart';
import '../widgets/ui_kit.dart';

/// Reports tab (embedded inside [MainShell]): the full report history of the
/// logged-in admin. It is loaded from the backend (stored in Supabase), so
/// it is the same after a refresh, after logging out and in again, and on
/// any other device.
class ReportsTab extends StatefulWidget {
  const ReportsTab({super.key});

  @override
  State<ReportsTab> createState() => _ReportsTabState();
}

class _ReportsTabState extends State<ReportsTab> {
  bool _loading = true;
  String? _errorMessage;
  List<ReportSummary> _reports = [];
  int _seenRevision = -1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final revision = context.watch<ReportRepository>().revision;
    if (revision != _seenRevision) {
      final first = _seenRevision == -1;
      _seenRevision = revision;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load(silent: !first);
      });
    }
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _errorMessage = null;
      });
    }
    try {
      final reports = await context.read<ReportRepository>().listReports(includeArchived: _showArchived);
      if (!mounted) return;
      setState(() {
        _reports = reports;
        _loading = false;
        _errorMessage = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        if (!silent || _reports.isEmpty) _errorMessage = e.userMessage;
        _loading = false;
      });
    }
  }

  final Set<String> _deleting = {};

  /// Archived reports are hidden from the list unless this is on. Hiding is display only.
  bool _showArchived = false;

  /// 0 = all, 1 = completed, 2 = still being processed (not yet calculated).
  int _tab = 0;

  List<ReportSummary> get _visibleReports {
    switch (_tab) {
      case 1:
        return _reports.where((r) => r.isCompleted).toList();
      case 2:
        return _reports.where((r) {
          switch (ReportStatus.fromString(r.status)) {
            case ReportStatus.uploaded:
            case ReportStatus.processing:
            case ReportStatus.validating:
            case ReportStatus.calculating:
            case ReportStatus.validated:
              return true;
            default:
              return false;
          }
        }).toList();
      default:
        return _reports;
    }
  }

  Future<void> _confirmDelete(ReportSummary report) async {
    final name = report.fileName.isNotEmpty ? report.fileName : 'this report';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Delete this report?'),
        content: Text(
          '"$name" will be permanently deleted together with its extracted rows, '
          'bonus results, referral entries, calculation history and the stored PDF. '
          'This cannot be undone. Your other reports are not affected.',
        ),
        actions: [
          TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppTheme.danger),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _deleting.contains(report.reportId)) {
      return;
    }

    final messenger = ScaffoldMessenger.of(context);
    final repo = context.read<ReportRepository>();
    setState(() => _deleting.add(report.reportId));
    String? failure;
    var gone = false;
    try {
      await repo.deleteReport(report.reportId);
      gone = true;
    } on ApiException catch (e) {
      if (e.kind == ApiErrorKind.notFound) {
        gone = true; // already deleted elsewhere
      } else if (e.kind == ApiErrorKind.timeout) {
        // No answer is not a failure: check whether it went through.
        try {
          final remaining = await repo.listReports();
          gone = !remaining.any((r) => r.reportId == report.reportId);
        } on ApiException {
          // Still unknown.
        }
        if (!gone) {
          failure =
              'Could not confirm the deletion in time. Refresh to check, then try again.';
        }
      } else {
        failure = e.userMessage;
      }
    }
    if (!mounted) return;
    setState(() {
      _deleting.remove(report.reportId);
      if (gone) {
        _reports =
            _reports.where((r) => r.reportId != report.reportId).toList();
      }
    });
    messenger.showSnackBar(SnackBar(
      content: Text(gone
          ? 'Report deleted.'
          : 'Could not delete the report. ${failure ?? ''}'.trim()),
    ));
  }

  Future<void> _archive(ReportSummary report) async {
    final reason = await showDialog<String>(
      context: context,
      builder: (context) => _ArchiveDialog(name: report.fileName.isNotEmpty ? report.fileName : report.title),
    );
    if (reason == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<ReportRepository>().archiveReport(report.reportId, reason: reason);
      if (!mounted) return;
      messenger.showSnackBar(const SnackBar(content: Text('Report hidden from the list. Nothing was deleted or recalculated.')));
      _load(silent: true);
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not hide the report. ${e.userMessage}')));
    }
  }

  Future<void> _restore(ReportSummary report) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<ReportRepository>().unarchiveReport(report.reportId);
      if (!mounted) return;
      messenger.showSnackBar(const SnackBar(content: Text('Report is shown in the list again.')));
      _load(silent: true);
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not restore the report. ${e.userMessage}')));
    }
  }

  Future<void> _editDates(ReportSummary report) async {
    final outcome = await showEditWeekDatesDialog(context, report);
    if (outcome == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(outcome.message)));
    // Dates, week order and any recalculated figures all come from the server.
    _load(silent: true);
  }

  Future<void> _openUpload() async {
    await Navigator.of(context).pushNamed(AppRoutes.upload);
    if (mounted) _load(silent: true);
  }

  /// Opens the Carry Forward (SURPLUS PDF) upload. [reportId] is only a starting selection.
  Future<void> _openCarryForward([String? reportId]) async {
    await Navigator.of(context)
        .pushNamed(AppRoutes.carryForward, arguments: reportId);
    if (mounted) _load(silent: true);
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visibleReports;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: Responsive.pageInsets(context),
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const ScreenHeader(
              eyebrow: 'Your uploads',
              title: 'Reports',
              icon: Icons.description_outlined),
          const SizedBox(height: AppSpacing.lg),
          GradientButton(
            onPressed: _openUpload,
            icon: Icons.upload_file_outlined,
            label: 'Upload Report',
          ),
          const SizedBox(height: AppSpacing.sm),
          OutlinedButton.icon(
            key: const Key('carry-forward-button'),
            onPressed: () => _openCarryForward(),
            style: OutlinedButton.styleFrom(
              foregroundColor: kCarryForwardColor,
              side:
                  BorderSide(color: kCarryForwardColor.withValues(alpha: 0.5)),
              minimumSize: const Size.fromHeight(48),
            ),
            icon: const Icon(Icons.history_edu_outlined),
            label: const Text('Carry Forward Bonus'),
          ),
          const SizedBox(height: AppSpacing.md),
          SegmentedTabs(
            labels: const ['All Reports', 'Completed', 'Processing'],
            selected: _tab,
            onChanged: (i) => setState(() => _tab = i),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: FilterChip(
              key: const Key('show-archived'),
              label: const Text('Show archived'),
              avatar: const Icon(Icons.inventory_2_outlined, size: 18),
              selected: _showArchived,
              onSelected: (v) {
                setState(() => _showArchived = v);
                _load(silent: true);
              },
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          if (_loading)
            const Padding(
              padding: EdgeInsets.only(top: AppSpacing.xl),
              child: LoadingView(),
            )
          else if (_errorMessage != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.lg),
              child: ErrorView(message: _errorMessage!, onRetry: _load),
            )
          else if (_reports.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: AppSpacing.xl),
              child: EmptyView(
                icon: Icons.folder_open_outlined,
                message:
                    'No reports uploaded yet.\nUpload a PDF report to get started.',
              ),
            )
          else if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xl),
              child: EmptyView(
                icon: Icons.folder_open_outlined,
                message: _tab == 1
                    ? 'No completed reports yet.'
                    : 'No reports are being processed.',
              ),
            )
          else
            LayoutBuilder(builder: (context, constraints) {
              // Phones: one card per row. Wider windows: two columns.
              final columns = constraints.maxWidth >= 760 ? 2 : 1;
              final cards = [
                for (final report in visible)
                  ReportCard(
                    report: report,
                    deleting: _deleting.contains(report.reportId),
                    onDelete: () => _confirmDelete(report),
                    onArchive: report.archived ? null : () => _archive(report),
                    onRestore: report.archived ? () => _restore(report) : null,
                    onEditDates: () => _editDates(report),
                    onUserTable: () => Navigator.of(context).pushNamed(
                        AppRoutes.userTable,
                        arguments: report.reportId),
                    onCarryForward: () => _openCarryForward(report.reportId),
                  ),
              ];
              if (columns == 1) return Column(children: cards);
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var c = 0; c < columns; c++) ...[
                    if (c > 0) const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(children: [
                        for (var i = c; i < cards.length; i += columns)
                          cards[i],
                      ]),
                    ),
                  ],
                ],
              );
            }),
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }
}

/// One report in the history. Also used by the Dashboard's recent list.
///
/// Kept deliberately quiet: the week, one status, two file lines, one payable line and the actions.
/// Anything longer (submission time, matched users) is in the tooltip of the line it belongs to.
class ReportCard extends StatelessWidget {
  final ReportSummary report;

  /// When set, a Delete button is shown (Reports tab). [deleting] disables
  /// the card's buttons while the request is running.
  final VoidCallback? onDelete;
  final bool deleting;

  /// When set (Reports tab), a button hides the report from the list (archive). [onRestore] undoes it.
  final VoidCallback? onArchive;
  final VoidCallback? onRestore;

  /// When set (Reports tab), the card offers to attach / replace this week's SURPLUS PDF.
  final VoidCallback? onCarryForward;

  /// When set (Reports tab), a pencil next to the dates opens the Edit Week Dates dialog.
  final VoidCallback? onEditDates;

  /// When set (Reports tab), a "View User Table" button opens this week's user-wise table.
  final VoidCallback? onUserTable;

  const ReportCard(
      {super.key,
      required this.report,
      this.onDelete,
      this.onArchive,
      this.onRestore,
      this.deleting = false,
      this.onCarryForward,
      this.onEditDates,
      this.onUserTable});

  /// One file line: icon, name, then a tick (uploaded) or a short action.
  Widget _fileLine(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String name,
    required bool present,
    String? tooltip,
    String? actionLabel,
    Key? actionKey,
    VoidCallback? onAction,
  }) {
    final small = Theme.of(context).textTheme.bodySmall;
    final text = Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: small?.copyWith(
        fontWeight: FontWeight.w500,
        color: present ? null : AppTheme.textMuted,
      ),
    );
    return SizedBox(
      height: 32,
      child: Row(children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 8),
        Expanded(
            child: tooltip == null
                ? text
                : Tooltip(message: tooltip, child: text)),
        if (present)
          const Tooltip(
              message: 'Uploaded',
              child:
                  Icon(Icons.check_circle, size: 18, color: AppTheme.success)),
        if (onAction != null && actionLabel != null)
          TextButton(
            key: actionKey,
            onPressed: deleting ? null : onAction,
            style: TextButton.styleFrom(
              foregroundColor: color,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(actionLabel),
          ),
      ]),
    );
  }

  /// The week's two PDFs: the main Win/Loss report and the optional SURPLUS (Carry Forward Bonus) PDF.
  Widget _filesBlock(BuildContext context) {
    final carryTip = report.hasCarryForward
        ? 'Version ${report.carryForwardVersion ?? 1}  •  ${report.carryForwardMatchedCount ?? 0} user(s)  •  '
            'submitted ${formatIst(report.carryForwardSubmittedAt)}'
        : null;
    return Container(
      key: Key('report-files-${report.reportId}'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.surfaceMuted.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(children: [
        _fileLine(
          context,
          icon: Icons.picture_as_pdf_outlined,
          color: AppTheme.blue,
          // Without dates the card's title already IS the file name; don't repeat it.
          name: report.fileName.isEmpty || report.periodStart == null
              ? 'Weekly report'
              : report.fileName,
          present: true,
          tooltip: 'Weekly report',
        ),
        _fileLine(
          context,
          icon: Icons.history_edu_outlined,
          color: kCarryForwardColor,
          name: report.hasCarryForward
              ? '${report.carryForwardFileName}  •  v${report.carryForwardVersion ?? 1}'
              : 'No Carry Forward PDF',
          present: report.hasCarryForward,
          tooltip: carryTip ?? 'Carry Forward (SURPLUS) PDF',
          actionLabel: onCarryForward == null
              ? null
              : (report.hasCarryForward ? 'Replace' : 'Attach'),
          actionKey: Key('carry-forward-card-${report.reportId}'),
          onAction: onCarryForward,
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final action = resolveNextAction(report.status);
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const IconBadge(
                    icon: Icons.picture_as_pdf_outlined,
                    color: AppTheme.blue,
                    size: 46),
                const SizedBox(width: AppSpacing.sm + 4),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        report.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                StatusPill.forReportStatus(
                    ReportStatus.fromString(report.status)),
              ],
            ),
            const SizedBox(height: 2),
            Row(children: [
              Expanded(
                child: Text(
                  [
                    Formatters.dateTime(report.uploadedAt),
                    if (report.userCount > 0) '${report.userCount} users',
                  ].join('  •  '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ),
              if (onEditDates != null)
                IconButton(
                  key: Key('edit-dates-${report.reportId}'),
                  tooltip: 'Edit week dates',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints(minWidth: 32, minHeight: 28),
                  padding: EdgeInsets.zero,
                  icon: const Icon(Icons.edit_calendar_outlined,
                      size: 18, color: AppTheme.blue),
                  onPressed: deleting ? null : onEditDates,
                ),
            ]),
            const SizedBox(height: AppSpacing.sm),
            _filesBlock(context),
            if (report.isCompleted && report.totalPayable != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm + 4, vertical: AppSpacing.sm),
                decoration: BoxDecoration(
                  color: AppTheme.success.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${report.payableUserCount} of ${report.userCount} payable',
                        style: const TextStyle(
                            color: AppTheme.success,
                            fontWeight: FontWeight.w500,
                            fontSize: 13.5),
                      ),
                    ),
                    Text(
                      Formatters.rupees(report.totalPayable!),
                      style: const TextStyle(
                          color: AppTheme.success,
                          fontWeight: FontWeight.w600,
                          fontSize: 15),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                if (onDelete != null) ...[
                  deleting
                      ? const SizedBox(
                          width: 48,
                          height: 48,
                          child: Center(
                            child: SizedBox(
                                width: 20,
                                height: 20,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2)),
                          ),
                        )
                      : Tooltip(
                          message: 'Delete report',
                          child: Material(
                            color: AppTheme.danger.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(14),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: onDelete,
                              child: const SizedBox(
                                width: 48,
                                height: 48,
                                child: Icon(Icons.delete_outline,
                                    color: AppTheme.danger),
                              ),
                            ),
                          ),
                        ),
                  const SizedBox(width: AppSpacing.sm + 2),
                ],
                if (onArchive != null || onRestore != null) ...[
                  Tooltip(
                    message: onRestore != null ? 'Show in the list again' : 'Hide from the list (archive)',
                    child: Material(
                      color: AppTheme.textMuted.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(14),
                      child: InkWell(
                        key: Key(onRestore != null ? 'restore-report' : 'archive-report'),
                        borderRadius: BorderRadius.circular(14),
                        onTap: deleting ? null : (onRestore ?? onArchive),
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: Icon(onRestore != null ? Icons.unarchive_outlined : Icons.inventory_2_outlined,
                              color: AppTheme.textMuted),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm + 2),
                ],
                // Expanded: the theme's buttons are full-width, which a Row needs bounded.
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: deleting
                        ? null
                        : () => Navigator.of(context).pushNamed(action.route,
                            arguments: report.reportId),
                    icon: Icon(action.icon, size: 20),
                    label: Text(action.label,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
              ],
            ),
            if (onUserTable != null) ...[
              const SizedBox(height: AppSpacing.sm),
              FilledButton.tonalIcon(
                key: Key('user-table-${report.reportId}'),
                onPressed: deleting ? null : onUserTable,
                icon: const Icon(Icons.table_chart_outlined, size: 20),
                label: const Text('RM Report'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}


/// Asks why a report is being hidden. Owns its controller so it is disposed with the dialog, not before.
class _ArchiveDialog extends StatefulWidget {
  final String name;

  const _ArchiveDialog({required this.name});

  @override
  State<_ArchiveDialog> createState() => _ArchiveDialogState();
}

class _ArchiveDialogState extends State<_ArchiveDialog> {
  final TextEditingController _reason = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  void _submit() {
    final reason = _reason.text.trim();
    if (reason.length < 3) {
      setState(() => _error = 'A reason is required (at least 3 characters).');
      return;
    }
    Navigator.of(context).pop(reason);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('archive-dialog'),
      scrollable: true,
      title: const Text('Hide this report?'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
          '"${widget.name}" will be hidden from the Reports list. Nothing is deleted or recalculated: its results, '
          'carry-forward balances and surplus records stay, and later weeks keep using them. '
          'Turn on "Show archived" to see it, or restore it any time.',
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          key: const Key('archive-reason'),
          controller: _reason,
          autofocus: true,
          decoration: InputDecoration(labelText: 'Reason (required)', errorText: _error),
          onSubmitted: (_) => _submit(),
        ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(key: const Key('archive-confirm'), onPressed: _submit, child: const Text('Hide')),
      ],
    );
  }
}
