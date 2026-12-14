import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../models/date_correction.dart';
import '../models/report_summary.dart';
import '../repositories/report_repository.dart';

/// What the dialog hands back when the dates were saved.
class DateEditOutcome {
  final String newStart;
  final String newEnd;
  final String message;
  const DateEditOutcome(
      {required this.newStart, required this.newEnd, required this.message});
}

/// Smart Date Correction. The admin picks the new week dates and the dialog first asks the server what that
/// would do — it writes nothing yet:
///
///  * a plain correction (no order / referral / figure depends on it) is saved straight away;
///  * otherwise a review step shows the old vs new figures for every affected week, the referrals that switch
///    on or off, and any user who already has coins transferred (those coins are never edited: the difference is
///    recorded as an adjustment). Only "Confirm & recalculate" saves the dates and recalculates the weeks;
///  * a change the server cannot do safely (a repeated period, an uncalculated week in the way) is refused with
///    its reason and nothing changes.
///
/// The upload time is never touched. Returns a [DateEditOutcome], or null when cancelled.
Future<DateEditOutcome?> showEditWeekDatesDialog(
    BuildContext context, ReportSummary report) {
  return showDialog<DateEditOutcome>(
    context: context,
    barrierDismissible: false,
    builder: (_) => EditWeekDatesDialog(report: report),
  );
}

enum _Step { edit, review, done }

class EditWeekDatesDialog extends StatefulWidget {
  final ReportSummary report;

  const EditWeekDatesDialog({super.key, required this.report});

  /// Same limit as an upload (kept in step with the backend's MAX_PERIOD_DAYS).
  static const maxDays = 31;

  /// How many changed users the review lists (the server sends at most 300; the rest are in the history).
  static const maxListed = 50;

  /// The problem with a start/end pair, or null when it is acceptable. Pure, so it is unit-tested.
  static String? validate(DateTime start, DateTime end) {
    if (end.isBefore(start)) {
      return 'The end date must not be before the start date.';
    }
    if (end.difference(start).inDays >= maxDays) {
      return 'A week can span at most $maxDays days.';
    }
    return null;
  }

  @override
  State<EditWeekDatesDialog> createState() => _EditWeekDatesDialogState();
}

class _EditWeekDatesDialogState extends State<EditWeekDatesDialog> {
  late DateTime _start;
  late DateTime _end;
  late final DateTime _originalStart;
  late final DateTime _originalEnd;
  bool _busy = false;
  String? _serverError;
  _Step _step = _Step.edit;
  CorrectionPreview? _preview;
  CorrectionResult? _result;
  String? _firstReportMode; // only asked when clients end up without an earlier report
  bool _incomplete = false; // dates saved, recalculation stopped part-way

  static DateTime _day(String? iso) {
    final d = DateTime.tryParse(iso ?? '');
    final now = DateTime.now();
    return d == null
        ? DateTime(now.year, now.month, now.day)
        : DateTime(d.year, d.month, d.day);
  }

  @override
  void initState() {
    super.initState();
    _originalStart = _start = _day(widget.report.periodStart);
    _originalEnd = _end = _day(widget.report.periodEnd);
  }

