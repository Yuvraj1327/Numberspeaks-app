import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/file_download.dart';
import '../core/formatters.dart';
import '../models/rm_surplus.dart';
import '../models/user_table.dart';
import '../repositories/report_repository.dart';

/// RM Report widgets: the surplus breakdown of one user, the Default Bonus editor and the Transferable Bonus
/// preview / PDF. Nothing here changes a bonus figure; the PDF never marks a bonus as transferred.

const Color kSurplusColor = Color(0xFF6A4FD1);

String _flagText(String flag) => switch (flag) {
      'negative_actual_as_bonus' =>
        'Actual Bonus is negative: a bonus given to a winner. Its amount counts as the Actual Bonus for the surplus.',
      'new_user_zero_opening' => 'New user (not in the master SURPLUS, first seen after it): opening surplus starts at 0.',
      'baseline_week' => 'First-report baseline week: no bonus was generated, so the full Default Bonus is added.',
      _ => flag,
    };

/// The ledger of ONE user in ONE week, step by step. [onEditDefault] shows the "Edit Default Bonus" button.
Future<void> showSurplusBreakdown(
  BuildContext context,
  UserTableRow row, {
  Future<void> Function()? onEditDefault,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheet) => _SurplusBreakdown(row: row, onEditDefault: onEditDefault),
  );
}

class _SurplusBreakdown extends StatelessWidget {
  final UserTableRow row;
  final Future<void> Function()? onEditDefault;

  const _SurplusBreakdown({required this.row, this.onEditDefault});

  @override
  Widget build(BuildContext context) {
    String money(double? v) => v == null ? '—' : Formatters.rupees(v);

    Widget line(String key, String label, String value, {bool strong = false, String? hint}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(children: [
            Expanded(
              child: Text(label,
                  style: TextStyle(
                      fontSize: strong ? 14.5 : 13.5,
                      fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
                      color: strong ? null : AppTheme.textMuted)),
            ),
            if (hint != null) Text('$hint  ', style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted)),
            Text(value,
                key: Key(key),
                style: TextStyle(
                    fontSize: strong ? 16 : 14.5,
                    fontWeight: FontWeight.w600,
                    color: strong ? kSurplusColor : null)),
          ]),
        );

