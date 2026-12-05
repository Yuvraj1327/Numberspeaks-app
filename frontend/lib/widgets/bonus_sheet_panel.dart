import 'package:flutter/material.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../models/bonus_result.dart';

/// The bonus-sheet breakdown of one client for one week, plus the LR Bonus ledger:
///
///   Own L.B  |  Total R.B  |  Total bonus (T.B)            <- calculated, whole coins
///   Referral-wise R.B (one line per R.N)
///   Previous LR bonus | LR surplus | Coins transferred      <- the separate LR ledger
///   Warnings: sheet-vs-calculated differences, missing data
///
/// The calculation never runs here: every number comes from the backend. The only thing the
/// admin edits is [onEditLr] (the coins actually transferred, and a manual Previous LR Bonus);
/// pass null for a read-only panel.
class BonusSheetPanel extends StatelessWidget {
  final BonusResult result;
  final VoidCallback? onEditLr;

  /// Whether the referral-wise lines start expanded.
  final bool expandReferrals;

  const BonusSheetPanel({
    super.key,
    required this.result,
    this.onEditLr,
    this.expandReferrals = false,
  });

  static String coins(double? value) => value == null ? '—' : Formatters.points(value);

  static String sourceNote(String? source) {
    switch (source) {
      case 'manual':
        return 'entered by you';
      case 'ledger':
        return "last week's T.B";
      case 'missing':
        return 'no entry last week';
      case 'none':
        return 'first report';
      default:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = result;
    if (!r.hasSheetBonus) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          _tile('OWN L.B', coins(r.ownLb), color: _signColor(r.ownLb), sub: _sheetSub('sheet', r.sourceOwnLb)),
          const SizedBox(width: AppSpacing.xs),
          _tile('TOTAL R.B', coins(r.totalRb), color: _signColor(r.totalRb), sub: _sheetSub('sheet', r.sourceTotalRb)),
          const SizedBox(width: AppSpacing.xs),
          _tile('TOTAL BONUS (T.B)', coins(r.totalBonus),
              color: AppTheme.primary, strong: true, sub: _sheetSub('sheet', r.sourceTotalBonus)),
        ]),
        if (r.referralLines.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xs),
          _referrals(context, r),
        ],
        if (r.hasLrLedger) ...[
          const SizedBox(height: AppSpacing.xs),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _tile('PREVIOUS LR BONUS', coins(r.previousLrBonus), sub: sourceNote(r.previousLrSource)),
            const SizedBox(width: AppSpacing.xs),
            _tile('LR BONUS SURPLUS', coins(r.lrSurplus),
                color: (r.lrSurplus ?? 0) > 0 ? AppTheme.warning : null, sub: 'MAX(previous − T.B, 0)'),
            const SizedBox(width: AppSpacing.xs),
            _transferredTile(context, r),
          ]),
        ],
        if (r.allFlags.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xs),
          _flags(r.allFlags),
        ],
      ],
    );
  }

  static Color? _signColor(double? v) {
    if (v == null || v == 0) return null;
    return v > 0 ? AppTheme.success : AppTheme.danger;
  }

  static String? _sheetSub(String label, double? value) => value == null ? null : '$label ${coins(value)}';

  Widget _tile(String label, String value, {Color? color, bool strong = false, String? sub, Widget? trailing}) {
    final tint = color ?? Colors.black54;
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: tint.withValues(alpha: strong ? 0.12 : 0.07),
          borderRadius: BorderRadius.circular(10),
          border: strong ? Border.all(color: tint.withValues(alpha: 0.5)) : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: 0.3, color: AppTheme.textMuted),
            ),
            const SizedBox(height: 2),
            Row(children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    value,
                    style: TextStyle(
                      fontSize: strong ? 18 : 15,
                      fontWeight: strong ? FontWeight.w900 : FontWeight.w800,
                      color: color,
                    ),
                  ),
                ),
              ),
              if (trailing != null) trailing,
            ]),
            if (sub != null && sub.isNotEmpty)
              Text(sub,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10, color: AppTheme.textMuted)),
          ],
        ),
      ),
    );
  }

  Widget _transferredTile(BuildContext context, BonusResult r) {
    final recorded = r.actualTransferred != null;
    return _tile(
      'COINS TRANSFERRED',
      recorded ? coins(r.actualTransferred) : 'Not recorded',
      color: recorded ? AppTheme.blue : Colors.black38,
      sub: recorded ? 'entered by you' : 'enter what you sent',
      trailing: onEditLr == null
          ? null
          : IconButton(
              key: const Key('edit-lr-transfer'),
              tooltip: 'Record coins transferred',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              icon: const Icon(Icons.edit_outlined, size: 18, color: AppTheme.blue),
              onPressed: onEditLr,
            ),
    );
  }

  Widget _referrals(BuildContext context, BonusResult r) {
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(color: AppTheme.hairline),
          borderRadius: BorderRadius.circular(10),
        ),
        child: ExpansionTile(
          key: PageStorageKey('referrals-${r.bonusResultId}'),
          initiallyExpanded: expandReferrals,
          dense: true,
          tilePadding: const EdgeInsets.symmetric(horizontal: 10),
          childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
          title: Text(
            'Referral-wise R.B (${r.referralLines.length})',
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
          ),
          children: [for (final line in r.referralLines) _referralRow(line)],
        ),
      ),
    );
  }

  Widget _referralRow(ReferralLine line) {
    final differs = line.sourceRb != null && line.rb != null && line.sourceRb != line.rb;
    final pl = line.referredPl;
    // The referred user's WEEKLY result (this week's total minus last week's), the rate and what it earns.
    final week = pl == null
        ? 'Weekly result —'
        : pl < 0
            ? 'Weekly loss ${Formatters.points(pl.abs())}'
            : pl > 0
                ? 'Weekly win ${Formatters.points(pl)}'
                : 'No change this week';
    final earned = line.adjustment;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text('R.N ${line.label}',
                overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          Text(
            line.rb == null ? 'R.B —' : 'R.B ${coins(line.rb)}',
            style: TextStyle(fontWeight: FontWeight.w800, color: _signColor(line.rb)),
          ),
          if (differs)
            Tooltip(
              message: 'The sheet printed R.B ${coins(line.sourceRb)}',
              child: const Padding(
                padding: EdgeInsets.only(left: 4),
                child: Icon(Icons.info_outline, size: 15, color: AppTheme.warning),
              ),
            ),
        ]),
        Text(
          '$week · ${Formatters.percent(line.rate)}'
          '${earned == null ? '' : ' · earns ${Formatters.signed(earned)}'}',
          key: Key('referral-line-${line.entryId}'),
          style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
        ),
      ]),
    );
  }

  Widget _flags(List<String> flags) {
    return Container(
      key: const Key('bonus-sheet-flags'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.warning.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.warning.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(children: [
            Icon(Icons.flag_outlined, size: 16, color: AppTheme.warning),
            SizedBox(width: 6),
            Text('Check these', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
          ]),
          const SizedBox(height: 4),
          for (final f in flags)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text('• $f', style: const TextStyle(fontSize: 12)),
            ),
        ],
      ),
    );
  }
}

