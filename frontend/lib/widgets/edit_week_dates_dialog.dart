import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../models/report_summary.dart';
import '../repositories/report_repository.dart';

/// Lets the admin correct the week start / end dates of a report.
///
/// Only the two dates are sent. The upload time, the results and the Carry Forward PDF are untouched, and the
/// backend refuses (with a reason shown here) only a change that repeats another week's exact dates or would
/// make a saved calculation wrong (overlapping another week is allowed) — so a refusal leaves everything exactly as it was.
///
/// Returns the updated [ReportSummary], or null when cancelled.
Future<ReportSummary?> showEditWeekDatesDialog(
    BuildContext context, ReportSummary report) {
  return showDialog<ReportSummary>(
    context: context,
    barrierDismissible: false,
    builder: (_) => EditWeekDatesDialog(report: report),
  );
}

class EditWeekDatesDialog extends StatefulWidget {
  final ReportSummary report;

  const EditWeekDatesDialog({super.key, required this.report});

  /// Same limit as an upload (kept in step with the backend's MAX_PERIOD_DAYS).
  static const maxDays = 31;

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
  bool _saving = false;
  String? _serverError;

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

  Future<void> _save() async {
    if (_problem != null || !_changed || _saving) return;
    setState(() {
      _saving = true;
      _serverError = null;
    });
    try {
      final updated = await context.read<ReportRepository>().updateReportPeriod(
            widget.report.reportId,
            periodStart: _iso(_start),
            periodEnd: _iso(_end),
          );
      if (mounted) Navigator.of(context).pop(updated);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _serverError = e.userMessage;
      });
    }
  }

  Widget _dateField(String label, DateTime value,
      {required bool start, required Key key}) {
    return OutlinedButton(
      key: key,
      onPressed: _saving ? null : () => _pick(start: start),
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

  @override
  Widget build(BuildContext context) {
    final problem = _problem;
    final unchanged = !_changed;
    return AlertDialog(
      scrollable: true,
      title: const Text('Edit week dates'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Currently ${Formatters.periodLabel(widget.report.periodStart, widget.report.periodEnd)}',
            style: const TextStyle(color: AppTheme.textMuted, fontSize: 13),
          ),
          const SizedBox(height: 12),
          _dateField('Week start', _start,
              start: true, key: const Key('edit-dates-start')),
          const SizedBox(height: 10),
          _dateField('Week end', _end,
              start: false, key: const Key('edit-dates-end')),
          const SizedBox(height: 12),
          if (problem != null)
            Text(problem,
                key: const Key('edit-dates-problem'),
                style: const TextStyle(color: AppTheme.danger, fontSize: 13))
          else
            Text(
              'Only the dates change. The upload time, the results and the Carry Forward PDF stay as they are.'
              '${widget.report.isCompleted ? ' This week is already calculated, so a change that would alter the '
                  'order of weeks or a referral\'s dates is refused.' : ''}',
              style: const TextStyle(color: AppTheme.textMuted, fontSize: 12.5),
            ),
          if (_serverError != null) ...[
            const SizedBox(height: 10),
            Container(
              key: const Key('edit-dates-error'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.danger.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border:
                    Border.all(color: AppTheme.danger.withValues(alpha: 0.25)),
              ),
              child:
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.warning_amber_rounded,
                    size: 18, color: AppTheme.danger),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(_serverError!,
                        style: const TextStyle(
                            fontSize: 13, color: AppTheme.danger))),
              ]),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('edit-dates-save'),
          onPressed: (_saving || unchanged || problem != null) ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Save dates'),
        ),
      ],
    );
  }
}