    final why = LedgerStatus.explain(row.surplusStatus);
    return Padding(
      padding: EdgeInsets.fromLTRB(
          AppSpacing.md, 0, AppSpacing.md, AppSpacing.md + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(
          key: const Key('surplus-breakdown'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(row.username, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            const Text('Running surplus ledger for this week',
                style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            const SizedBox(height: AppSpacing.sm),
            line('bd-opening', 'Opening Surplus', money(row.openingSurplus), hint: 'last week\'s closing'),
            line('bd-default', 'Default Bonus', money(row.defaultBonus), hint: row.defaultBonusEdited ? 'edited' : null),
            line('bd-actual', 'Actual Bonus', money(row.actualBonus), hint: 'this week\'s bonus'),
            const Divider(height: AppSpacing.md),
            line('bd-addition', 'Surplus Addition', money(row.surplusAddition), hint: 'MAX(default − actual, 0)'),
            line('bd-closing', 'Closing Surplus', money(row.closingSurplus), strong: true),
            if (why.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(why, key: const Key('bd-status'), style: const TextStyle(fontSize: 12.5, color: Colors.deepOrange)),
              ),
            for (final f in row.ledgerFlags)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(_flagText(f), style: const TextStyle(fontSize: 12, color: AppTheme.textMuted)),
              ),
            const SizedBox(height: AppSpacing.sm),
            const Text(
              'This surplus is a separate record. It is not added to, or deducted from, Personal Bonus, Referral '
              'Bonus, the Win/Loss carry-forward or Final Payable.',
              style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
            ),
            if (onEditDefault != null && row.hasSnapshot) ...[
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton.icon(
                key: const Key('bd-edit-default'),
                onPressed: () {
                  Navigator.of(context).pop();
                  onEditDefault!();
                },
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('Edit Default Bonus'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Asks for a new Default Bonus for one user and week. Returns the value (and an optional reason), or null.
Future<({double value, String? reason})?> showEditDefaultBonusDialog(BuildContext context, UserTableRow row) {
  return showDialog<({double value, String? reason})>(
    context: context,
    builder: (_) => _EditDefaultDialog(row: row),
  );
}

class _EditDefaultDialog extends StatefulWidget {
  final UserTableRow row;

  const _EditDefaultDialog({required this.row});

  @override
  State<_EditDefaultDialog> createState() => _EditDefaultDialogState();
}

class _EditDefaultDialogState extends State<_EditDefaultDialog> {
  late final TextEditingController _value =
      TextEditingController(text: _plain(widget.row.defaultBonus ?? 100));
  final TextEditingController _reason = TextEditingController();
  String? _error;

  static String _plain(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  @override
  void dispose() {
    _value.dispose();
    _reason.dispose();
    super.dispose();
  }

  void _save() {
    final parsed = double.tryParse(_value.text.trim().replaceAll(',', ''));
    if (parsed == null || parsed < 100 || parsed > 10000000) {
      setState(() => _error = 'The Default Bonus is at least ₹100.');
      return;
    }
    final rounded = (parsed * 100).roundToDouble() / 100;
    Navigator.of(context).pop((value: rounded, reason: _reason.text.trim().isEmpty ? null : _reason.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('edit-default-dialog'),
      scrollable: true,
      title: Text('Default Bonus — ${widget.row.username}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Only this user and this week change. Actual Bonus and the bonus calculation are not touched; '
            'the surplus of this and the following weeks of this user follows.',
            style: TextStyle(fontSize: 12.5, color: AppTheme.textMuted),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            key: const Key('default-bonus-field'),
            controller: _value,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Default Bonus (₹)', errorText: _error),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            key: const Key('default-bonus-reason'),
            controller: _reason,
            decoration: const InputDecoration(labelText: 'Reason (optional)'),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(key: const Key('default-bonus-save'), onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

/// The Transferable Bonus report: a preview of who is in it, then the PDF. Generating it records a document
/// and never marks any bonus as transferred.
Future<void> showTransferablePreview(BuildContext context, String reportId) {
  return showDialog<void>(
    context: context,
    builder: (_) => _TransferableDialog(reportId: reportId),
  );
}

class _TransferableDialog extends StatefulWidget {
  final String reportId;

  const _TransferableDialog({required this.reportId});

  @override
  State<_TransferableDialog> createState() => _TransferableDialogState();
}

class _TransferableDialogState extends State<_TransferableDialog> {
  TransferablePreview? _preview;
  String? _error;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await context.read<ReportRepository>().getTransferablePreview(widget.reportId);
      if (mounted) setState(() => _preview = p);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.userMessage);
    }
  }

  Future<void> _generate() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final pdf = await context.read<ReportRepository>().generateTransferablePdf(widget.reportId);
      if (!mounted) return;
      final saved = await saveBytesAs(context, bytes: pdf.bytes, fileName: pdf.fileName, allowedExtension: 'pdf');
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = saved
            ? (pdf.reissued
                ? 'Same content as export #${pdf.exportNumber}: that document was issued again.'
                : 'Export #${pdf.exportNumber} saved.')
            : null;
      });
      _load(); // the "identical to the previous export" note
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.userMessage;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _preview;
    final dates = p == null ? '' : Formatters.periodLabel(p.periodStart, p.periodEnd);
    return AlertDialog(
      key: const Key('transferable-dialog'),
      title: const Text('Transferable Bonus'),
      content: SizedBox(
        width: 460,
        child: _error != null
            ? Text(_error!, key: const Key('transferable-error'))
            : p == null
                ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(p.weekLabel ?? dates, key: const Key('transferable-week'), style: const TextStyle(fontWeight: FontWeight.w600)),
                      if (p.periodStart != null) Text(dates, style: const TextStyle(fontSize: 12.5, color: AppTheme.textMuted)),
                      const SizedBox(height: AppSpacing.sm),
                      if (p.lines.isEmpty)
                        const Text('No users are ticked in this week\'s table. Tick the users to include.',
                            key: Key('transferable-empty'))
                      else
                        Flexible(
                          child: Container(
                            constraints: const BoxConstraints(maxHeight: 280),
                            decoration: BoxDecoration(
                              border: Border.all(color: AppTheme.navy.withValues(alpha: 0.1)),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: ListView.separated(
                              key: const Key('transferable-lines'),
                              shrinkWrap: true,
                              itemCount: p.lines.length,
                              separatorBuilder: (_, __) => Divider(height: 1, color: AppTheme.navy.withValues(alpha: 0.07)),
                              itemBuilder: (_, i) => Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                child: Row(children: [
                                  Expanded(child: Text(p.lines[i].username, overflow: TextOverflow.ellipsis)),
                                  Text(Formatters.rupees(p.lines[i].defaultBonus),
                                      style: const TextStyle(fontWeight: FontWeight.w600)),
                                ]),
                              ),
                            ),
                          ),
                        ),
                      const SizedBox(height: AppSpacing.sm),
                      Row(children: [
                        Text('${p.userCount} user${p.userCount == 1 ? '' : 's'}',
                            key: const Key('transferable-count'), style: const TextStyle(color: AppTheme.textMuted)),
                        const Spacer(),
                        const Text('Grand total  ', style: TextStyle(color: AppTheme.textMuted)),
                        Text(Formatters.rupees(p.totalAmount),
                            key: const Key('transferable-total'),
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: kSurplusColor)),
                      ]),
                      if (p.skippedUntickedCount > 0)
                        Text('${p.skippedUntickedCount} ticked user(s) have no figures this week and are left out.',
                            style: const TextStyle(fontSize: 12, color: Colors.deepOrange)),
                      if (p.identicalToPrevious && p.previousExportNumber != null)
                        Text('Identical to export #${p.previousExportNumber}: generating again re-issues that same document.',
                            key: const Key('transferable-identical'),
                            style: const TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                      const SizedBox(height: AppSpacing.sm),
                      const Text(
                        'Generating the PDF does not mark any bonus as transferred. Record transfers separately.',
                        key: Key('transferable-note'),
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                      ),
                      if (_message != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(_message!, key: const Key('transferable-message'), style: const TextStyle(fontSize: 12.5, color: Colors.green)),
                        ),
                    ],
                  ),
      ),
      actions: [
        TextButton(key: const Key('transferable-close'), onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
        FilledButton.icon(
          key: const Key('transferable-generate'),
          onPressed: (p == null || p.lines.isEmpty || _busy) ? null : _generate,
          icon: _busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.picture_as_pdf_outlined, size: 18),
          label: const Text('Generate PDF'),
        ),
      ],
    );
  }
}
