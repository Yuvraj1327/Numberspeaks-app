import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../models/carry_forward.dart';

/// Accent used for everything that is Carry Forward Bonus (SURPLUS PDF), so it is visibly a
/// different kind of figure from the payable ones (blue / green / red).
const Color kCarryForwardColor = Color(0xFF6A4FD1);

/// The label used everywhere the imported value is shown.
const String kCarryForwardLabel = 'Carry Forward Bonus (SURPLUS PDF)';

/// One-line reminder that the figure is reference data only.
const String kCarryForwardNote = 'Imported from the SURPLUS PDF. Reference only — not part of the payable figures.';

/// The Carry Forward Bonus of one user, as a full-width block (Results card, user details).
///
/// Shows the imported amount, or a dash with the reason. It deliberately has no sign colouring:
/// it is neither a gain nor a loss in the bonus calculation.
class CarryForwardBlock extends StatelessWidget {
  final double? amount;

  /// 'imported' | 'not_in_pdf' | 'not_uploaded'
  final String status;
  final int? version;
  final String? sourceFile;
  final String? submittedAt;
  final bool compact;

  const CarryForwardBlock({
    super.key,
    required this.amount,
    required this.status,
    this.version,
    this.sourceFile,
    this.submittedAt,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final display = CarryForwardDisplay.from(amount: amount, status: status, money: Formatters.rupees);
    final source = [
      if (sourceFile != null && sourceFile!.isNotEmpty) sourceFile!,
      if (version != null) 'v$version',
      if (submittedAt != null && submittedAt!.isNotEmpty) formatIst(submittedAt),
    ].join('  •  ');
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: compact ? 8 : 10),
      decoration: BoxDecoration(
        color: kCarryForwardColor.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: kCarryForwardColor.withValues(alpha: 0.20)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 2),
            child: Icon(Icons.history_edu_outlined, size: 18, color: kCarryForwardColor),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  kCarryForwardLabel,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppTheme.textMuted),
                ),
                const SizedBox(height: 2),
                if (display.note != null)
                  Text(display.note!, style: const TextStyle(fontSize: 12.5, color: AppTheme.textMuted))
                else if (source.isNotEmpty)
                  Text(source, style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted)),
                if (!compact) ...[
                  const SizedBox(height: 2),
                  const Text(
                    'Reference only — not part of Final Payable',
                    style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(
            display.value,
            key: const Key('carry-forward-bonus-value'),
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: display.hasAmount ? kCarryForwardColor : AppTheme.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}
