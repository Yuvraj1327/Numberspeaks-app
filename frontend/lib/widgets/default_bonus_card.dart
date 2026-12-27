import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../repositories/report_repository.dart';

/// "Default Bonus Fixing": the Global Default Bonus of this admin, with an edit that must be confirmed.
/// The backend is the authority: the amount shown is always the one it returned.
class DefaultBonusCard extends StatefulWidget {
  const DefaultBonusCard({super.key});

  @override
  State<DefaultBonusCard> createState() => _DefaultBonusCardState();
}

class _DefaultBonusCardState extends State<DefaultBonusCard> {
  double? _amount;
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
      final amount = await context.read<ReportRepository>().getGlobalDefaultBonus();
      if (!mounted) return;
      setState(() {
        _amount = amount;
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

  Future<void> _edit() async {
    final current = _amount!;
    final entry = await showDialog<({double value, String? reason})>(
      context: context,
      builder: (_) => _EditGlobalDialog(current: current),
    );
    if (entry == null || !mounted || entry.value == current) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        key: const Key('global-default-confirm'),
        scrollable: true,
        title: const Text('Change the Global Default Bonus?'),
        content: Text(
          'From ${Formatters.rupees(current)} to ${Formatters.rupees(entry.value)}.\n\n'
          'It applies to report weeks calculated from now on. Weeks already calculated and individual '
          'overrides do not change.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: const Text('Cancel')),
          FilledButton(
              key: const Key('global-default-confirm-save'),
              onPressed: () => Navigator.of(dialog).pop(true),
              child: const Text('Confirm')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final saved = await context.read<ReportRepository>().setGlobalDefaultBonus(entry.value, reason: entry.reason);
      if (!mounted) return;
      setState(() {
        _amount = saved;
        _busy = false;
      });
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Global Default Bonus saved: ${Formatters.rupees(saved)}.')));
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Could not save the Global Default Bonus: ${e.userMessage}')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final amount = _amount;
    return Card(
      key: const Key('default-bonus-card'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Default Bonus Fixing', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: AppSpacing.xs),
            const Text(
              'The Global Default Bonus of new report weeks. One user\'s bonus for one week is changed in the '
              'RM Report.',
              style: TextStyle(fontSize: 12.5, color: AppTheme.textMuted),
            ),
            const SizedBox(height: AppSpacing.sm),
            if (_loadError != null) ...[
              Text(_loadError!, style: const TextStyle(fontSize: 12.5, color: AppTheme.danger)),
              TextButton(key: const Key('global-default-retry'), onPressed: _load, child: const Text('Try again')),
            ] else
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: AppSpacing.sm,
                children: [
                  Text(amount == null ? '—' : Formatters.rupees(amount),
                      key: const Key('global-default-amount'),
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                  OutlinedButton.icon(
                    key: const Key('global-default-edit'),
                    onPressed: _busy || amount == null ? null : _edit,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Edit'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _EditGlobalDialog extends StatefulWidget {
  final double current;

  const _EditGlobalDialog({required this.current});

  @override
  State<_EditGlobalDialog> createState() => _EditGlobalDialogState();
}

class _EditGlobalDialogState extends State<_EditGlobalDialog> {
  late final TextEditingController _value = TextEditingController(
      text: widget.current == widget.current.roundToDouble()
          ? widget.current.toStringAsFixed(0)
          : widget.current.toString());
  final TextEditingController _reason = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _value.dispose();
    _reason.dispose();
    super.dispose();
  }

  void _save() {
    final parsed = double.tryParse(_value.text.trim().replaceAll(',', ''));
    if (parsed == null || !parsed.isFinite || parsed < 100 || parsed > 10000000) {
      setState(() => _error = 'Enter an amount of at least ₹100.');
      return;
    }
    final reason = _reason.text.trim();
    Navigator.of(context).pop((value: (parsed * 100).roundToDouble() / 100, reason: reason.isEmpty ? null : reason));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('global-default-dialog'),
      scrollable: true,
      title: const Text('Global Default Bonus'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const Key('global-default-field'),
            controller: _value,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Amount (₹)', errorText: _error),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            key: const Key('global-default-reason'),
            controller: _reason,
            maxLength: 500,
            decoration: const InputDecoration(labelText: 'Reason (optional)', counterText: ''),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(key: const Key('global-default-save'), onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
