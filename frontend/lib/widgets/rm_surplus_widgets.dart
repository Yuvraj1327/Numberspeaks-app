import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import '../core/formatters.dart';
import 'info_tip.dart';
import '../models/rm_surplus.dart';
import '../models/user_table.dart';

/// RM Report widgets: the surplus breakdown of one user, and the Default Bonus editor.

const Color kSurplusColor = Color(0xFF6A4FD1);

String _flagText(String flag) => switch (flag) {
      'negative_actual_as_bonus' =>
        'Actual Bonus is negative: a bonus given to a winner. Its amount counts as the Actual Bonus for the surplus.',
      'new_user_zero_opening' => 'New user (not in the master SURPLUS, first seen after it): opening surplus starts at 0.',
      'baseline_week' => 'First-report baseline week: no bonus was generated, so the full Default Bonus is added.',
      'not_approved' => 'Bonus not approved this week: nothing is added and the opening surplus carries over.',
      _ => flag,
    };

/// Where a user's effective Default Bonus of a week comes from.
String defaultBonusSource(bool overridden) => overridden ? 'Individual Override' : 'Global Default';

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

    // With very large text a line does not fit side by side: the hint and amount move under the label.
    final stacked = MediaQuery.textScalerOf(context).scale(1) > 1.5;
    // The hint never takes more than this, so a long label still fits beside it (the hint wraps).
    final hintWidth = MediaQuery.sizeOf(context).width * 0.34;
    Widget line(String key, String label, String value, {bool strong = false, String? hint, String? info}) {
      final name = Row(children: [
        Flexible(
          child: Text(label,
              textWidthBasis: TextWidthBasis.longestLine, // keeps the icon beside the words when they wrap
              style: TextStyle(
                  fontSize: strong ? 14.5 : 13.5,
                  fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
                  color: strong ? null : AppTheme.textMuted)),
        ),
        if (info != null) InfoTip(info),
      ]);
      final why = hint == null ? null : Text('$hint  ', style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted));
      final amount = Text(value,
          key: Key(key),
          style: TextStyle(
              fontSize: strong ? 16 : 14.5, fontWeight: FontWeight.w600, color: strong ? kSurplusColor : null));
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: stacked
            ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                name,
                Wrap(alignment: WrapAlignment.spaceBetween, children: [why ?? const SizedBox.shrink(), amount]),
              ])
            : Row(children: [
                Expanded(child: name),
                if (why != null) ConstrainedBox(constraints: BoxConstraints(maxWidth: hintWidth), child: why),
                amount,
              ]),
      );
    }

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
            line('bd-opening', rmSurplusOpeningLabel, money(row.openingSurplus),
                hint: 'last week\'s closing', info: rmSurplusOpeningInfo),
            line('bd-default', 'Default Bonus', money(row.defaultBonus), hint: defaultBonusSource(row.defaultBonusEdited)),
            line('bd-actual', 'Actual Bonus', money(row.actualBonus), hint: 'this week\'s bonus'),
            const Divider(height: AppSpacing.md),
            line('bd-addition', 'Surplus Addition', money(row.surplusAddition),
                hint: row.ledgerFlags.contains('not_approved') ? 'not approved' : 'MAX(default − actual, 0)'),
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