/// Lets the admin record the coins actually transferred, and (only when needed) a manual
/// Previous LR Bonus. Nothing is assumed: the coins are saved exactly as typed, independent of
/// the surplus or the payable bonus. The dialog closes only after the backend confirmed the save.
///
/// Returns the saved ledger row, or null if cancelled.
Future<LrLedgerEntry?> showLrTransferDialog(
  BuildContext context, {
  required BonusResult result,
  required Future<LrLedgerEntry> Function(Map<String, dynamic> changes) onSave,
}) {
  return showDialog<LrLedgerEntry>(
    context: context,
    builder: (context) => _LrTransferDialog(result: result, onSave: onSave),
  );
}

class _LrTransferDialog extends StatefulWidget {
  final BonusResult result;
  final Future<LrLedgerEntry> Function(Map<String, dynamic> changes) onSave;

  const _LrTransferDialog({required this.result, required this.onSave});

  @override
  State<_LrTransferDialog> createState() => _LrTransferDialogState();
}

class _LrTransferDialogState extends State<_LrTransferDialog> {
  late final TextEditingController _transferred;
  late final TextEditingController _previous;
  bool _saving = false;
  bool _resetPrevious = false;
  String? _error;

  static String _text(double? v) {
    if (v == null) return '';
    return v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();
  }

