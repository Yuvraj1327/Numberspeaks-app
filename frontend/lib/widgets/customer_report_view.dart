import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/file_download.dart';
import '../core/formatters.dart';
import '../core/whatsapp_link.dart';
import '../models/customer_report.dart';
import '../repositories/report_repository.dart';
import 'error_view.dart';
import 'loading_view.dart';
import 'whatsapp_manual_dialog.dart' show WhatsAppOpener;

/// What the screen is opened to do first.
enum ReportAction { preview, edit, send }

Future<bool> _openExternally(Uri uri) => launchUrl(uri, mode: LaunchMode.externalApplication);

String serverMessage(ApiException e) => e.message.isNotEmpty ? e.message : e.userMessage;

/// ONE customer's report: exactly what would be sent, its wording editor, and the confirmed send.
/// The figures cannot be edited; they are the app's calculation.
Future<void> showCustomerReport(
  BuildContext context, {
  required String reportId,
  required String userId,
  required SendingSetup setup,
  ReportAction action = ReportAction.preview,
  WhatsAppOpener opener = _openExternally,
}) =>
    Navigator.of(context).push<void>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) =>
          _CustomerReportScreen(reportId: reportId, userId: userId, setup: setup, action: action, opener: opener),
    ));

class _CustomerReportScreen extends StatefulWidget {
  final String reportId;
  final String userId;
  final SendingSetup setup;
  final ReportAction action;
  final WhatsAppOpener opener;

  const _CustomerReportScreen(
      {required this.reportId, required this.userId, required this.setup, required this.action, required this.opener});

  @override
  State<_CustomerReportScreen> createState() => _CustomerReportScreenState();
}

class _CustomerReportScreenState extends State<_CustomerReportScreen> {
  CustomerReport? _report;
  String? _error;
  String? _note; // result of the last action
  bool _busy = false;
  bool _editing = false;
  String _channel = 'text';

  final _title = TextEditingController();
  final _message = TextEditingController();
  final _extra = TextEditingController();
  Set<String> _shown = {};

  ReportRepository get _repo => context.read<ReportRepository>();

  @override
  void initState() {
    super.initState();
    _load(first: true);
  }

  @override
  void dispose() {
    _title.dispose();
    _message.dispose();
    _extra.dispose();
    super.dispose();
  }

