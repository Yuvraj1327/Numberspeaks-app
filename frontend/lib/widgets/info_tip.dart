import 'package:flutter/material.dart';

import '../core/app_theme.dart';

/// The app's information icon with its explanation. Opens on a tap, so it works on a phone, and stays long
/// enough to read.
class InfoTip extends StatelessWidget {
  final String message;

  const InfoTip(this.message, {super.key});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: message,
      triggerMode: TooltipTriggerMode.tap,
      showDuration: const Duration(seconds: 10),
      margin: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      child: const Padding(
        padding: EdgeInsets.all(3),
        child: Icon(Icons.info_outline, size: 14, color: AppTheme.textMuted),
      ),
    );
  }
}

/// The two balances are separate ledgers; these say which is which.
const winLossPreviousBalanceLabel = 'Win/Loss Previous Balance (Carry Forward)';
const winLossPreviousBalanceInfo =
    'This is the previous unsettled balance from the Win/Loss calculation. It is maintained separately and is '
    'not included in the RM Surplus calculation.';
const rmSurplusOpeningLabel = 'RM Surplus Opening Balance';
const rmSurplusOpeningInfo =
    'This is the opening balance from the RM Surplus ledger, based on the master SURPLUS data and previous RM '
    'surplus closing balance. It is maintained separately from the Win/Loss Carry Forward balance.';
