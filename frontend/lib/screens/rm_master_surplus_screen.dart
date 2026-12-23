import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../models/rm_surplus.dart';
import '../repositories/report_repository.dart';
import '../widgets/error_view.dart';
import '../widgets/loading_view.dart';
import '../widgets/rm_surplus_widgets.dart' show kSurplusColor;
import '../widgets/ui_kit.dart';

/// Master SURPLUS — each user's INITIAL surplus, the starting point of the running surplus ledger.
///
///  * The provided SURPLUS PDF is imported ONCE (it is not needed again every week). It is read and previewed
///    first; nothing is saved until the admin confirms. The original PDF and the import record are kept.
///  * Users the PDF does not list are never given a made-up value: they are listed here for review, and the
///    admin enters their initial surplus explicitly (an explicit 0 is a decision, not a default).
///  * PDF rows whose username has no user in the app yet are kept as pending and attach by themselves when
///    exactly that user appears.
class RmMasterSurplusScreen extends StatefulWidget {
  const RmMasterSurplusScreen({super.key});

  @override
  State<RmMasterSurplusScreen> createState() => _RmMasterSurplusScreenState();
}

class _RmMasterSurplusScreenState extends State<RmMasterSurplusScreen> {
  MasterStatus? _status;
  bool _loading = true;
  String? _error;