  Future<void> _load({bool first = false}) async {
    try {
      final r = await _repo.getCustomerReport(widget.reportId, widget.userId);
      if (!mounted) return;
      setState(() {
        _report = r;
        _error = null;
      });
      if (first && widget.action == ReportAction.edit) _startEdit();
      if (first && widget.action == ReportAction.send && r.eligible) await _confirmSend();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = serverMessage(e));
    }
  }

  void _startEdit() {
    final r = _report!;
    setState(() {
      _editing = true;
      _note = null;
      _title.text = r.title;
      _message.text = r.message;
      _extra.text = r.note;
      _shown = {for (final f in r.figures.where((f) => f.shown)) f.key};
    });
  }

  /// Runs one server action; its failure is shown, never swallowed.
  Future<void> _run(Future<String?> Function() action) async {
    setState(() {
      _busy = true;
      _note = null;
    });
    String? note;
    try {
      note = await action();
    } on ApiException catch (e) {
      note = serverMessage(e);
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _note = note;
      });
    }
  }

  Future<void> _save() => _run(() async {
        final saved = await _repo.saveCustomerReport(widget.reportId, widget.userId,
            title: _title.text, message: _message.text, note: _extra.text, shownRows: _shown.toList());
        if (!mounted) return null;
        setState(() {
          _report = saved;
          _editing = false;
        });
        return 'Saved. This is what will be sent.';
      });

  Future<void> _reset() => _run(() async {
        await _repo.resetCustomerReport(widget.reportId, widget.userId);
        await _load();
        if (mounted) setState(() => _editing = false);
        return 'Back to the generated report.';
      });

  Future<void> _downloadPdf() => _run(() async {
        final bytes = await _repo.getCustomerReportPdf(widget.reportId, widget.userId);
        if (!mounted) return null;
        final r = _report!;
        final name = 'report-${r.username.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_')}-${r.periodStart ?? 'week'}.pdf';
        final saved = await saveBytesAs(context,
            bytes: Uint8List.fromList(bytes), fileName: name, allowedExtension: 'pdf');
        return saved ? 'PDF saved. Nothing was sent.' : null;
      });

  Future<void> _openManually() => _run(() async {
        final r = _report!;
        // Recorded first: the server re-checks exemption and number, so a refused user's chat is never opened.
        await _repo.recordCustomerReportOpened(widget.reportId, widget.userId, r.previewHash);
        final opened = await widget.opener(WhatsAppLink.waMeUri(r.destination, r.text));
        await _load();
        return opened
            ? 'WhatsApp was opened. Press send there yourself; this app cannot tell whether it was sent.'
            : 'Could not open WhatsApp on this device.';
      });

  Future<void> _confirmSend() async {
    final r = _report!;
    final choice = await showDialog<({bool resend, bool acknowledge})>(
      context: context,
      builder: (_) => _ConfirmSend(report: r, channel: _channel),
    );
    if (choice == null || !mounted) return;
    await _run(() async {
      final sent = await _repo.sendCustomerReport(widget.reportId, widget.userId,
          channel: _channel,
          previewHash: r.previewHash,
          resend: choice.resend,
          acknowledgeUnknown: choice.acknowledge);
      await _load();
      return switch (sent.status) {
        'failed' => 'Failed: ${sent.error ?? 'the provider rejected it.'}',
        'unknown' => 'Outcome unknown: ${sent.error ?? 'no clear answer.'} Check WhatsApp before sending again.',
        _ => customerStatusLabel(sent.status),
      };
    });
    // A refusal (for example the report changed) leaves a stale screen behind: show the current one.
    if (mounted) await _load();
  }

  static const _muted = TextStyle(fontSize: 12.5, color: AppTheme.textMuted);

  Widget _head(CustomerReport r) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(r.username, key: const Key('report-customer'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        Text('${r.weekLabel} · ${Formatters.periodLabel(r.periodStart, r.periodEnd)}', style: _muted),
        Text(r.destination.isEmpty ? 'No WhatsApp number' : '+${r.destination}',
            key: const Key('report-destination'), style: _muted),
        Text('Status: ${customerStatusLabel(r.status)}${r.edited ? ' · wording edited' : ''}',
            key: const Key('report-status'), style: _muted),
        if (r.reason != null)
          Text(r.reason!, style: const TextStyle(fontSize: 12.5, color: AppTheme.danger)),
      ]);

  Widget _view(CustomerReport r) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Report (PDF)', style: TextStyle(fontWeight: FontWeight.w700)),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(r.title, key: const Key('report-title'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              Text('ID: ${r.username}'),
              Text('Week: ${r.weekLabel}'),
              const SizedBox(height: AppSpacing.sm),
              for (final f in r.figures.where((f) => f.shown))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(children: [
                    Expanded(child: Text(f.label)),
                    Text(f.value, key: Key('figure-${f.key}'), style: const TextStyle(fontWeight: FontWeight.w600)),
                  ]),
                ),
              if (r.note.isNotEmpty) ...[const SizedBox(height: AppSpacing.sm), Text(r.note)],
            ]),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        const Text('Text message, exactly as sent', style: TextStyle(fontWeight: FontWeight.w700)),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Text(r.text, key: const Key('report-text')),
          ),
        ),
        const Text('With the PDF, the message above the figures is the caption.', style: _muted),
        const SizedBox(height: AppSpacing.sm),
        Wrap(spacing: AppSpacing.xs, runSpacing: AppSpacing.xs, children: [
          OutlinedButton.icon(
              key: const Key('report-edit'),
              onPressed: _busy ? null : _startEdit,
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Edit')),
          OutlinedButton.icon(
              key: const Key('report-pdf'),
              onPressed: _busy ? null : _downloadPdf,
              icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
              label: const Text('Download PDF')),
          OutlinedButton.icon(
              key: const Key('report-manual'),
              onPressed: (_busy || !r.eligible) ? null : _openManually,
              icon: const Icon(Icons.open_in_new, size: 18),
              label: const Text('Open in WhatsApp')),
        ]),
        const SizedBox(height: AppSpacing.md),
        Wrap(spacing: AppSpacing.xs, children: [
          ChoiceChip(
              key: const Key('channel-text'),
              label: const Text('Text message'),
              selected: _channel == 'text',
              onSelected: (_) => setState(() => _channel = 'text')),
          ChoiceChip(
              key: const Key('channel-document'),
              label: const Text('PDF'),
              selected: _channel == 'document',
              onSelected: widget.setup.documentUnlocked ? (_) => setState(() => _channel = 'document') : null),
        ]),
        if (!widget.setup.documentUnlocked)
          const Text('Sending a PDF is locked until a test PDF has been confirmed (Reports tab → PDF test).',
              style: _muted),
        if (!widget.setup.providerAvailable)
          const Text('WhatsApp sending is not configured on the server.', style: _muted),
        const SizedBox(height: AppSpacing.xs),
        FilledButton.icon(
          key: const Key('report-send'),
          onPressed: (_busy || !r.eligible || !widget.setup.providerAvailable) ? null : _confirmSend,
          icon: _busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.send_outlined, size: 18),
          label: const Text('Send report'),
        ),
        if (r.history.isNotEmpty) ...[
          const Divider(height: AppSpacing.lg),
          const Text('Sending history', style: TextStyle(fontWeight: FontWeight.w700)),
          for (final h in r.history) SendRecordTile(record: h),
        ],
      ]);

  Widget _editor(CustomerReport r) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Edit the wording', style: TextStyle(fontWeight: FontWeight.w700)),
        const Text('Figures come from the calculation and cannot be edited here.', style: _muted),
        const SizedBox(height: AppSpacing.sm),
        TextField(
            key: const Key('edit-title'),
            controller: _title,
            maxLength: 80,
            decoration: const InputDecoration(labelText: 'Report title')),
        TextField(
            key: const Key('edit-message'),
            controller: _message,
            maxLength: 600,
            minLines: 2,
            maxLines: 5,
            decoration: const InputDecoration(labelText: 'Message', alignLabelWithHint: true)),
        TextField(
            key: const Key('edit-note'),
            controller: _extra,
            maxLength: 300,
            minLines: 1,
            maxLines: 4,
            decoration: const InputDecoration(labelText: 'Note (optional)', alignLabelWithHint: true)),
        const Text('Lines included', style: TextStyle(fontWeight: FontWeight.w600)),
        for (final f in r.figures)
          CheckboxListTile(
            key: Key('line-${f.key}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _shown.contains(f.key),
            onChanged: (v) => setState(() => v == true ? _shown.add(f.key) : _shown.remove(f.key)),
            title: Text(f.label),
            secondary: Text(f.value),
          ),
        Wrap(alignment: WrapAlignment.end, spacing: AppSpacing.xs, children: [
          if (r.edited)
            TextButton(key: const Key('edit-reset'), onPressed: _busy ? null : _reset, child: const Text('Reset to generated')),
          TextButton(
              key: const Key('edit-cancel'),
              onPressed: _busy ? null : () => setState(() => _editing = false),
              child: const Text('Cancel')),
          FilledButton(key: const Key('edit-save'), onPressed: _busy ? null : _save, child: const Text('Save')),
        ]),
      ]);

  @override
  Widget build(BuildContext context) {
    final r = _report;
    return Scaffold(
      appBar: AppBar(title: const Text('Customer report')),
      body: _error != null
          ? ErrorView(message: _error!, onRetry: _load)
          : r == null
              ? const LoadingView()
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: ListView(
                      key: const Key('report-scroll'),
                      padding: const EdgeInsets.all(AppSpacing.md),
                      children: [
                        _head(r),
                        if (_note != null)
                          Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.xs),
                            child: Text(_note!,
                                key: const Key('report-result'), style: const TextStyle(fontWeight: FontWeight.w600)),
                          ),
                        const SizedBox(height: AppSpacing.sm),
                        _editing ? _editor(r) : _view(r),
                      ],
                    ),
                  ),
                ),
    );
  }
}

