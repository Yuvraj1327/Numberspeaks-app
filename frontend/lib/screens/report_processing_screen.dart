import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../models/bonus_calculation_summary.dart';
import '../models/bonus_result.dart';
import '../models/calculation_preview.dart';
import '../models/validation_summary.dart';
import '../repositories/report_repository.dart';
import '../routing/app_routes.dart';
import '../widgets/first_report_choice_dialog.dart';

enum _Step { validating, calculating, completed, failed }

/// Screen 4 — Report Processing (reached when the admin presses "Confirm &
/// Calculate" on the review screen).
///
/// The backend has no single "check report status" or progress-polling
/// endpoint (it only exposes the actions themselves), so this screen
/// self-orchestrates the two real calls that turn a reviewed report into
/// calculated results — POST /validate, then POST /calculate-bonus — and
/// shows only states that correspond to an actual in-flight or completed
/// call. Nothing here is a fabricated progress bar.
///
/// "Uploading" (the report file itself) already happened on the previous
/// screen; this screen picks up from there — "Processing" is simply the
/// name for what this screen as a whole is doing (validating, then
/// calculating), not a separate backend call.
///
/// A request that times out is NOT shown as "Failed" — a timeout means the
/// server never told us the outcome, not that the outcome was bad. It gets
/// its own distinct state with its own wording and color, so nobody reads
/// "Failed" for a report that may well have gone through.
class ReportProcessingScreen extends StatefulWidget {
  final String reportId;

  const ReportProcessingScreen({super.key, required this.reportId});

  @override
  State<ReportProcessingScreen> createState() => _ReportProcessingScreenState();
}

class _ReportProcessingScreenState extends State<ReportProcessingScreen> {
  _Step _step = _Step.validating;
  // Which step (validating or calculating) actually failed, so the stage
  // rows can tell "this step failed" apart from "this step never ran" —
  // both would otherwise land under the same `_Step.failed` value.
  _Step? _failedAtStep;
  bool _isTimeout = false;
  bool _retryAfterCalcTimeout = false;
  String? _errorMessage;
  ValidationSummary? _validationSummary;
  BonusCalculationSummary? _bonusSummary;
  // Rows read back from the server when the calculation finished while this
  // screen was no longer waiting for its response (timeout / retry).
  List<BonusResult>? _recoveredResults;

  static const _pollInterval = Duration(seconds: 3);
  static const _pollAttempts = 40; // ~2 minutes

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    setState(() {
      _step = _Step.validating;
      _failedAtStep = null;
      _isTimeout = false;
      _errorMessage = null;
    });

    final repo = context.read<ReportRepository>();

    // Retrying after a timed-out calculation: it may well have finished (or
    // still be running) on the server. Ask before starting a second run, so
    // nothing is calculated — or written to the history — twice.
    if (_retryAfterCalcTimeout) {
      _retryAfterCalcTimeout = false;
      if (await _awaitCalculation(repo, attempts: 1)) return;
      if (!mounted) return;
    }

    // --- Step 1: validate -------------------------------------------------
    ValidationSummary validation;
    try {
      validation = await repo.validateReport(widget.reportId);
    } on ApiException catch (e) {
      if (!mounted) return;
      // Our earlier request is still calculating on the server: wait for it.
      if (_isBusy(e) && await _awaitCalculation(repo, attempts: _pollAttempts)) return;
      if (!mounted) return;
      setState(() {
        _step = _Step.failed;
        _failedAtStep = _Step.validating;
        _isTimeout = e.kind == ApiErrorKind.timeout;
        _errorMessage = e.userMessage;
      });
      return;
    }

    if (!mounted) return;
    setState(() => _validationSummary = validation);

    if (validation.status != 'validated') {
      // Backend set status to "failed" — e.g. no valid rows in the report.
      // This is a real, confirmed outcome (not a timeout), so it's shown
      // as an actual failure.
      setState(() {
        _step = _Step.failed;
        _failedAtStep = _Step.validating;
        _isTimeout = false;
        _errorMessage = validation.validCount == 0
            ? 'None of the ${validation.totalInputRecords} extracted row(s) passed validation.'
            : 'Validation did not complete successfully.';
      });
      return;
    }

    // --- Step 2: calculate bonus ------------------------------------------
    setState(() => _step = _Step.calculating);

    // Users with no earlier report: the admin chooses Baseline Only or Calculate First Report.
    // Nothing is calculated (or assumed) until they do.
    FirstReportMode? firstReportMode;
    try {
      final preview = await repo.getCalculationPreview(widget.reportId);
      if (!mounted) return;
      if (preview.blockedByReportLabel != null) {
        setState(() {
          _step = _Step.failed;
          _failedAtStep = _Step.calculating;
          _isTimeout = false;
          _errorMessage = 'The report before this one (${preview.blockedByReportLabel}) has not been calculated. '
              'Calculate it first (or delete it if it should not count), otherwise this week would be '
              'compared with an older report.';
        });
        return;
      }
      if (preview.needsFirstReportChoice) {
        firstReportMode = await showFirstReportChoiceDialog(context, preview);
        if (!mounted) return;
        if (firstReportMode == null) {
          setState(() {
            _step = _Step.failed;
            _failedAtStep = _Step.calculating;
            _isTimeout = false;
            _errorMessage = 'Calculation not started: choose how to treat users with no previous report.';
          });
          return;
        }
      }
    } on ApiException {
      // The preview is a convenience; the backend still refuses to calculate without a choice (409).
    }