  PlatformFile? _file;
  MasterPreview? _preview;
  bool _reading = false;
  bool _saving = false;
  bool _acknowledge = false;
  double _progress = 0;
  String? _actionError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final status = await context.read<ReportRepository>().getMasterStatus();
      if (!mounted) return;
      setState(() {
        _status = status;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.userMessage;
        _loading = false;
      });
    }
  }

  Future<void> _pick() async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf'], withData: true);
    if (picked == null || picked.files.isEmpty || !mounted) return;
    final file = picked.files.single;
    if (file.bytes == null) return;
    final repo = context.read<ReportRepository>();
    setState(() {
      _file = file;
      _preview = null;
      _acknowledge = false;
      _actionError = null;
      _reading = true;
      _progress = 0;
    });
    try {
      final preview = await repo.previewMaster(
            fileBytes: file.bytes!,
            fileName: file.name,
            onProgress: (p) {
              if (mounted) setState(() => _progress = p);
            },
          );
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _reading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _reading = false;
        _actionError = e.userMessage;
      });
    }
  }

  bool get _canConfirm {
    final p = _preview;
    if (p == null || !p.canConfirm || _saving) return false;
    return !p.needsAcknowledgement || _acknowledge;
  }

  Future<void> _confirm() async {
    final p = _preview, file = _file;
    if (p == null || file?.bytes == null) return;
    setState(() {
      _saving = true;
      _actionError = null;
    });
    try {
      await context.read<ReportRepository>().importMaster(
            fileBytes: file!.bytes!,
            fileName: file.name,
            expectedFileHash: p.fileHash,
            acknowledgeSkipped: _acknowledge,
          );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _file = null;
        _preview = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Master SURPLUS imported.')));
      _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _actionError = e.userMessage;
      });
    }
  }

  Future<void> _resolve(UnresolvedUser u) async {
    final result = await showDialog<({double amount, String reason})>(
      context: context,
      builder: (_) => _ResolveDialog(username: u.username),
    );
    if (result == null || !mounted) return;
    try {
      await context.read<ReportRepository>().setMasterEntry(u.userId, result.amount, reason: result.reason);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Initial surplus of ${u.username} saved.')));
      _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: ${e.userMessage}')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Master SURPLUS')),
      body: _loading
          ? const LoadingView(message: 'Loading…')
          : _error != null || _status == null
              ? ErrorView(message: _error ?? 'Could not load.', onRetry: _load)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(AppSpacing.md),
                    children: [
                      _intro(),
                      const SizedBox(height: AppSpacing.sm),
                      if (_status!.imported) _importedCard(_status!) else _importCard(),
                      if (_status!.unresolved.isNotEmpty) ...[
                        const SizedBox(height: AppSpacing.sm),
                        _unresolvedCard(_status!.unresolved),
                      ],
                      if (_status!.pendingUnmatched.isNotEmpty) ...[
                        const SizedBox(height: AppSpacing.sm),
                        _pendingCard(_status!.pendingUnmatched),
                      ],
                      const SizedBox(height: AppSpacing.xl),
                    ],
                  ),
                ),
    );
  }

  Widget _intro() => const AppCard(
        child: Text(
          'The master SURPLUS is each user\'s starting surplus. It is imported once; every week after that the '
          'running surplus follows from the bonus results and the Default Bonus. It is a separate record: it is '
          'never added to, or deducted from, Final Payable.',
          style: TextStyle(fontSize: 13, color: AppTheme.textMuted),
        ),
      );

  Widget _importCard() {
    final p = _preview;
    return AppCard(
      key: const Key('master-import-card'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Import the master SURPLUS PDF', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(height: AppSpacing.sm),
        OutlinedButton.icon(
          key: const Key('master-pick'),
          onPressed: _reading || _saving ? null : _pick,
          icon: const Icon(Icons.upload_file_outlined),
          label: Text(_file == null ? 'Choose the SURPLUS PDF' : _file!.name),
        ),
        if (_reading) ...[
          const SizedBox(height: AppSpacing.sm),
          LinearProgressIndicator(value: _progress == 0 ? null : _progress),
        ],
        if (_actionError != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(_actionError!, key: const Key('master-error'), style: const TextStyle(color: Colors.red)),
          ),
        if (p != null) ..._previewBody(p),
      ]),
    );
  }

  List<Widget> _previewBody(MasterPreview p) {
    Widget stat(String label, String value, {Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            Expanded(child: Text(label, style: const TextStyle(color: AppTheme.textMuted))),
            Text(value, style: TextStyle(fontWeight: FontWeight.w600, color: color)),
          ]),
        );
    return [
      const SizedBox(height: AppSpacing.sm),
      Column(key: const Key('master-preview'), children: [
        stat('Rows read', '${p.totalRows}'),
        stat('Will be imported', '${p.matchedCount}', color: Colors.green),
        stat('No user in the app yet (kept pending)', '${p.unmatchedCount}'),
        stat('Duplicate / unreadable (not imported)', '${p.skippedCount - p.unmatchedCount}'),
        stat('Users not in the PDF (flagged, never 0)', '${p.usersWithoutEntryCount}',
            color: p.usersWithoutEntryCount > 0 ? Colors.deepOrange : null),
        stat('Total surplus imported', Formatters.rupees(p.totalAmount), color: kSurplusColor),
      ]),
      if (p.usersWithoutEntry.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('Not in the PDF: ${p.usersWithoutEntry.take(12).join(', ')}${p.usersWithoutEntryCount > 12 ? '…' : ''}',
              style: const TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        ),
      for (final w in p.warnings.take(3)) Text(w, style: const TextStyle(fontSize: 12, color: AppTheme.textMuted)),
      for (final b in p.blockingReasons)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(b, key: const Key('master-blocking'), style: const TextStyle(color: Colors.red, fontSize: 12.5)),
        ),
      if (p.needsAcknowledgement && p.canConfirm)
        CheckboxListTile(
          key: const Key('master-acknowledge'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _acknowledge,
          onChanged: (v) => setState(() => _acknowledge = v ?? false),
          title: const Text('I have reviewed the rows above and accept that they are not imported / stay flagged.',
              style: TextStyle(fontSize: 12.5)),
        ),
      const SizedBox(height: AppSpacing.sm),
      FilledButton(
        key: const Key('master-confirm'),
        onPressed: _canConfirm ? _confirm : null,
        child: _saving
            ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Text('Import master SURPLUS'),
      ),
    ];
  }

  Widget _importedCard(MasterStatus s) {
    final i = s.importInfo!;
    Widget row(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            Expanded(child: Text(label, style: const TextStyle(color: AppTheme.textMuted))),
            Flexible(child: Text(value, textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w600))),
          ]),
        );
    return AppCard(
      key: const Key('master-imported-card'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Row(children: [
          Icon(Icons.check_circle_outline, color: Colors.green, size: 20),
          SizedBox(width: 8),
          Text('Master SURPLUS imported', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: AppSpacing.sm),
        row('File', i.fileName),
        row('Imported (${i.submittedTimezone})', i.submittedAt.length >= 16 ? i.submittedAt.substring(0, 16).replaceAll('T', ' ') : i.submittedAt),
        row('Users with an initial surplus', '${s.entryCount}'),
        row('Set by you (corrections)', '${s.manualCount}'),
        row('Total in the PDF', Formatters.rupees(i.totalAmount)),
        if (i.startsOn != null) row('Ledger starts with the week of', i.startsOn!),
        const SizedBox(height: 4),
        const Text('The master SURPLUS is imported once. To correct a single user, set their initial surplus below.',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
      ]),
    );
  }

  Widget _unresolvedCard(List<UnresolvedUser> users) => AppCard(
        key: const Key('master-unresolved'),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Needs your review (${users.length})', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          const Text('These users have no surplus value yet. Nothing is assumed for them.',
              style: TextStyle(fontSize: 12.5, color: AppTheme.textMuted)),
          const SizedBox(height: AppSpacing.xs),
          for (final u in users)
            ListTile(
              key: Key('unresolved-${u.userId}'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(u.username, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(
                '${LedgerStatus.explain(u.reason)}${u.firstWeek != null ? ' First week: ${u.firstWeek}.' : ''}',
                style: const TextStyle(fontSize: 11.5),
              ),
              trailing: u.reason == LedgerStatus.needsMaster
                  ? TextButton(key: Key('resolve-${u.userId}'), onPressed: () => _resolve(u), child: const Text('Set'))
                  : null,
            ),
        ]),
      );

  Widget _pendingCard(List<PendingMasterEntry> pending) => AppCard(
        key: const Key('master-pending'),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('In the PDF, but no such user yet (${pending.length})',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          const Text('Kept safely. Each one attaches by itself when a user with exactly this name appears.',
              style: TextStyle(fontSize: 12.5, color: AppTheme.textMuted)),
          const SizedBox(height: AppSpacing.xs),
          for (final p in pending.take(50))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(children: [
                Expanded(child: Text(p.username)),
                Text(Formatters.rupees(p.amount), style: const TextStyle(fontWeight: FontWeight.w600)),
              ]),
            ),
        ]),
      );
}

