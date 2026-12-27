import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../models/bonus_result.dart';
import '../models/user_profile.dart';
import '../repositories/report_repository.dart';
import '../routing/app_router.dart';
import '../routing/app_routes.dart';
import 'report_review_screen.dart' show EditRowSheet;
import '../widgets/info_tip.dart';
import '../widgets/bonus_sheet_panel.dart';
import '../widgets/carry_forward_widgets.dart';
import '../widgets/figures.dart';
import '../widgets/ui_kit.dart';
import '../widgets/whatsapp_message_dialog.dart';
import '../widgets/user_whatsapp_button.dart';
import '../widgets/whatsapp_number_dialog.dart';

/// Individual user: this period's calculation breakdown (when opened from a
/// report), the saved WhatsApp number (editable, kept permanently), the
/// Send WhatsApp action, the balance carried forward, and the full
/// calculation history for the user.
///
/// A casino user is only a bonus recipient — they never log in.
class UserDetailScreen extends StatefulWidget {
  final UserDetailArgs args;

  const UserDetailScreen({super.key, required this.args});

  @override
  State<UserDetailScreen> createState() => _UserDetailScreenState();
}

class _UserDetailScreenState extends State<UserDetailScreen> {
  BonusResult? _result;
  UserProfile? _profile;
  List<HistoryEntry> _history = [];
  List<WeekEntry> _weeks = [];

  bool _loading = true;
  String? _resultError;
  String? _historyError;

  String? get _reportId => widget.args.reportId;