    BonusCalculationSummary bonus;
    try {
      bonus = await repo.calculateBonus(widget.reportId, firstReportMode: firstReportMode);
    } on ApiException catch (e) {
      if (!mounted) return;
      // A timeout (or "busy" because our earlier request is still running)
      // says nothing about the outcome: the server keeps calculating. Watch
      // the report's status instead of declaring a failure.
      if (e.kind == ApiErrorKind.timeout || _isBusy(e)) {
        if (await _awaitCalculation(repo, attempts: _pollAttempts)) return;
        if (!mounted) return;
        setState(() {
          _step = _Step.failed;
          _failedAtStep = _Step.calculating;
          _isTimeout = true;
          _retryAfterCalcTimeout = true;
          _errorMessage = 'The calculation is taking longer than expected.';
        });
        return;
      }
      setState(() {
        _step = _Step.failed;
        _failedAtStep = _Step.calculating;
        _isTimeout = false;
        _errorMessage = e.userMessage;
      });
      return;
    }

    if (!mounted) return;
    setState(() => _bonusSummary = bonus);

    if (bonus.status != 'completed') {
      setState(() {
        _step = _Step.failed;
        _failedAtStep = _Step.calculating;
        _isTimeout = false;
        _errorMessage = 'Bonus calculation did not complete successfully.';
      });
      return;
    }