/// The last look before one send.
class _ConfirmSend extends StatefulWidget {
  final CustomerReport report;
  final String channel;

  const _ConfirmSend({required this.report, required this.channel});

  @override
  State<_ConfirmSend> createState() => _ConfirmSendState();
}

class _ConfirmSendState extends State<_ConfirmSend> {
  bool _resend = false;
  bool _checked = false;

  @override
  Widget build(BuildContext context) {
    final r = widget.report;
    final document = widget.channel == 'document';
    final ready = (!r.alreadyAccepted || _resend) && (!r.lastOutcomeUnknown || _checked);
    return AlertDialog(
      key: const Key('send-confirm'),
      scrollable: true,
      title: const Text('Send this report?'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Customer: ${r.username}'),
        Text('To: +${r.destination}'),
        Text('Week: ${r.weekLabel} (${Formatters.periodLabel(r.periodStart, r.periodEnd)})'),
        Text('Channel: ${document ? 'WhatsApp PDF' : 'WhatsApp text message'}'),
        if (document) const Text('Attachment: this customer\'s report PDF'),
        const SizedBox(height: AppSpacing.sm),
        const Text('Message', style: TextStyle(fontWeight: FontWeight.w600)),
        Text(document ? r.message : r.text),
        if (r.alreadyAccepted)
          CheckboxListTile(
            key: const Key('send-again'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _resend,
            onChanged: (v) => setState(() => _resend = v ?? false),
            title: const Text('Already accepted for this week. Send it again.', style: TextStyle(fontSize: 13)),
          ),
        if (r.lastOutcomeUnknown)
          CheckboxListTile(
            key: const Key('send-checked'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _checked,
            onChanged: (v) => setState(() => _checked = v ?? false),
            title: const Text('I checked WhatsApp: the last attempt did not arrive.', style: TextStyle(fontSize: 13)),
          ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          key: const Key('send-confirm-yes'),
          onPressed: ready ? () => Navigator.of(context).pop((resend: _resend, acknowledge: _checked)) : null,
          child: const Text('Confirm Send'),
        ),
      ],
    );
  }
}

class SendRecordTile extends StatelessWidget {
  final SendRecord record;
  final bool showUser;

  const SendRecordTile({super.key, required this.record, this.showUser = false});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('${showUser ? '${record.username} · ' : ''}${customerStatusLabel(record.status)}'),
      subtitle: Text([
        record.channelLabel,
        if (record.destination.isNotEmpty) record.destination,
        record.weekLabel,
        if (record.at != null) Formatters.dateTime(DateTime.tryParse(record.at!)),
        if (record.providerMessageId != null) 'Provider id ${record.providerMessageId}',
        if (record.error != null) record.error!,
      ].join(' · ')),
    );
  }
}
