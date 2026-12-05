import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import '../models/calculation_preview.dart';

/// Asks the admin how to treat users who have NO earlier report. Nothing is pre-selected and
/// nothing is assumed: Continue stays disabled until one option is chosen. Returns the chosen
/// mode, or null when the admin cancels (the calculation is then not started).
Future<FirstReportMode?> showFirstReportChoiceDialog(BuildContext context, CalculationPreview preview) {
  return showDialog<FirstReportMode>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _FirstReportChoiceDialog(preview: preview),
  );
}

class _FirstReportChoiceDialog extends StatefulWidget {
  const _FirstReportChoiceDialog({required this.preview});

  final CalculationPreview preview;

  @override
  State<_FirstReportChoiceDialog> createState() => _FirstReportChoiceDialogState();
}

class _FirstReportChoiceDialogState extends State<_FirstReportChoiceDialog> {
  FirstReportMode? _mode;

  @override
  Widget build(BuildContext context) {
    final p = widget.preview;
    final n = p.firstReportUserCount;
    final more = n - p.firstReportUsers.length;
    return AlertDialog(
      key: const Key('first-report-dialog'),
      scrollable: true,
      title: const Text('No previous report'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            n == 1
                ? '1 user has no previous report to compare with.'
                : '$n users have no previous report to compare with.',
            style: const TextStyle(fontWeight: FontWeight.w500),
          ),
          if (p.firstReportUsers.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              p.firstReportUsers.join(', ') + (more > 0 ? ' and $more more' : ''),
              style: const TextStyle(color: AppTheme.textMuted, fontSize: 12.5),
            ),
          ],
          if (p.possibleRenames.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Container(
              key: const Key('possible-renames'),
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Same account under a new name?', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  for (final r in p.possibleRenames)
                    Text('${r.userName}  ←  earlier ${r.previousUserName}', style: const TextStyle(fontSize: 12.5)),
                  const SizedBox(height: 4),
                  const Text(
                    'If so, Cancel and correct that row\'s name to the earlier one in the review screen, so its '
                    'previous total is used. The other users are simply not in any earlier report.',
                    style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          const Text('Choose how to treat their first report:'),
          const SizedBox(height: AppSpacing.sm),
          _option(
            key: const Key('first-report-baseline'),
            mode: FirstReportMode.baseline,
            title: 'Baseline Only',
            body: 'Save the cumulative totals and generate zero bonus. Bonuses start from the next report.',
          ),
          const SizedBox(height: AppSpacing.sm),
          _option(
            key: const Key('first-report-calculate'),
            mode: FirstReportMode.calculate,
            title: 'Calculate First Report',
            body: 'Apply the existing 3% formula to the full first-report Profit/Loss.',
          ),
          if (p.adminExcludedCount > 0) ...[
            const SizedBox(height: AppSpacing.md),
            Text(
              '${p.adminExcludedCount} Admin row(s) are kept but excluded from bonus and payable calculations.',
              style: const TextStyle(color: AppTheme.textMuted, fontSize: 12.5),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          key: const Key('first-report-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          key: const Key('first-report-continue'),
          onPressed: _mode == null ? null : () => Navigator.of(context).pop(_mode),
          child: const Text('Continue'),
        ),
      ],
    );
  }

  Widget _option({
    required Key key,
    required FirstReportMode mode,
    required String title,
    required String body,
  }) {
    final selected = _mode == mode;
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(12),
      onTap: () => setState(() => _mode = mode),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.sm + 2),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? AppTheme.primary : Colors.black26, width: selected ? 2 : 1),
          color: selected ? AppTheme.primary.withValues(alpha: 0.06) : null,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(selected ? Icons.radio_button_checked : Icons.radio_button_off,
                color: selected ? AppTheme.primary : Colors.black45, size: 22),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(body, style: const TextStyle(fontSize: 12.5, color: AppTheme.textMuted)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
