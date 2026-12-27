import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../models/rm_surplus.dart';
import '../repositories/report_repository.dart';

/// "Bonus Approval Rule": from which week only approved bonuses count. It is switched on only after the admin has
/// seen the old and new Closing Surplus of every affected week.
class ApprovalRuleCard extends StatefulWidget {
  const ApprovalRuleCard({super.key});

  @override
  State<ApprovalRuleCard> createState() => _ApprovalRuleCardState();
}

class _ApprovalRuleCardState extends State<ApprovalRuleCard> {
  String? _startsOn;
  String? _loadError;
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _loadError = null;
    });
    try {
      final value = await context.read<ReportRepository>().getApprovalRule();
      if (!mounted) return;
      setState(() {
        _startsOn = value;
        _busy = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = e.userMessage;
        _busy = false;
      });
    }
  }

  Future<void> _save(String? value) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final saved = await context.read<ReportRepository>().setApprovalRule(value);
      if (!mounted) return;
      setState(() => _startsOn = saved);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(saved == null ? 'Approval rule switched off.' : 'Approval rule applies from $saved.')));
    } on ApiException catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Could not save the approval rule: ${e.userMessage}')));
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _choose() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.tryParse(_startsOn ?? '') ?? now,
      firstDate: DateTime(2025),
      lastDate: now.add(const Duration(days: 366)),
      helpText: 'Weeks starting on or after',
    );
    if (picked == null || !mounted) return;
    final date = '${picked.year}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    final List<ApprovalWeekPreview> weeks;
    try {
      weeks = await context.read<ReportRepository>().previewApprovalRule(date);
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not prepare the preview: ${e.userMessage}')));
      if (mounted) setState(() => _busy = false);
      return;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    final ok = await showDialog<bool>(context: context, builder: (_) => _PreviewDialog(date: date, weeks: weeks));
    if (ok == true && mounted) await _save(date);
  }

  Future<void> _switchOff() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: const Text('Switch the approval rule off?'),
        content: const Text('The Default Bonus counts towards the surplus for every user again, approved or not.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: const Text('Cancel')),
          FilledButton(
              key: const Key('approval-rule-off-yes'),
              onPressed: () => Navigator.of(dialog).pop(true),
              child: const Text('Switch off')),
        ],
      ),
    );
    if (ok == true && mounted) await _save(null);
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Bonus Approval Rule', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: AppSpacing.xs),
            const Text('A Default Bonus adds to the surplus only when its checkbox is ticked in the RM Report.',
                style: TextStyle(fontSize: 12.5, color: AppTheme.textMuted)),
            const SizedBox(height: AppSpacing.sm),
            if (_loadError != null) ...[
              Text(_loadError!, style: const TextStyle(fontSize: 12.5, color: AppTheme.danger)),
              TextButton(onPressed: _load, child: const Text('Try again')),
            ] else ...[
              Text(
                  _busy && _startsOn == null
                      ? '…'
                      : _startsOn == null
                          ? 'Not switched on'
                          : 'Applies to weeks from $_startsOn',
                  key: const Key('approval-rule-state'),
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              Wrap(spacing: AppSpacing.xs, children: [
                TextButton(
                    key: const Key('approval-rule-set'),
                    onPressed: _busy ? null : _choose,
                    child: const Text('Choose start week')),
                if (_startsOn != null)
                  TextButton(
                      key: const Key('approval-rule-off'),
                      onPressed: _busy ? null : _switchOff,
                      child: const Text('Switch off')),
              ]),
            ],
          ],
        ),
      ),
    );
  }
}

class _PreviewDialog extends StatelessWidget {
  final String date;
  final List<ApprovalWeekPreview> weeks;

  const _PreviewDialog({required this.date, required this.weeks});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('approval-preview'),
      scrollable: true,
      title: Text('Start the rule on $date?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (weeks.isEmpty)
            const Text('No calculated week changes. The rule applies to weeks calculated from now on.')
          else
            const Text('Total Closing Surplus, old → new:'),
          for (final w in weeks)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(w.weekLabel, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text('${Formatters.rupees(w.oldClosingTotal)} → ${Formatters.rupees(w.newClosingTotal)}'),
                Text('${w.approved} approved, ${w.notApproved} not approved, ${w.changedUsers} users change',
                    style: const TextStyle(fontSize: 12, color: AppTheme.textMuted)),
              ]),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        FilledButton(
            key: const Key('approval-preview-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Apply')),
      ],
    );
  }
}