  @override
  void initState() {
    super.initState();
    _result = widget.args.initialResult;
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _resultError = null;
      _historyError = null;
    });
    final repo = context.read<ReportRepository>();

    String? resultError;
    BonusResult? result = _result;
    final reportId = _reportId;
    if (reportId != null) {
      try {
        result = await repo.getUserResult(reportId, widget.args.userId);
      } on ApiException catch (e) {
        resultError = e.userMessage;
      }
    }

    String? historyError;
    UserProfile? profile = _profile;
    var history = _history;
    var weeks = _weeks;
    try {
      final data = await repo.getUserHistory(widget.args.userId);
      profile = data.user;
      history = data.history;
      weeks = (await repo.getUserWeeks(widget.args.userId)).weeks;
    } on ApiException catch (e) {
      historyError = e.userMessage;
    }

    if (!mounted) return;
    setState(() {
      _result = result;
      _profile = profile;
      _history = history;
      _weeks = weeks;
      _resultError = resultError;
      _historyError = historyError;
      _loading = false;
    });
  }

  String? get _number {
    final fromProfile = _profile?.whatsappNumber;
    final value = _profile != null ? fromProfile : _result?.whatsappNumber;
    return (value != null && value.trim().isNotEmpty) ? value : null;
  }

  Future<void> _editNumber() async {
    final repo = context.read<ReportRepository>();
    final saved = await showWhatsAppNumberDialog(
      context,
      userName: widget.args.userName,
      currentNumber: _number,
      onSave: (number) async {
        final updated = await repo.saveWhatsAppNumber(widget.args.userId, number);
        return updated.whatsappNumber;
      },
    );
    if (saved == null || !mounted) return;
    setState(() {
      _profile = _profile == null
          ? null
          : UserProfile(
              userId: _profile!.userId,
              name: _profile!.name,
              level: _profile!.level,
              whatsappNumber: saved.isEmpty ? null : saved,
              carryForwardBalance: _profile!.carryForwardBalance,
              createdAt: _profile!.createdAt,
            );
      _result = _result?.copyWith(whatsappNumber: saved, clearWhatsAppNumber: saved.isEmpty);
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(saved.isEmpty ? 'WhatsApp number removed.' : 'WhatsApp number saved.')),
    );
  }

  /// Corrects the figures extracted from the report for this user (same
  /// sheet as the review screen). The week must be recalculated afterwards.
  Future<void> _editRow() async {
    final result = _result;
    final reportId = _reportId;
    if (result == null || reportId == null) return;
    final saved = await showModalBottomSheet<BonusResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => EditRowSheet(reportId: reportId, row: result),
    );
    if (saved == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Saved. Recalculate this week to update the bonus.')),
    );
    _load();
  }

  Future<void> _editUser() async {
    final name = TextEditingController(text: _profile?.name ?? widget.args.userName);
    final level = TextEditingController(text: _profile?.level ?? '');
    final repo = context.read<ReportRepository>();
    String? error;
    final saved = await showDialog<UserProfile>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          scrollable: true,
          title: const Text('Edit user'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: name, decoration: const InputDecoration(labelText: 'User ID / Name')),
              const SizedBox(height: AppSpacing.sm),
              TextField(controller: level, decoration: const InputDecoration(labelText: 'Level')),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(error!, style: const TextStyle(color: AppTheme.danger)),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                try {
                  final updated = await repo.updateUser(widget.args.userId, {
                    'name': name.text.trim(),
                    'level': level.text.trim(),
                  });
                  if (context.mounted) Navigator.of(context).pop(updated);
                } on ApiException catch (e) {
                  setLocal(() => error = e.userMessage);
                }
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    name.dispose();
    level.dispose();
    if (saved == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('User updated.')));
    _load();
  }

  Future<void> _openReferrals() async {
    final reportId = _reportId;
    if (reportId == null) return;
    await Navigator.of(context).pushNamed(AppRoutes.referrals, arguments: reportId);
    if (mounted) _load();
  }

  Future<void> _sendWhatsApp() async {
    final result = _result;
    final number = _number;
    if (result == null || number == null) return;
    final outcome = await showWhatsAppMessageDialog(
      context,
      result: result.copyWith(whatsappNumber: number),
      onUpdated: (updated) {
        if (mounted) setState(() => _result = updated);
      },
    );
    if (outcome == null || !mounted) return;
    if (outcome.result != null) setState(() => _result = outcome.result);
    if (outcome.refresh) _load();
  }

  @override
  Widget build(BuildContext context) {
    return PageBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: Text(
            widget.args.userName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context)
                .textTheme
                .titleLarge
                ?.copyWith(fontSize: 21, fontWeight: FontWeight.w600, color: AppTheme.navy),
          ),
          actions: [
            IconButton(
              tooltip: 'Refresh',
              icon: _loading
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.blue),
                    )
                  : const Icon(Icons.refresh_rounded),
              onPressed: _loading ? null : _load,
            ),
            IconButton(
              tooltip: 'Edit user',
              icon: const Icon(Icons.edit_outlined),
              onPressed: _editUser,
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: _load,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.xs, AppSpacing.md, AppSpacing.md),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_resultError != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.md),
                        child: Text(
                          'Could not refresh this report\'s figures: $_resultError',
                          style: const TextStyle(color: AppTheme.warning),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    if (_result != null) ...[
                      _PayableCard(result: _result!),
                      const SizedBox(height: AppSpacing.md),
                      _BreakdownCard(result: _result!),
                      const SizedBox(height: AppSpacing.md),
                      if (_result!.hasSheetBonus) ...[
                        _BonusSheetCard(result: _result!),
                        const SizedBox(height: AppSpacing.md),
                      ],
                    ],
                    _WhatsAppCard(
                      number: _number,
                      result: _result,
                      onEdit: _editNumber,
                      onSend: _sendWhatsApp,
                    ),
                    const SizedBox(height: AppSpacing.md),
                    if (_result != null) ...[
                      _ReferralCard(result: _result!, onManage: _openReferrals),
                      const SizedBox(height: AppSpacing.md),
                      _RowDetailsCard(result: _result!, onEdit: _editRow),
                      const SizedBox(height: AppSpacing.md),
                    ],
                    _WeeksCard(weeks: _weeks, loading: _loading && _weeks.isEmpty),
                    const SizedBox(height: AppSpacing.md),
                    _HistoryCard(
                      profile: _profile,
                      history: _history,
                      loading: _loading && _history.isEmpty,
                      error: _historyError,
                    ),
                    const SizedBox(height: AppSpacing.lg),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------

/// A white card with an icon + bold title header (and an optional trailing
/// widget), used by every section of this screen.
class _Section extends StatelessWidget {
  final IconData icon;
  final String title;
  final Widget? trailing;
  final Widget child;
  final Color iconColor;

  const _Section({
    required this.icon,
    required this.title,
    required this.child,
    this.trailing,
    this.iconColor = AppTheme.blue,
  });

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.md - 2, AppSpacing.md, AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, color: iconColor, size: 24),
              const SizedBox(width: AppSpacing.sm + 2),
              Flexible(
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontSize: 17, fontWeight: FontWeight.w600),
                ),
              ),
              if (trailing != null)
                Expanded(
                  child: Align(alignment: Alignment.centerRight, child: Padding(
                    padding: const EdgeInsets.only(left: AppSpacing.sm),
                    child: trailing!,
                  )),
                )
              else
                const Spacer(),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          child,
        ],
      ),
    );
  }
}