  static String _iso(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
  static String _show(DateTime d) => DateFormat('EEE, d MMM y').format(d);
  static String _range(DateTime s, DateTime e) =>
      Formatters.periodLabel(_iso(s), _iso(e));

  bool get _changed => _start != _originalStart || _end != _originalEnd;
  String? get _problem => EditWeekDatesDialog.validate(_start, _end);

  Future<void> _pick({required bool start}) async {
    final current = start ? _start : _end;
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 366)),
      helpText: start ? 'Week start date' : 'Week end date',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _serverError = null;
      _firstReportMode = null;
      if (start) {
        // Moving the start keeps the week's length, so a whole week can be shifted in one step.
        final length = _end.difference(_start);
        _start = picked;
        _end = picked.add(length);
      } else {
        _end = picked;
      }
    });
  }

  void _resetToCurrent() => setState(() {
        _start = _originalStart;
        _end = _originalEnd;
        _serverError = null;
        _firstReportMode = null;
      });

  ReportRepository get _repo => context.read<ReportRepository>();

  String _message(ApiException e) => e.userMessage;

  /// Asks the server what the new dates would do (nothing is written), then either saves a plain correction
  /// or moves to the review step.
  Future<void> _check() async {
    if (_problem != null || !_changed || _busy) return;
    setState(() {
      _busy = true;
      _serverError = null;
    });
    try {
      final preview = await _repo.previewReportPeriod(
        widget.report.reportId,
        periodStart: _iso(_start),
        periodEnd: _iso(_end),
        firstReportMode: _firstReportMode,
      );
      if (!mounted) return;
      if (preview.blocked) {
        setState(() {
          _busy = false;
          _serverError = preview.blockers.map((b) => b.message).join('\n');
        });
        return;
      }
      if (!preview.needsConfirmation) {
        await _apply(preview, confirm: false);
        return;
      }
      setState(() {
        _busy = false;
        _preview = preview;
        _step = _Step.review;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _serverError = _message(e);
      });
    }
  }

  Future<void> _apply(CorrectionPreview preview, {required bool confirm}) async {
    setState(() {
      _busy = true;
      _serverError = null;
    });
    try {
      final result = await _repo.applyReportPeriod(
        widget.report.reportId,
        periodStart: _iso(_start),
        periodEnd: _iso(_end),
        confirm: confirm,
        token: preview.token,
        firstReportMode: _firstReportMode,
      );
      if (!mounted) return;
      if (!confirm) {
        Navigator.of(context).pop(_outcome(
            result.message ?? 'Week dates updated to ${_range(_start, _end)}.'));
        return;
      }
      setState(() {
        _busy = false;
        _result = result;
        _step = _Step.done;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (e.errorCode == 'recalculation_incomplete') _incomplete = true;
        _serverError = _message(e);
        if (e.errorCode == 'preview_stale') {
          _step = _Step.edit; // the figures moved under the admin: review again
        }
      });
    }
  }

  DateEditOutcome _outcome(String message) => DateEditOutcome(
      newStart: _iso(_start), newEnd: _iso(_end), message: message);

  // --- building blocks ---------------------------------------------------------------------------------

  Widget _dateField(String label, DateTime value,
      {required bool start, required Key key}) {
    return OutlinedButton(
      key: key,
      onPressed: _busy ? null : () => _pick(start: start),
      style: OutlinedButton.styleFrom(
        alignment: Alignment.centerLeft,
        minimumSize: const Size(double.infinity, 56),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      ),
      child: Row(children: [
        const Icon(Icons.calendar_today_outlined, size: 18),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: const TextStyle(
                      fontSize: 11.5, color: AppTheme.textMuted)),
              Text(_show(value),
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ]),
    );
  }

  Widget _box(Key key, IconData icon, Color color, Widget child) => Container(
        key: key,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.25)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(child: child),
        ]),
      );

  Widget _errorBox() => _box(
        const Key('edit-dates-error'),
        Icons.warning_amber_rounded,
        AppTheme.danger,
        Text(_serverError!,
            style: const TextStyle(fontSize: 13, color: AppTheme.danger)),
      );

  /// "Current" and "New" side by side, so what will be saved is never in doubt.
  Widget _currentVsNew() {
    Widget line(Key key, String caption, String value, {bool strong = false}) =>
        Row(children: [
          SizedBox(
              width: 58,
              child: Text(caption,
                  style: const TextStyle(
                      fontSize: 12.5, color: AppTheme.textMuted))),
          Expanded(
              child: Text(value,
                  key: key,
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
                      color: strong ? AppTheme.blue : AppTheme.textStrong))),
        ]);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.surfaceMuted,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(children: [
        line(const Key('edit-dates-current'), 'Current',
            Formatters.periodLabel(widget.report.periodStart, widget.report.periodEnd)),
        const SizedBox(height: 4),
        line(const Key('edit-dates-new'), 'New', _changed ? _range(_start, _end) : 'not changed yet',
            strong: _changed),
      ]),
    );
  }

  String _money(double? v) => v == null ? '—' : Formatters.amount(v);
  String _coins(double? v) => v == null ? '—' : Formatters.points(v);

  Widget _fromTo(String caption, double? from, double? to, String Function(double?) fmt) {
    final changed = (from ?? 0) != (to ?? 0) || (from == null) != (to == null);
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(children: [
        Expanded(
            child: Text(caption,
                style: const TextStyle(fontSize: 12, color: AppTheme.textMuted))),
        Text(fmt(from),
            style: const TextStyle(fontSize: 12.5, color: AppTheme.textMuted)),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 4),
          child: Icon(Icons.arrow_forward, size: 12, color: AppTheme.textMuted),
        ),
        Text(fmt(to),
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: changed ? FontWeight.w700 : FontWeight.w500,
                color: changed ? AppTheme.textStrong : AppTheme.textMuted)),
      ]),
    );
  }

  // --- the three steps ----------------------------------------------------------------------------------

  Widget _editBody() {
    final problem = _problem;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _currentVsNew(),
        const SizedBox(height: 12),
        _dateField('Week start', _start,
            start: true, key: const Key('edit-dates-start')),
        const SizedBox(height: 10),
        _dateField('Week end', _end,
            start: false, key: const Key('edit-dates-end')),
        if (_changed)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('edit-dates-reset'),
              onPressed: _busy ? null : _resetToCurrent,
              child: const Text('Reset to current dates'),
            ),
          ),
        const SizedBox(height: 8),
        if (problem != null)
          Text(problem,
              key: const Key('edit-dates-problem'),
              style: const TextStyle(color: AppTheme.danger, fontSize: 13))
        else
          const Text(
            'Only the dates change. The upload time and the Carry Forward PDF stay as they are. If the new dates '
            'change the week order or a referral, you will see the old and new figures first and decide.',
            style: TextStyle(color: AppTheme.textMuted, fontSize: 12.5),
          ),
        if (_serverError != null) ...[
          const SizedBox(height: 10),
          _errorBox(),
        ],
      ],
    );
  }

  Widget _reviewBody() {
    final p = _preview!;
    final listed = p.userChanges.take(EditWeekDatesDialog.maxListed).toList();
    return Column(
      key: const Key('date-impact'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _currentVsNew(),
        const SizedBox(height: 10),
        if (p.orderChanged)
          _bullet(Icons.swap_vert, 'Week order changes: this week moves past ${p.movedPast.join(', ')}. '
              'Each week from there on is measured against a different previous week.'),
        for (final r in p.referralChanges)
          _bullet(
              Icons.people_alt_outlined,
              r.removed
                  ? 'Referral ${r.referrerName ?? '?'} → ${r.referredName ?? '?'} stops counting for this week.'
                  : 'Referral ${r.referrerName ?? '?'} → ${r.referredName ?? '?'} starts counting for this week.'),
        if (p.firstReportChoice?.required ?? false) _firstReportChooser(p.firstReportChoice!),
        if (!p.needsFirstReportChoice) ...[
          const SizedBox(height: 6),
          Text(
              '${p.affectedReports.length} week${p.affectedReports.length == 1 ? '' : 's'} will be recalculated, oldest first:',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          for (final r in p.affectedReports)
            Padding(
              key: Key('impact-week-${r.reportId}'),
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                Expanded(
                    child: Text(r.isMoved ? '${r.label} (this week)' : r.label,
                        style: const TextStyle(fontSize: 13))),
                Text('${_money(r.oldTotalPayable)} → ${_money(r.newTotalPayable)}',
                    style: const TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w600)),
              ]),
            ),
          const Padding(
            padding: EdgeInsets.only(top: 2, bottom: 6),
            child: Text('Total payable per week, old → new.',
                style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted)),
          ),
          if (p.transferredUsersAffected > 0)
            _box(
              const Key('impact-transfer-warning'),
              Icons.account_balance_wallet_outlined,
              AppTheme.warning,
              Text(
                '${p.transferredUsersAffected} user${p.transferredUsersAffected == 1 ? '' : 's'} already '
                'ha${p.transferredUsersAffected == 1 ? 's' : 've'} coins transferred and their bonus changes. The '
                'transferred amounts are NOT edited; the difference is recorded as an adjustment.',
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
          const SizedBox(height: 8),
          Text(
              p.userChangesTotal == 0
                  ? 'No user\'s figures change.'
                  : '${p.userChangesTotal} user figure${p.userChangesTotal == 1 ? '' : 's'} change'
                      '${p.userChangesTotal > listed.length ? ' (showing ${listed.length}; all are saved in the history)' : ''}:',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          for (final (i, c) in listed.indexed) _changeCard(c, i),
        ],
        if (_serverError != null) ...[
          const SizedBox(height: 10),
          _errorBox(),
        ],
      ],
    );
  }

  Widget _bullet(IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 16, color: AppTheme.blue),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
        ]),
      );

  Widget _firstReportChooser(FirstReportChoice c) {
    return Container(
      key: const Key('first-report-choice'),
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.warning.withValues(alpha: 0.3)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
            '${c.userCount} client${c.userCount == 1 ? '' : 's'} in ${c.reportLabel ?? 'a week'} would have no earlier '
            'report. Choose how to treat them:',
            style: const TextStyle(fontSize: 13)),
        RadioGroup<String>(
          groupValue: _firstReportMode,
          onChanged: (v) => setState(() => _firstReportMode = v),
          child: const Column(children: [
            RadioListTile<String>(
              key: Key('mode-baseline'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: 'baseline',
              title: Text('Baseline: save the totals, no bonus', style: TextStyle(fontSize: 13)),
            ),
            RadioListTile<String>(
              key: Key('mode-calculate'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: 'calculate',
              title: Text('Calculate on the full total', style: TextStyle(fontSize: 13)),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _changeCard(UserChange c, int i) {
    return Container(
      key: Key('impact-user-$i'),
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.hasTransfer ? AppTheme.warning.withValues(alpha: 0.07) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            color: c.hasTransfer ? AppTheme.warning.withValues(alpha: 0.35) : AppTheme.hairline),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: Text(c.userName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700))),
          Text(c.weekLabel,
              style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted)),
        ]),
        _fromTo('Weekly P/L', c.oldWeekly, c.newWeekly, _money),
        _fromTo('Previous balance', c.oldPrevious, c.newPrevious, _money),
        _fromTo('Referral bonus', c.oldReferral, c.newReferral, _money),
        _fromTo('Payable', c.oldPayable, c.newPayable, _money),
        _fromTo('T.B (coins)', c.oldTotal, c.newTotal, _coins),
        if (c.hasTransfer)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Transferred ${_coins(c.actualTransferred)} — stays as recorded. '
              'Adjustment to record: ${c.adjustmentRequired! > 0 ? '+' : ''}${_coins(c.adjustmentRequired)}',
              key: Key('impact-adjustment-$i'),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
      ]),
    );
  }

  Widget _doneBody() {
    final r = _result!;
    return Column(
      key: const Key('date-result'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _box(const Key('date-result-message'), Icons.check_circle_outline,
            AppTheme.success, Text(r.message ?? 'Dates saved.', style: const TextStyle(fontSize: 13))),
        if (r.adjustments.isNotEmpty) ...[
          const SizedBox(height: 10),
          const Text('Adjustments to make (recorded; transferred coins were not changed):',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          for (final (i, a) in r.adjustments.indexed)
            Padding(
              key: Key('result-adjustment-$i'),
              padding: const EdgeInsets.only(top: 6),
              child: Row(children: [
                Expanded(
                    child: Text('${a.userName} · ${a.weekLabel}',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5))),
                Text('${a.adjustment > 0 ? '+' : ''}${Formatters.points(a.adjustment)}',
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
              ]),
            ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final canConfirm = !_busy &&
        _step == _Step.review &&
        preview != null &&
        (!preview.needsFirstReportChoice) &&
        !_incomplete;
    final needsMode = preview?.needsFirstReportChoice ?? false;

    final List<Widget> actions;
    switch (_step) {
      case _Step.edit:
        actions = [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('edit-dates-save'),
            onPressed: (_busy || !_changed || _problem != null) ? null : _check,
            child: _busy ? _spinner() : const Text('Save dates'),
          ),
        ];
      case _Step.review:
        actions = [
          TextButton(
            key: const Key('edit-dates-back'),
            onPressed: _busy || _incomplete
                ? null
                : () => setState(() {
                      _step = _Step.edit;
                      _serverError = null;
                    }),
            child: const Text('Back'),
          ),
          if (_incomplete)
            FilledButton(
              key: const Key('edit-dates-close'),
              onPressed: () => Navigator.of(context).pop(_outcome(
                  'Dates saved, but the recalculation stopped. Calculate the reopened weeks, oldest first.')),
              child: const Text('Close'),
            )
          else if (needsMode)
            FilledButton(
              key: const Key('edit-dates-review'),
              onPressed: (_busy || _firstReportMode == null) ? null : _check,
              child: _busy ? _spinner() : const Text('Review'),
            )
          else
            FilledButton(
              key: const Key('edit-dates-confirm'),
              onPressed: canConfirm ? () => _apply(preview, confirm: true) : null,
              child: _busy ? _spinner() : const Text('Confirm & recalculate'),
            ),
        ];
      case _Step.done:
        actions = [
          FilledButton(
            key: const Key('edit-dates-done'),
            onPressed: () => Navigator.of(context).pop(_outcome(
                _result?.message ?? 'Dates saved and the affected weeks were recalculated.')),
            child: const Text('Done'),
          ),
        ];
    }

    return AlertDialog(
      scrollable: true,
      insetPadding: _step == _Step.edit
          ? const EdgeInsets.symmetric(horizontal: 40, vertical: 24)
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(switch (_step) {
        _Step.edit => 'Edit week dates',
        _Step.review => 'Review changes',
        _Step.done => 'Dates updated',
      }),
      content: switch (_step) {
        _Step.edit => _editBody(),
        _Step.review => _reviewBody(),
        _Step.done => _doneBody(),
      },
      actions: actions,
    );
  }

  Widget _spinner() => const SizedBox(
      width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2));
}
