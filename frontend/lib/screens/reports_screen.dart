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
      final reports = await context.read<ReportRepository>().listReports();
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
          TextButton(autofocus: true, onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppTheme.danger),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _deleting.contains(report.reportId)) return;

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
        if (!gone) failure = 'Could not confirm the deletion in time. Refresh to check, then try again.';
      } else {
        failure = e.userMessage;
      }
    }
    if (!mounted) return;
    setState(() {
      _deleting.remove(report.reportId);
      if (gone) _reports = _reports.where((r) => r.reportId != report.reportId).toList();
    });
    messenger.showSnackBar(SnackBar(
      content: Text(gone ? 'Report deleted.' : 'Could not delete the report. ${failure ?? ''}'.trim()),
    ));
  }

  Future<void> _editDates(ReportSummary report) async {
    final updated = await showEditWeekDatesDialog(context, report);
    if (updated == null || !mounted) return;
    setState(() => _reports = [for (final r in _reports) r.reportId == updated.reportId ? updated : r]);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Week dates updated to ${updated.periodLabel}.')),
    );
    _load(silent: true); // week order / labels elsewhere come from the server
  }

  Future<void> _openUpload() async {
    await Navigator.of(context).pushNamed(AppRoutes.upload);
    if (mounted) _load(silent: true);
  }

  /// Opens the Carry Forward (SURPLUS PDF) upload. [reportId] is only a starting selection.
  Future<void> _openCarryForward([String? reportId]) async {
    await Navigator.of(context).pushNamed(AppRoutes.carryForward, arguments: reportId);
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
              eyebrow: 'Your uploads', title: 'Reports', icon: Icons.description_outlined),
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
              side: BorderSide(color: kCarryForwardColor.withValues(alpha: 0.5)),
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
          const SizedBox(height: AppSpacing.md),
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
                message: 'No reports uploaded yet.\nUpload a PDF report to get started.',
              ),
            )
          else if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xl),
              child: EmptyView(
                icon: Icons.folder_open_outlined,
                message: _tab == 1 ? 'No completed reports yet.' : 'No reports are being processed.',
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
                    onEditDates: () => _editDates(report),
                    onUserTable: () => Navigator.of(context).pushNamed(AppRoutes.userTable, arguments: report.reportId),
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
                        for (var i = c; i < cards.length; i += columns) cards[i],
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
class ReportCard extends StatelessWidget {
  final ReportSummary report;

  /// When set, a Delete button is shown (Reports tab). [deleting] disables
  /// the card's buttons while the request is running.
  final VoidCallback? onDelete;
  final bool deleting;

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
      this.deleting = false,
      this.onCarryForward,
      this.onEditDates,
      this.onUserTable});

  /// Both PDFs of the week with their upload status: the main Win/Loss report and the SURPLUS
  /// (Carry Forward Bonus) PDF, which is separate and optional.
  Widget _filesBlock(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return Container(
      key: Key('report-files-${report.reportId}'),
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.surfaceMuted.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.picture_as_pdf_outlined, size: 16, color: AppTheme.blue),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'Weekly report: ${report.fileName.isEmpty ? '—' : report.fileName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: small?.copyWith(fontWeight: FontWeight.w500),
              ),
            ),
            Text('Uploaded', style: small?.copyWith(color: AppTheme.success, fontWeight: FontWeight.w600)),
          ]),
          const SizedBox(height: 6),
          Row(children: [
            const Icon(Icons.history_edu_outlined, size: 16, color: kCarryForwardColor),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                report.hasCarryForward
                    ? 'Carry Forward PDF: ${report.carryForwardFileName}'
                    : 'Carry Forward PDF: not uploaded',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: small?.copyWith(fontWeight: FontWeight.w500),
              ),
            ),
            Text(
              report.hasCarryForward ? 'Uploaded' : 'Not uploaded',
              style: small?.copyWith(
                  color: report.hasCarryForward ? AppTheme.success : AppTheme.textMuted, fontWeight: FontWeight.w600),
            ),
          ]),
          if (report.hasCarryForward)
            Padding(
              padding: const EdgeInsets.only(left: 22, top: 2),
              child: Text(
                'Version ${report.carryForwardVersion ?? 1}  •  ${report.carryForwardMatchedCount ?? 0} user(s)  •  '
                'submitted ${formatIst(report.carryForwardSubmittedAt)}',
                style: small?.copyWith(color: AppTheme.textMuted, fontSize: 11.5),
              ),
            ),
          if (onCarryForward != null || onUserTable != null)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: AppSpacing.sm,
              children: [
                if (onCarryForward != null)
                  TextButton(
                    key: Key('carry-forward-card-${report.reportId}'),
                    onPressed: deleting ? null : onCarryForward,
                    style: TextButton.styleFrom(
                      foregroundColor: kCarryForwardColor,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      minimumSize: const Size(0, 32),
                    ),
                    child: Text(report.hasCarryForward ? 'Replace Carry Forward PDF' : 'Attach Carry Forward PDF'),
                  ),
                if (onUserTable != null)
                  TextButton.icon(
                    key: Key('user-table-${report.reportId}'),
                    onPressed: deleting ? null : onUserTable,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      minimumSize: const Size(0, 32),
                    ),
                    icon: const Icon(Icons.table_chart_outlined, size: 18),
                    label: const Text('View User Table'),
                  ),
              ],
            ),
        ],
      ),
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
                const IconBadge(icon: Icons.picture_as_pdf_outlined, color: AppTheme.blue, size: 46),
                const SizedBox(width: AppSpacing.sm + 4),
                Expanded(
                  child: Text(
                    report.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                StatusPill.forReportStatus(ReportStatus.fromString(report.status)),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                Expanded(
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: AppSpacing.sm,
                    runSpacing: 2,
                    children: [
                      Text(Formatters.dateTime(report.uploadedAt), style: theme.textTheme.bodySmall),
                      if (report.userCount > 0) ...[
                        const Text('•', style: TextStyle(color: AppTheme.textMuted)),
                        Text('${report.userCount} user(s)', style: theme.textTheme.bodySmall),
                      ],
                    ],
                  ),
                ),
                if (onEditDates != null)
                  IconButton(
                    key: Key('edit-dates-${report.reportId}'),
                    tooltip: 'Edit week dates',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.edit_calendar_outlined, size: 20, color: AppTheme.blue),
                    onPressed: deleting ? null : onEditDates,
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            _filesBlock(context),
            if (report.isCompleted && report.totalPayable != null) ...[
              const SizedBox(height: AppSpacing.sm + 2),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm + 4, vertical: AppSpacing.sm + 2),
                decoration: BoxDecoration(
                  color: AppTheme.success.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.groups_rounded, color: AppTheme.success, size: 26),
                    const SizedBox(width: AppSpacing.sm + 2),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${report.payableUserCount} of ${report.userCount} user(s) payable',
                            style: const TextStyle(
                                color: AppTheme.success, fontWeight: FontWeight.w600, fontSize: 13.5),
                          ),
                          Text(
                            '${Formatters.rupees(report.totalPayable!)} total payable',
                            style: const TextStyle(
                                color: AppTheme.success, fontWeight: FontWeight.w600, fontSize: 14),
                          ),
                        ],
                      ),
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
                            child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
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
                                child: Icon(Icons.delete_outline, color: AppTheme.danger),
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
                        : () => Navigator.of(context).pushNamed(action.route, arguments: report.reportId),
                    icon: Icon(action.icon, size: 20),
                    label: Text(action.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