class _PayableCard extends StatelessWidget {
  final BonusResult result;

  const _PayableCard({required this.result});

  @override
  Widget build(BuildContext context) {
    final calculated = result.isCalculated;
    final carry = result.carryForwardBalance ?? 0;
    final color = !calculated
        ? AppTheme.textMuted
        : (result.payable > 0 ? AppTheme.success : AppTheme.textMuted);

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              boxShadow: [
                BoxShadow(color: color.withValues(alpha: 0.18), blurRadius: 10, offset: const Offset(0, 4)),
              ],
            ),
            child: Icon(Icons.savings_outlined, color: color, size: 30),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'FINAL PAYABLE BONUS',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.4,
                    color: AppTheme.textMuted,
                  ),
                ),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    calculated ? Formatters.rupees(result.payable) : 'Not calculated yet',
                    style: Theme.of(context)
                        .textTheme
                        .headlineMedium
                        ?.copyWith(fontSize: 30, fontWeight: FontWeight.w600, color: color),
                  ),
                ),
                if (calculated && carry < 0) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '${Formatters.rupees(carry)} is carried forward to the next period',
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: AppTheme.danger, fontWeight: FontWeight.w500),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Own L.B / referral-wise R.B / T.B and the LR Bonus ledger of this week (read-only here;
/// the coins transferred are recorded on the Results screen).
class _BonusSheetCard extends StatelessWidget {
  final BonusResult result;

  const _BonusSheetCard({required this.result});

  @override
  Widget build(BuildContext context) {
    return _Section(
      icon: Icons.account_balance_wallet_outlined,
      title: result.clientId == null ? 'Bonus (L.B / R.B / T.B)' : 'Bonus — Client ID ${result.clientId}',
      child: BonusSheetPanel(result: result, expandReferrals: true),
    );
  }
}

class _BreakdownCard extends StatelessWidget {
  final BonusResult result;

  const _BreakdownCard({required this.result});

  @override
  Widget build(BuildContext context) {
    final r = result;

    if (!r.isCalculated) {
      return _Section(
        icon: Icons.calculate_outlined,
        title: 'Calculation Breakdown',
        child: Text(
          r.isExcluded
              ? (r.basisNote ?? 'Admin row: excluded from bonus calculations.')
              : r.calculationStatus == 'invalid'
                  ? 'This row could not be calculated. Correct it on the review screen and calculate again.'
                  : 'No calculation yet. Review the report and press "Confirm & Calculate".',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppTheme.textMuted),
        ),
      );
    }

    Color? signColor(double? v) {
      if (v == null || v == 0) return null;
      return v > 0 ? AppTheme.success : AppTheme.danger;
    }

    final rate = r.personalRateUsed;

    return _Section(
      icon: Icons.calculate_outlined,
      title: 'Calculation Breakdown',
      child: Column(
        children: [
          if (r.basisNote != null)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Text(
                r.basisNote!,
                key: const Key('basis-note'),
                style: const TextStyle(fontWeight: FontWeight.w500, color: AppTheme.blue, fontSize: 13),
              ),
            ),
          if (r.weeklyChange != null) ...[
            _BreakdownRow(
              label: 'Previous report total',
              value: Formatters.signed(r.previousReportTotal ?? 0),
              color: signColor(r.previousReportTotal),
              note: r.previousReportLabel == null ? null : 'Taken from the report for ${r.previousReportLabel}',
            ),
            _BreakdownRow(
              label: 'Current report total',
              value: Formatters.signed(r.currentReportTotal ?? r.profitLoss),
              color: signColor(r.currentReportTotal ?? r.profitLoss),
            ),
            _BreakdownRow(
              label: "This week's win / loss",
              value: Formatters.signed(r.weeklyChange!),
              color: signColor(r.weeklyChange),
              bold: true,
              note: r.weeklyChange! < 0
                  ? 'Current - previous: a loss earns a bonus'
                  : (r.weeklyChange! > 0 ? 'Current - previous: a win is deducted' : 'Current - previous'),
            ),
            _BreakdownRow(
              label: 'Bonus calculation basis',
              value: Formatters.signed(r.bonusBasis ?? r.weeklyChange!),
              color: signColor(r.bonusBasis ?? r.weeklyChange),
            ),
          ] else
            _BreakdownRow(
              label: 'Profit / Loss this period',
              value: Formatters.signed(r.profitLoss),
              note: r.profitLoss < 0 ? 'A loss earns a bonus' : (r.profitLoss > 0 ? 'A win is deducted' : null),
            ),
          _BreakdownRow(
            label: winLossPreviousBalanceLabel,
            info: winLossPreviousBalanceInfo,
            value: Formatters.signed(r.previousBalance ?? 0),
            color: signColor(r.previousBalance),
          ),
          _BreakdownRow(
            label: rate == null ? 'Personal adjustment' : 'Personal adjustment (${Formatters.percent(rate)})',
            value: Formatters.signed(r.personalAdjustment ?? 0),
            color: signColor(r.personalAdjustment),
          ),
          _BreakdownRow(
            label: 'Referral adjustment',
            value: Formatters.signed(r.referralAdjustment ?? 0),
            color: signColor(r.referralAdjustment),
            note: 'Kept separate from the personal adjustment',
          ),
          _BreakdownRow(
            label: 'Final balance',
            value: Formatters.signed(r.finalBalance ?? 0),
            color: signColor(r.finalBalance),
            bold: true,
            note: 'Previous + personal + referral',
            tint: signColor(r.finalBalance),
          ),
          _BreakdownRow(
            label: 'Payable bonus',
            value: Formatters.rupees(r.payable),
            color: r.payable > 0 ? AppTheme.success : null,
            bold: true,
            note: 'The final balance when positive, otherwise ₹0',
          ),
          _BreakdownRow(
            label: 'Carried forward',
            value: Formatters.signed(r.carryForwardBalance ?? 0),
            color: signColor(r.carryForwardBalance),
            note: 'A negative final balance moves to the next period',
            isLast: true,
          ),
          // Imported from the SURPLUS PDF. Kept apart from, and after, the balance above because
          // it is reference data: it is not part of the final balance, payable or carried forward.
          const SizedBox(height: AppSpacing.sm + 2),
          CarryForwardBlock(
            key: const Key('detail-carry-forward'),
            amount: r.carryForwardBonusAmount,
            status: r.carryForwardBonusStatus,
            version: r.carryForwardBonusVersion,
            sourceFile: r.carryForwardBonusSourceFile,
            submittedAt: r.carryForwardBonusSubmittedAt,
          ),
        ],
      ),
    );
  }
}

