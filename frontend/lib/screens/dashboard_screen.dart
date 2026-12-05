import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/responsive.dart';
import '../core/report_actions.dart';
import '../models/bonus_result.dart';
import '../models/report_status.dart';
import '../models/report_summary.dart';
import '../repositories/auth_repository.dart';
import '../repositories/report_repository.dart';
import '../routing/app_routes.dart';
import '../widgets/app_logo.dart';
import '../widgets/empty_view.dart';
import '../widgets/error_view.dart';
import '../widgets/loading_view.dart';
import '../widgets/dashboard_banner.dart';
import '../widgets/screen_header.dart';
import '../widgets/status_pill.dart';
import '../widgets/ui_kit.dart';
import 'reports_screen.dart';

/// Dashboard tab (embedded inside [MainShell] — no Scaffold/AppBar of its
/// own, those are shared across every tab).
///
/// Everything here comes from the backend (Supabase, scoped to the logged-in
/// admin), so it is the same on every device:
///  - the report history ("Total Reports", the latest report, recent reports);
///  - the most recently *calculated* report's real rows, for Total Loss,
///    Total Payable and the WhatsApp counts. Nothing is estimated.
///
/// "WhatsApp Queued/Sent" counts users whose message No1API accepted (queued or sent);
/// "WhatsApp Pending" is everyone with a payable bonus who is not Sent yet.
class DashboardTab extends StatefulWidget {
  /// Switches the shell to the Results tab (the "View Results" quick action).
  final VoidCallback? onOpenResults;

  const DashboardTab({super.key, this.onOpenResults});

  @override
  State<DashboardTab> createState() => _DashboardTabState();
}

class _DashboardTabState extends State<DashboardTab> {
  bool _loading = true;
  String? _errorMessage;

  List<ReportSummary> _reports = [];
  List<BonusResult> _results = [];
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