  @override
  void initState() {
    super.initState();
    _transferred = TextEditingController(text: _text(widget.result.actualTransferred));
    _previous = TextEditingController(text: _text(widget.result.previousLrBonus));
  }

  @override
  void dispose() {
    _transferred.dispose();
    _previous.dispose();
    super.dispose();
  }

  /// null = empty (valid: "not recorded"); throws FormatException for junk or negatives.
  double? _parse(String raw) {
    final text = raw.trim().replaceAll(',', '');
    if (text.isEmpty) return null;
    final value = double.tryParse(text);
    if (value == null || value < 0 || value.isNaN || value.isInfinite) {
      throw const FormatException('Enter a number that is 0 or more.');
    }
    return value;
  }

  Future<void> _save() async {
    final r = widget.result;
    final changes = <String, dynamic>{};
    try {
      final transferred = _parse(_transferred.text);
      if (transferred != r.actualTransferred) changes['actual_transferred'] = transferred;
      if (_resetPrevious) {
        changes['previous_lr_bonus'] = null;
      } else {
        final previous = _parse(_previous.text);
        if (previous == null) {
          throw const FormatException('Previous LR Bonus cannot be empty. Use "Use last week\'s T.B" instead.');
        }
        if (previous != r.previousLrBonus) changes['previous_lr_bonus'] = previous;
      }
    } on FormatException catch (e) {
      setState(() => _error = e.message);
      return;
    }
    if (changes.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await widget.onSave(changes);
      if (!mounted) return;
      Navigator.of(context).pop(saved);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.userMessage;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.result;
    final canReset = r.previousLrSource == 'manual' || r.previousLrSource == 'missing';
    return AlertDialog(
      scrollable: true,
      title: Text('LR Bonus — ${r.clientId ?? r.userName}'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Total bonus (T.B) this week: ${BonusSheetPanel.coins(r.totalBonus)}',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              key: const Key('lr-transferred-field'),
              controller: _transferred,
              autofocus: true,
              enabled: !_saving,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Coins actually transferred',
                hintText: 'Leave empty if not recorded yet',
                prefixIcon: Icon(Icons.swap_horiz),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Saved exactly as you type it. It is never taken from the surplus or the payable bonus.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.black54),
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              key: const Key('lr-previous-field'),
              controller: _previous,
              enabled: !_saving && !_resetPrevious,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Previous LR Bonus',
                prefixIcon: Icon(Icons.history),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Normally last week\'s T.B (${BonusSheetPanel.sourceNote(r.previousLrSource)}). '
              'Change it only if it should be something else; the surplus is recalculated.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.black54),
            ),
            if (canReset)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                value: _resetPrevious,
                onChanged: _saving ? null : (v) => setState(() => _resetPrevious = v ?? false),
                title: const Text("Use last week's T.B again"),
              ),
            if (_error != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(_error!, style: const TextStyle(color: AppTheme.danger)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          key: const Key('lr-save'),
          onPressed: _saving ? null : _save,
          style: ElevatedButton.styleFrom(minimumSize: const Size(96, 44)),
          child: _saving
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
              : const Text('Save'),
        ),
      ],
    );
  }
}