/// One line of a breakdown table: label (and optional note) on the left, the
/// figure right-aligned so the decimals line up, a hairline between rows.
class _BreakdownRow extends StatelessWidget {
  final String label;
  final String value;
  final Color? color;
  final bool bold;
  final String? note;
  final bool isLast;

  /// Soft background behind the row (e.g. the final balance).
  final Color? tint;

  /// Explanation behind an information icon beside the label.
  final String? info;

  const _BreakdownRow({
    required this.label,
    required this.value,
    this.color,
    this.bold = false,
    this.note,
    this.isLast = false,
    this.tint,
    this.info,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: tint == null ? 0 : AppSpacing.sm, vertical: 9),
      decoration: BoxDecoration(
        color: tint?.withValues(alpha: 0.10),
        borderRadius: tint == null ? null : BorderRadius.circular(12),
        border: isLast || tint != null
            ? null
            : const Border(bottom: BorderSide(color: AppTheme.hairline)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 5,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(
                    child: Text(
                      label,
                      textWidthBasis: TextWidthBasis.longestLine,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: bold ? FontWeight.w600 : FontWeight.w500,
                        color: AppTheme.textStrong,
                      ),
                    ),
                  ),
                  if (info != null) InfoTip(info!),
                ]),
                if (note != null)
                  Text(note!, style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted)),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            flex: 4,
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontWeight: bold ? FontWeight.w600 : FontWeight.w600,
                fontSize: bold ? 16 : 14.5,
                color: color ?? AppTheme.textStrong,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Who referred this user this week, and how many users they referred.