/// Asks for one user's initial surplus. It owns its text controllers, so they are disposed with the dialog
/// (after its closing animation), never while it is still on screen.
class _ResolveDialog extends StatefulWidget {
  final String username;

  const _ResolveDialog({required this.username});

  @override
  State<_ResolveDialog> createState() => _ResolveDialogState();
}

class _ResolveDialogState extends State<_ResolveDialog> {
  final TextEditingController _amount = TextEditingController();
  final TextEditingController _reason = TextEditingController();
  String? _error;
  String? _reasonError;

  @override
  void dispose() {
    _amount.dispose();
    _reason.dispose();
    super.dispose();
  }

  void _save() {
    final v = double.tryParse(_amount.text.trim().replaceAll(',', ''));
    final reason = _reason.text.trim();
    final amountBad = v == null || v < 0;
    final reasonBad = reason.length < 3;
    if (amountBad || reasonBad) {
      setState(() {
        _error = amountBad ? 'Enter an amount of 0 or more.' : null;
        _reasonError = reasonBad ? 'A reason is required (at least 3 characters).' : null;
      });
      return;
    }
    Navigator.of(context).pop((amount: v, reason: reason));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('resolve-dialog'),
      scrollable: true,
      title: Text('Initial surplus — ${widget.username}'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text(
          'No initial surplus is known for this user. Enter the amount the surplus starts from. '
          '0 is allowed, but it is your decision — nothing is assumed.',
          style: TextStyle(fontSize: 12.5, color: AppTheme.textMuted),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          key: const Key('resolve-amount'),
          controller: _amount,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: 'Initial surplus (₹)', errorText: _error),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          key: const Key('resolve-reason'),
          controller: _reason,
          decoration: InputDecoration(labelText: 'Reason (required)', helperText: 'Kept in the audit log.', errorText: _reasonError),
          onSubmitted: (_) => _save(),
        ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(key: const Key('resolve-save'), onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