    setState(() => _step = _Step.completed);
  }

  /// 409 from the backend's per-report guard: another calculate / validate /
  /// row save of this report is still running.
  bool _isBusy(ApiException e) => e.kind == ApiErrorKind.conflict && e.message.contains('is busy');

  /// Polls the report until the server reports a final status. Returns true
  /// once it has put the screen into the completed or failed state, false if
  /// the report was still unfinished after [attempts] checks.
  Future<bool> _awaitCalculation(ReportRepository repo, {required int attempts}) async {
    for (var i = 0; i < attempts; i++) {
      if (i > 0) await Future<void>.delayed(_pollInterval);
      if (!mounted) return true;
      try {
        final report = await repo.getReport(widget.reportId);
        if (!mounted) return true;
        if (report.status == 'completed') {
          final rows = await repo.getResults(widget.reportId);
          if (!mounted) return true;
          setState(() {
            _recoveredResults = rows;
            _step = _Step.completed;
          });
          return true;
        }
        if (report.status == 'failed') {
          setState(() {
            _step = _Step.failed;
            _failedAtStep = _Step.calculating;
            _isTimeout = false;
            _errorMessage = 'Bonus calculation did not complete successfully.';
          });
          return true;
        }
      } on ApiException {
        // Could not check this time; try again on the next round.
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Processing Report')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          children: [
            const SizedBox(height: AppSpacing.lg),
            _StageRow(
              label: 'Validating',
              state: _stateFor(_Step.validating),
            ),
            _StageRow(
              label: 'Calculating',
              state: _stateFor(_Step.calculating),
            ),
            _StageRow(
              label: _stageThreeLabel,
              state: _stageThreeState,
            ),
            const SizedBox(height: AppSpacing.xl),
            if (_step == _Step.failed && _errorMessage != null) ...[
              if (_isTimeout)
                Container(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    color: AppTheme.warning.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    children: [
                      const Icon(Icons.schedule_outlined, color: AppTheme.warning, size: 28),
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        _errorMessage!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: AppTheme.warning, fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        'This does not necessarily mean it failed — the server may still '
                        'be working on it. Try again to check; nothing is calculated twice.',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.black54),
                      ),
                    ],
                  ),
                )
              else
                Text(
                  _errorMessage!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppTheme.danger),
                ),
              if (_validationSummary != null && _validationSummary!.invalidCount > 0) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  '${_validationSummary!.invalidCount} row(s) had validation issues.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.black54),
                ),
              ],
              const SizedBox(height: AppSpacing.lg),
              OutlinedButton(onPressed: _run, child: const Text('Try Again')),
              const SizedBox(height: AppSpacing.sm),
              TextButton.icon(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.fact_check_outlined),
                label: const Text('Back to review (correct values)'),
              ),
            ],
            if (_step == _Step.completed) _buildCompletionSummary(context),
          ],
        ),
      ),
    );
  }

  String get _stageThreeLabel {
    if (_step == _Step.failed) return _isTimeout ? 'Still working…' : 'Failed';
    return 'Completed';
  }

  _StageState get _stageThreeState {
    if (_step == _Step.failed) return _isTimeout ? _StageState.timeout : _StageState.error;
    return _stateFor(_Step.completed);
  }

  /// Every figure here comes straight out of the real `calculate-bonus`
  /// response. "Carried forward" are users whose final balance is negative:
  /// nothing is payable for them this period and the balance moves to the
  /// next one. Nothing is sent automatically, so every user is "Pending" right
  /// after calculating.
  Widget _buildCompletionSummary(BuildContext context) {
    final summary = _bonusSummary;
    final results = summary?.results ?? _recoveredResults ?? const <BonusResult>[];
    final totalUsers = summary?.totalInputRecords ?? results.length;
    final payableUsers = summary?.payableUserCount ?? results.where((r) => r.hasPayableBonus).length;
    final totalPayable = summary?.totalPayable ?? results.fold<double>(0, (sum, r) => sum + r.payable);
    final carriedForward = results.where((r) => (r.carryForwardBalance ?? 0) < 0).length;
    final problems = summary?.failedCount ?? 0;

    return Column(
      children: [
        const Icon(Icons.check_circle, color: AppTheme.success, size: 40),
        const SizedBox(height: AppSpacing.sm),
        Text(
          'Calculation complete',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: AppSpacing.lg),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              children: [
                _SummaryRow(label: 'Total users', value: '$totalUsers'),
                _SummaryRow(label: 'Users with a payable bonus', value: '$payableUsers'),
                _SummaryRow(label: 'Total payable bonus', value: Formatters.rupees(totalPayable)),
                _SummaryRow(
                  label: 'Negative balances carried forward',
                  value: '$carriedForward',
                  isLast: problems == 0,
                ),
                if (problems > 0)
                  _SummaryRow(label: 'Rows with problems', value: '$problems', isLast: true),
              ],
            ),
          ),
        ),
        if (problems > 0) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            'Some rows could not be calculated. Go back to the review screen to correct them, '
            'then calculate again.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppTheme.warning),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        ElevatedButton.icon(
          onPressed: () => Navigator.of(context).pushNamedAndRemoveUntil(
            AppRoutes.results,
            (route) => route.isFirst,
            arguments: widget.reportId,
          ),
          icon: const Icon(Icons.list_alt_outlined),
          label: const Text('View Results'),
        ),
      ],
    );
  }

  /// State for the Validating/Calculating rows specifically. A plain
  /// index comparison isn't enough once there's a failure: `_Step.failed`
  /// sorts after both, so without checking [_failedAtStep] a validate
  /// failure would make the *never-run* Calculating row show a green
  /// "done" checkmark too. [_failedAtStep] records exactly which step's
  /// own call actually failed, so a step before it reads "done" (it
  /// really did succeed), that step reads error/timeout, and any step
  /// after it correctly reads "pending" (it never ran).
  _StageState _stateFor(_Step step) {
    if (_step == _Step.failed) {
      final failedAt = _failedAtStep;
      if (failedAt == null) return _StageState.pending;
      if (step.index < failedAt.index) return _StageState.done;
      if (step == failedAt) return _isTimeout ? _StageState.timeout : _StageState.error;
      return _StageState.pending;
    }
    if (_step.index > step.index || _step == _Step.completed) {
      return _StageState.done;
    }
    if (_step == step) return _StageState.active;
    return _StageState.pending;
  }
}

enum _StageState { pending, active, done, error, timeout }

class _StageRow extends StatelessWidget {
  final String label;
  final _StageState state;

  const _StageRow({required this.label, required this.state});

  @override
  Widget build(BuildContext context) {
    Widget icon;
    Color color;
    switch (state) {
      case _StageState.pending:
        color = Colors.black26;
        icon = Icon(Icons.circle_outlined, color: color);
        break;
      case _StageState.active:
        color = AppTheme.primary;
        icon = const SizedBox(
          height: 20,
          width: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
        break;
      case _StageState.done:
        color = AppTheme.success;
        icon = Icon(Icons.check_circle, color: color);
        break;
      case _StageState.error:
        color = AppTheme.danger;
        icon = Icon(Icons.cancel, color: color);
        break;
      case _StageState.timeout:
        color = AppTheme.warning;
        icon = Icon(Icons.schedule_outlined, color: color);
        break;
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Row(
        children: [
          SizedBox(height: 24, width: 24, child: Center(child: icon)),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: state == _StageState.pending ? Colors.black45 : Colors.black87,
                    fontWeight: state == _StageState.active ? FontWeight.w500 : FontWeight.normal,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  final String label;
  final String value;
  final bool isLast;

  const _SummaryRow({required this.label, required this.value, this.isLast = false});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(label, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.black54)),
              Text(value, style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
            ],
          ),
        ),
        if (!isLast) const Divider(height: 1),
      ],
    );
  }
}