class _ReferralCard extends StatelessWidget {
  final BonusResult result;
  final VoidCallback onManage;

  const _ReferralCard({required this.result, required this.onManage});

  @override
  Widget build(BuildContext context) {
    final r = result;
    return _Section(
      icon: Icons.share_outlined,
      title: 'Referrals This Week',
      child: Column(
        children: [
          _BreakdownRow(
            label: 'Referred by',
            value: r.hasReferrer ? '${r.referrerName} (${r.referrerUserId})' : 'Nobody',
          ),
          _BreakdownRow(label: 'Users they referred', value: '${r.referredCount}'),
          _BreakdownRow(
            label: 'Referral adjustment',
            value: r.referralAdjustment == null ? '—' : Formatters.signed(r.referralAdjustment!),
            isLast: true,
          ),
          const SizedBox(height: AppSpacing.xs),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: onManage,
              icon: const Icon(Icons.share_outlined, size: 18),
              label: const Text('Manage referrals'),
            ),
          ),
        ],
      ),
    );
  }
}

/// The figures extracted from the source PDF, as a two-column table.
class _RowDetailsCard extends StatelessWidget {
  final BonusResult result;
  final VoidCallback onEdit;

  const _RowDetailsCard({required this.result, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final r = result;
    return _Section(
      icon: Icons.picture_as_pdf_outlined,
      title: 'Source Report Data',
      child: Column(
        children: [
          _BreakdownRow(label: 'User ID / Name', value: r.userName),
          _BreakdownRow(label: 'Level', value: r.level ?? '—'),
          _BreakdownRow(label: 'Casino Pts', value: Formatters.points(r.casinoPts)),
          _BreakdownRow(label: 'Sport Pts', value: Formatters.points(r.sportPts)),
          _BreakdownRow(label: 'Third Party Pts', value: Formatters.points(r.thirdPartyPts)),
          _BreakdownRow(label: 'Profit / Loss', value: Formatters.points(r.profitLoss)),
          _BreakdownRow(label: 'Ptype', value: r.ptype ?? '—', isLast: true),
          const SizedBox(height: AppSpacing.xs),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: onEdit,
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Correct values'),
            ),
          ),
        ],
      ),
    );
  }
}

class _WhatsAppCard extends StatelessWidget {
  final String? number;
  final BonusResult? result;
  final VoidCallback onEdit;
  final VoidCallback onSend;

  const _WhatsAppCard({
    required this.number,
    required this.result,
    required this.onEdit,
    required this.onSend,
  });

  /// The latest send status as the backend recorded it.
  static String _statusText(BonusResult r) {
    switch (r.sendStatus) {
      case 'sent':
        final at = r.sentAt == null ? null : DateTime.tryParse(r.sentAt!)?.toLocal();
        return at == null ? 'Sent' : 'Sent on ${Formatters.dateTime(at)}';
      case 'sending':
        return 'Sending (not finished)';
      case 'queued':
        return 'Accepted by No1API (delivery not confirmed yet)';
      case 'failed':
        return 'Failed${r.sendError == null ? '' : ': ${r.sendError}'}';
      case 'unknown':
        return 'Unknown${r.sendError == null ? '' : ': ${r.sendError}'}';
      default:
        return 'Pending';
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = result;
    final canSend = r != null && r.hasPayableBonus && number != null;

    String? reason;
    if (r != null && !r.hasPayableBonus) {
      reason = 'No payable bonus this period — there is no bonus message to send.';
    } else if (r != null && number == null) {
      reason = 'Add a WhatsApp number to send the bonus message.';
    }

    return _Section(
      icon: Icons.chat_outlined,
      iconColor: AppTheme.success,
      title: 'WhatsApp',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  number ?? 'No number saved yet',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                    color: number == null ? AppTheme.warning : null,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: onEdit,
                icon: Icon(number == null ? Icons.add : Icons.edit_outlined, size: 18),
                label: Text(number == null ? 'Add Number' : 'Edit'),
              ),
            ],
          ),
          if (r != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              _statusText(r),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppTheme.textMuted),
            ),
            const SizedBox(height: AppSpacing.sm + 2),
            Align(
              alignment: Alignment.centerLeft,
              child: WhatsAppMenuButton(
                enabled: canSend,
                onSelected: (mode) => mode == WhatsAppMode.auto
                    ? onSend()
                    : startManualSend(context, r.copyWith(whatsappNumber: number)),
              ),
            ),
            if (reason != null)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs + 2),
                child: Text(
                  reason,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppTheme.textMuted),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// The week-by-week bonus ledger: one row per week (newest first), so a