    final repo = context.read<ReportRepository>();
    try {
      final reports = await repo.listReports();
      final completed = reports.where((r) => r.isCompleted);
      final calculated = completed.isEmpty ? null : completed.first;

      var results = <BonusResult>[];
      if (calculated != null) {
        try {
          results = await repo.getResults(calculated.reportId);
        } on ApiException {
          // The summary tiles simply stay empty; this is not a
          // dashboard-level failure.
          results = [];
        }
      }

      if (!mounted) return;
      setState(() {
        _reports = reports;
        _results = results;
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

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthRepository>();

    if (_loading) return const LoadingView();
    if (_errorMessage != null) {
      return ErrorView(message: _errorMessage!, onRetry: _load);
    }

    // --- Figures from the newest calculated report's real results -------
    final usersProcessed = _results.length;
    final totalLoss = _results
        .where((r) => r.profitLoss < 0)
        .fold<double>(0, (sum, r) => sum + r.profitLoss.abs());
    final payableRows = _results.where((r) => r.hasPayableBonus).toList();
    final totalPayable = payableRows.fold<double>(0, (sum, r) => sum + r.payable);
    final sent = payableRows.where((r) => r.isAccepted).length;
    final notSent = payableRows.length - sent;

    final latest = _reports.isEmpty ? null : _reports.first;
    final recent = _reports.skip(1).take(3).toList();

    void openUpload() => Navigator.of(context).pushNamed(AppRoutes.upload);

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: Responsive.pageInsets(context),
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          // --- Brand bar -----------------------------------------------
          Row(
            children: [
              Expanded(
                child: Text(
                  'Numberspeaks',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontSize: 21,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.navy,
                      ),
                ),
              ),
              _NotificationBell(
                pending: notSent,
                onTap: () => _showNotifications(context, notSent, latest),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),

          // --- Greeting ------------------------------------------------
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Hello \u{1F44B}',
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(color: AppTheme.textMuted, fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(height: 2),
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: AppSpacing.sm,
                      runSpacing: 2,
                      children: [
                        ConstrainedBox(
                          constraints: BoxConstraints(
                              maxWidth: MediaQuery.sizeOf(context).width * 0.5),
                          child: Text(
                            _displayName(auth.userEmail),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .headlineSmall
                                ?.copyWith(fontSize: 26, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const TintChip(label: 'Admin', color: AppTheme.blue),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              const AppLogo(size: 58, elevated: true),
            ],
          ),
          const SizedBox(height: AppSpacing.md),

          // --- Banner --------------------------------------------------
          DashboardBanner(onTap: openUpload),
          const SizedBox(height: AppSpacing.md),

          // --- Summary cards -------------------------------------------
          LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 900
                  ? 6
                  : constraints.maxWidth >= 560
                      ? 3
                      : 2;
              final tiles = [
                _SummaryTile(
                  label: 'Total Reports',
                  value: '${_reports.length}',
                  icon: Icons.description_outlined,
                  color: AppTheme.blue,
                ),
                _SummaryTile(
                  label: 'Users Processed',
                  value: '$usersProcessed',
                  icon: Icons.groups_outlined,
                  color: AppTheme.blue,
                ),
                _SummaryTile(
                  label: 'Total Loss',
                  value: Formatters.rupees(totalLoss),
                  icon: Icons.trending_down,
                  color: AppTheme.danger,
                ),
                _SummaryTile(
                  label: 'Total Bonus',
                  value: Formatters.rupees(totalPayable),
                  icon: Icons.savings_outlined,
                  color: AppTheme.success,
                ),
                _SummaryTile(
                  label: 'WhatsApp Queued/Sent',
                  value: '$sent',
                  icon: Icons.chat_outlined,
                  color: AppTheme.success,
                ),
                _SummaryTile(
                  label: 'WhatsApp Pending',
                  value: '$notSent',
                  icon: Icons.schedule_outlined,
                  color: AppTheme.warning,
                ),
              ];
              final gap = Responsive.isCompact(context) ? AppSpacing.sm + 2 : AppSpacing.md - 2;
              // Fixed-ratio tiles clip on narrow screens or enlarged fonts, so
              // the tile height follows the text size instead.
              final textScaler = MediaQuery.textScalerOf(context);
              final tileHeight = 2 * _SummaryTile.padding(context) +
                  _SummaryTile.badge(context) +
                  AppSpacing.xs +
                  textScaler.scale(_SummaryTile.valueSize) * 1.3 +
                  textScaler.scale(14) * 1.45 +
                  4;
              return GridView.count(
                crossAxisCount: columns,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: gap,
                crossAxisSpacing: gap,
                childAspectRatio: (constraints.maxWidth - gap * (columns - 1)) / columns / tileHeight,
                children: tiles,
              );
            },
          ),
          const SizedBox(height: AppSpacing.lg),

          // --- Quick actions -------------------------------------------
          const SectionTitle('Quick Actions'),
          const SizedBox(height: AppSpacing.sm + 4),
          _ActionRow(
            icon: Icons.upload_file_outlined,
            title: 'Upload Report',
            subtitle: 'Upload a PDF report to calculate bonuses',
            filled: true,
            onTap: openUpload,
          ),
          const SizedBox(height: AppSpacing.sm + 2),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _ActionTile(
                    icon: Icons.group_outlined,
                    title: 'Manage Users',
                    subtitle: 'View and manage users',
                    onTap: () => Navigator.of(context).pushNamed(AppRoutes.users),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm + 2),
                Expanded(
                  child: _ActionTile(
                    icon: Icons.bar_chart_rounded,
                    title: 'View Results',
                    subtitle: 'Check calculated bonuses',
                    color: AppTheme.success,
                    onTap: widget.onOpenResults ?? () {},
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),

          if (latest == null)
            const AppCard(
              padding: EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.md + 4),
              child: EmptyView(
                icon: Icons.description_outlined,
                message: 'No report uploaded yet.\nUpload a PDF report to get started.',
              ),
            )
          else
            // --- Latest report + what to do next ----------------------
            _LatestReportCard(report: latest),

          if (recent.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            const SectionTitle('Recent reports'),
            const SizedBox(height: AppSpacing.sm + 4),
            for (final report in recent) ReportCard(report: report),
          ],
          const SizedBox(height: AppSpacing.lg),
        ],
      ),
    );
  }

  void _showNotifications(BuildContext context, int pending, ReportSummary? latest) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.md, 0, AppSpacing.md, AppSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Notifications', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: AppSpacing.md),
              _NoticeRow(
                icon: Icons.schedule_outlined,
                color: pending > 0 ? AppTheme.warning : AppTheme.success,
                text: pending > 0
                    ? '$pending WhatsApp message${pending == 1 ? '' : 's'} still to send for the latest calculated report.'
                    : 'No WhatsApp messages are waiting to be sent.',
              ),
              if (latest != null && !latest.isCompleted) ...[
                const SizedBox(height: AppSpacing.sm),
                _NoticeRow(
                  icon: Icons.fact_check_outlined,
                  color: AppTheme.blue,
                  text: '${latest.title} has not been calculated yet.',
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _NoticeRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String text;

  const _NoticeRow({required this.icon, required this.color, required this.text});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IconBadge(icon: icon, color: color, size: 40),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 9),
            child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
          ),
        ),
      ],
    );
  }
}

