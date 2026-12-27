import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/file_download.dart';
import '../core/formatters.dart';
import '../models/rm_surplus.dart';
import '../repositories/report_repository.dart';
import 'error_view.dart';
import 'loading_view.dart';
import 'rm_surplus_widgets.dart';

/// The Transferable Bonus tab of the RM Report: the approved, eligible users of this week with their Default
/// Bonus, and the PDF of exactly that list. The server decides who is in it. Downloading never marks a bonus
/// as transferred and changes no approval.
class TransferableBonusTab extends StatefulWidget {
  final String reportId;

  /// Approvals still on their way to the server; the list is read after them.
  final Future<void> Function() pendingSaves;

  const TransferableBonusTab({super.key, required this.reportId, required this.pendingSaves});

  @override
  State<TransferableBonusTab> createState() => _TransferableBonusTabState();
}

class _TransferableBonusTabState extends State<TransferableBonusTab> {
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
    final repo = context.read<ReportRepository>();
    try {
      await widget.pendingSaves();
      final p = await repo.getTransferablePreview(widget.reportId);
      if (mounted) {
        setState(() {
          _preview = p;
          _error = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.userMessage);
    }
  }

  Future<void> _approveHidden(TransferableLine user, bool on) async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<ReportRepository>().setUserTableSelection(widget.reportId, [user.userId], selected: on);
      await _load();
    } on ApiException catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Could not save the approval (${e.userMessage}). Please try again.')));
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _generate() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    try {
      final pdf = await context.read<ReportRepository>().generateTransferablePdf(widget.reportId);
      if (!mounted) return;
      final saved = await saveBytesAs(context, bytes: pdf.bytes, fileName: pdf.fileName, allowedExtension: 'pdf');
      if (!mounted) return;
      _message = saved
          ? (pdf.reissued
              ? 'Same content as export #${pdf.exportNumber}: that document was issued again.'
              : 'Export #${pdf.exportNumber} saved.')
          : null;
      await _load(); // the "identical to the previous export" note
    } on ApiException catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Could not create the PDF: ${e.userMessage}')));
    }
    if (mounted) setState(() => _busy = false);
  }

  static const _muted = TextStyle(fontSize: 12.5, color: AppTheme.textMuted);

  Widget _line(TransferableLine line) => Padding(
        key: Key('transferable-line-${line.userId}'),
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(line.username, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(
                  'Approved · ${line.actualTransferred == null ? 'Transfer not recorded' : 'Transferred ${Formatters.points(line.actualTransferred!)}'}',
                  style: _muted),
            ]),
          ),
          Text(Formatters.rupees(line.defaultBonus), style: const TextStyle(fontWeight: FontWeight.w700)),
        ]),
      );

  Widget _head(TransferablePreview p) {
    final dates = Formatters.periodLabel(p.periodStart, p.periodEnd);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(p.weekLabel ?? dates, key: const Key('transferable-week'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
      if (p.periodStart != null) Text(dates, style: _muted),
      const SizedBox(height: AppSpacing.sm),
      Wrap(alignment: WrapAlignment.spaceBetween, spacing: AppSpacing.sm, children: [
        Text('${p.userCount} approved user${p.userCount == 1 ? '' : 's'}', key: const Key('transferable-count')),
        Text(Formatters.rupees(p.totalAmount),
            key: const Key('transferable-total'),
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: kSurplusColor)),
      ]),
      const SizedBox(height: AppSpacing.sm),
      FilledButton.icon(
        key: const Key('transferable-generate'),
        onPressed: (p.lines.isEmpty || _busy) ? null : _generate,
        icon: _busy
            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.picture_as_pdf_outlined, size: 18),
        label: const Text('Download PDF'),
      ),
      const SizedBox(height: AppSpacing.xs),
      const Text('Downloading the PDF does not mark any bonus as transferred. Record transfers separately.',
          key: Key('transferable-note'), style: _muted),
      if (p.skippedUntickedCount > 0)
        Text('${p.skippedUntickedCount} approved user(s) have no figures this week and are left out.',
            style: const TextStyle(fontSize: 12, color: Colors.deepOrange)),
      if (p.identicalToPrevious && p.previousExportNumber != null)
        Text('Identical to export #${p.previousExportNumber}: downloading again re-issues that same document.',
            key: const Key('transferable-identical'), style: _muted),
      if (_message != null)
        Text(_message!, key: const Key('transferable-message'), style: const TextStyle(fontSize: 12.5, color: Colors.green)),
      const Divider(height: AppSpacing.lg),
      if (p.lines.isEmpty)
        const Text('No bonus is approved for this week. Approve users with the checkbox in the Users tab.',
            key: Key('transferable-empty'), style: _muted),
    ]);
  }

  Widget _hidden(List<TransferableLine> users) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Divider(height: AppSpacing.lg),
        const Text('Customer Report Exempt', style: TextStyle(fontWeight: FontWeight.w700)),
        const Text('Hidden from the Users tab, still eligible for the bonus. Approve them here.', style: _muted),
        for (final u in users)
          CheckboxListTile(
            key: Key('hidden-approve-${u.userId}'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: u.approved,
            onChanged: _busy ? null : (v) => _approveHidden(u, v ?? false),
            title: Text(u.username),
            subtitle: Text('${u.approved ? 'Approved' : 'Not approved'} · ${Formatters.rupees(u.defaultBonus)}'),
          ),
      ]);

  @override
  Widget build(BuildContext context) {
    final p = _preview;
    if (_error != null) return ErrorView(key: const Key('transferable-error'), message: _error!, onRetry: _load);
    if (p == null) return const LoadingView();
    final count = p.lines.length;
    final hasHidden = p.hiddenUsers.isNotEmpty;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        key: const Key('transferable-lines'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppSpacing.md),
        itemCount: 1 + count + (hasHidden ? 1 : 0),
        itemBuilder: (_, i) {
          if (i == 0) return _head(p);
          return i <= count ? _line(p.lines[i - 1]) : _hidden(p.hiddenUsers);
        },
      ),
    );
  }
}