/// recalculation never shows up twice. The first row is the current week.
class _WeeksCard extends StatelessWidget {
  final List<WeekEntry> weeks;
  final bool loading;

  const _WeeksCard({required this.weeks, required this.loading});

  @override
  Widget build(BuildContext context) {
    return _Section(
      icon: Icons.calendar_month_outlined,
      title: 'Weekly Bonus',
      child: loading
          ? const Center(child: Padding(padding: EdgeInsets.all(AppSpacing.md), child: CircularProgressIndicator()))
          : weeks.isEmpty
              ? Text('No calculated weeks yet.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppTheme.textMuted))
              : Column(
                  children: [
                    for (var i = 0; i < weeks.length; i++) ...[
                      _weekRow(weeks[i]),
                      if (i != weeks.length - 1) const SizedBox(height: AppSpacing.sm + 2),
                    ],
                  ],
                ),
    );
  }

  Widget _weekRow(WeekEntry w) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm + 4),
      decoration: BoxDecoration(
        color: w.isCurrent ? AppTheme.blueTint.withValues(alpha: 0.55) : AppTheme.surfaceMuted.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: w.isCurrent ? AppTheme.blue.withValues(alpha: 0.25) : AppTheme.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(
              child: Text(w.weekLabel == '—' ? 'Week (no dates)' : w.weekLabel,
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
            ),
            if (w.isCurrent) const TintChip(label: 'CURRENT', color: AppTheme.blue),
          ]),
          const SizedBox(height: AppSpacing.sm),
          _StatGrid(
            children: [
              if (w.calcBasis == 'baseline') const _MiniStat('Basis', 'Baseline'),
              if (w.calcBasis == 'first_report') const _MiniStat('Basis', 'First report'),
              if (w.previousReportTotal != null)
                _MiniStat('Prev Total', Formatters.points(w.previousReportTotal!)),
              _MiniStat('Current Total', Formatters.points(w.profitLoss)),
              if (w.weeklyChange != null)
                _MiniStat('This Week', Formatters.signed(w.weeklyChange!),
                    color: Figure.signColor(w.weeklyChange!)),
              _MiniStat('Personal', Formatters.signed(w.personalAdjustment),
                  color: _signOrNull(w.personalAdjustment)),
              _MiniStat('Referral', Formatters.signed(w.referralAdjustment)),
              _MiniStat('Previous', Formatters.signed(w.previousBalance)),
              _MiniStat('Payable', Formatters.rupees(w.payableBonus),
                  color: w.payableBonus > 0 ? AppTheme.success : null),
              _MiniStat('Carry Fwd', Formatters.signed(w.carryForwardBalance),
                  color: w.carryForwardBalance < 0 ? AppTheme.danger : null),
              if (w.totalBonus != null) ...[
                _MiniStat('Own L.B', Formatters.points(w.ownLb ?? 0)),
                _MiniStat('Total R.B', Formatters.points(w.totalRb ?? 0)),
                _MiniStat('T.B', Formatters.points(w.totalBonus!), color: AppTheme.primary),
              ],
              if (w.hasLr) ...[
                _MiniStat('Previous LR', Formatters.points(w.previousLrBonus ?? 0)),
                _MiniStat('LR Surplus', Formatters.points(w.lrSurplus ?? 0),
                    color: (w.lrSurplus ?? 0) > 0 ? AppTheme.warning : null),
                _MiniStat('Transferred',
                    w.actualTransferred == null ? 'Not recorded' : Formatters.points(w.actualTransferred!),
                    color: w.actualTransferred == null ? null : AppTheme.blue),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          CarryForwardBlock(
            key: Key('week-carry-forward-${w.reportId}'),
            amount: w.carryForwardBonusAmount,
            status: w.carryForwardBonusStatus,
            version: w.carryForwardBonusVersion,
            sourceFile: w.carryForwardBonusSourceFile,
            submittedAt: w.carryForwardBonusSubmittedAt,
            compact: true,
          ),
          if (w.flags.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xs),
            for (final f in w.flags)
              Text('• $f', style: const TextStyle(fontSize: 11.5, color: AppTheme.warning)),
          ],
        ],
      ),
    );
  }

  static Color? _signOrNull(double v) => v == 0 ? null : Figure.signColor(v);
}