class _NotificationBell extends StatelessWidget {
  final int pending;
  final VoidCallback onTap;

  const _NotificationBell({required this.pending, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Notifications',
      onPressed: onTap,
      icon: Stack(
        clipBehavior: Clip.none,
        children: [
          const Icon(Icons.notifications_none_rounded, size: 28, color: AppTheme.navy),
          if (pending > 0)
            Positioned(
              right: 1,
              top: 0,
              child: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: AppTheme.danger,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 1.5),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Full-width quick action (Upload Report).
class _ActionRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final bool filled;
  final VoidCallback onTap;

  const _ActionRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.filled = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppCard(
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 54,
            height: 54,
            decoration: BoxDecoration(
              gradient: filled
                  ? const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [AppTheme.blue, AppTheme.blueDeep])
                  : null,
              color: filled ? null : AppTheme.blue.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(icon, color: filled ? Colors.white : AppTheme.blue, size: 26),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(subtitle, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          const Icon(Icons.arrow_forward_rounded, color: AppTheme.blue, size: 22),
        ],
      ),
    );
  }
}

/// Half-width quick action (Manage Users / View Results).
class _ActionTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;

  const _ActionTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.color = AppTheme.blue,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconBadge(icon: icon, color: color, size: 42),
              const Icon(Icons.arrow_forward_rounded, color: AppTheme.blue, size: 20),
            ],
          ),
          const SizedBox(height: AppSpacing.sm + 2),
          Text(title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(fontSize: 15, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text(subtitle, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

class _LatestReportCard extends StatelessWidget {
  final ReportSummary report;

  const _LatestReportCard({required this.report});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final action = resolveNextAction(report.status);
    final status = ReportStatus.fromString(report.status);
    final title = report.periodStart != null
        ? report.periodLabel
        : (report.fileName.isNotEmpty ? report.fileName : 'Latest report');
    final details = [
      if (report.userCount > 0) '${report.userCount} users',
      if (report.isCompleted && report.totalPayable != null)
        '${Formatters.rupees(report.totalPayable!)} payable',
    ].join(' • ');

    void open() =>
        Navigator.of(context).pushNamed(action.route, arguments: report.reportId);

    return AppCard(
      onTap: open,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Latest Report', style: theme.textTheme.bodySmall),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              const Icon(Icons.description_outlined, color: AppTheme.blue, size: 28),
              const SizedBox(width: AppSpacing.sm + 2),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    if (details.isNotEmpty)
                      Text(details,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              StatusPill.forReportStatus(status),
              const SizedBox(width: AppSpacing.sm),
              const Icon(Icons.arrow_forward_rounded, color: AppTheme.blue, size: 22),
            ],
          ),
          if (!report.isCompleted) ...[
            const SizedBox(height: AppSpacing.md),
            OutlinedButton.icon(
              onPressed: open,
              icon: Icon(action.icon),
              label: Text(action.label),
            ),
          ],
        ],
      ),
    );
  }
}

/// One summary card in the Dashboard's overview grid.
class _SummaryTile extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color color;

  const _SummaryTile({
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
  });

  static const double valueSize = 24;

  static double padding(BuildContext context) =>
      Responsive.isCompact(context) ? AppSpacing.sm + 4 : AppSpacing.md - 2;
  static double badge(BuildContext context) => Responsive.isCompact(context) ? 36 : 40;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final badge = _SummaryTile.badge(context);
    return AppCard(
      padding: EdgeInsets.all(padding(context)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Container(
            width: badge,
            height: badge,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, size: 22, color: color),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  maxLines: 1,
                  style: theme.textTheme.headlineSmall
                      ?.copyWith(fontSize: valueSize, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  label,
                  style: theme.textTheme.bodyMedium?.copyWith(color: AppTheme.textMuted),
                  maxLines: 1,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _displayName(String? email) {
  if (email == null || email.isEmpty) return 'Welcome';
  final local = email.split('@').first;
  return local.isEmpty ? email : local;
}