class _HistoryCard extends StatelessWidget {
  final UserProfile? profile;
  final List<HistoryEntry> history;
  final bool loading;
  final String? error;

  const _HistoryCard({
    required this.profile,
    required this.history,
    required this.loading,
    required this.error,
  });

  @override
  Widget build(BuildContext context) {
    final carry = profile?.carryForwardBalance;

    return _Section(
      icon: Icons.history_rounded,
      title: 'Calculation History',
      trailing: carry == null
          ? null
          : Text(
              'Balance: ${Formatters.signed(carry)}',
              textAlign: TextAlign.right,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 13.5,
                color: carry < 0 ? AppTheme.danger : AppTheme.textStrong,
              ),
            ),
      child: loading
          ? const Padding(
              padding: EdgeInsets.all(AppSpacing.md),
              child: Center(child: CircularProgressIndicator()),
            )
          : error != null
              ? Text(error!, style: const TextStyle(color: AppTheme.warning))
              : history.isEmpty
                  ? Text(
                      'No calculations yet for this user.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppTheme.textMuted),
                    )
                  : Column(
                      children: [
                        for (var i = 0; i < history.length; i++) ...[
                          _HistoryRow(entry: history[i]),
                          if (i != history.length - 1) const Divider(height: AppSpacing.lg),
                        ],
                      ],
                    ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  final HistoryEntry entry;

  const _HistoryRow({required this.entry});

  @override
  Widget build(BuildContext context) {
    final e = entry;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppSpacing.sm,
          children: [
            Text(
              e.periodStart != null
                  ? Formatters.periodLabel(e.periodStart, e.periodEnd)
                  : (e.reportFileName?.isNotEmpty == true ? e.reportFileName! : 'Report'),
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
            ),
            Text(
              Formatters.dateTime(e.calculatedAt),
              style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        _StatGrid(
          children: [
            _MiniStat('P/L', Formatters.points(e.profitLoss)),
            _MiniStat('Personal', Formatters.signed(e.personalAdjustment)),
            _MiniStat('Referral', Formatters.signed(e.referralAdjustment)),
            _MiniStat('Previous', Formatters.signed(e.previousBalance)),
            _MiniStat('Final', Formatters.signed(e.finalBalance),
                color: e.finalBalance > 0 ? AppTheme.success : (e.finalBalance < 0 ? AppTheme.danger : null)),
            _MiniStat(
              'Payable',
              Formatters.rupees(e.payableBonus),
              color: e.payableBonus > 0 ? AppTheme.success : null,
            ),
          ],
        ),
      ],
    );
  }
}

/// Lays small label-over-value stats out in equal columns (as many as fit,
/// at least two), so the figures of different rows stay aligned.
class _StatGrid extends StatelessWidget {
  final List<Widget> children;

  const _StatGrid({required this.children});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      const gap = AppSpacing.sm;
      final columns = (constraints.maxWidth / 72).floor().clamp(2, 6);
      final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(
        spacing: gap,
        runSpacing: AppSpacing.sm + 2,
        children: [for (final c in children) SizedBox(width: width, child: c)],
      );
    });
  }
}

class _MiniStat extends StatelessWidget {
  final String label;
  final String value;
  final Color? color;

  const _MiniStat(this.label, this.value, {this.color});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: AppTheme.textMuted),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            maxLines: 1,
            style: TextStyle(
                fontWeight: FontWeight.w600, fontSize: 14, color: color ?? AppTheme.textStrong),
          ),
        ),
      ],
    );
  }
}
