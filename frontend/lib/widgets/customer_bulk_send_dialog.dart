import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/whatsapp_link.dart';
import '../models/customer_report.dart';
import '../repositories/report_repository.dart';
import 'customer_report_view.dart' show serverMessage;

/// Bulk sending of the selected customers' OWN reports: the server's summary, the admin's confirmation, progress.
Future<void> showCustomerBulkSend(
  BuildContext context, {
  required String reportId,
  required List<String> userIds,
  required SendingSetup setup,
}) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _BulkSend(reportId: reportId, userIds: userIds, setup: setup),
    );

class _BulkSend extends StatefulWidget {
  final String reportId;
  final List<String> userIds;
  final SendingSetup setup;

  const _BulkSend({required this.reportId, required this.userIds, required this.setup});

  @override
  State<_BulkSend> createState() => _BulkSendState();
}

class _BulkSendState extends State<_BulkSend> {
  String _channel = 'text';
  BulkSummary? _summary;
  ReportBulkProgress? _progress;
  String? _error;
  String? _testResult;
  bool _reviewed = false;
  bool _busy = false;
  late bool _testPassed = widget.setup.textBulkUnlocked;
  final _testNumber = TextEditingController();
  Timer? _poll;
  int _pollFailures = 0;

  ReportRepository get _repo => context.read<ReportRepository>();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _testNumber.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final channel = _channel;
    setState(() {
      _summary = null;
      _error = null;
      _reviewed = false;
    });
    try {
      final s = await _repo.customerReportBulkSummary(widget.reportId, widget.userIds, channel);
      if (mounted && channel == _channel) setState(() => _summary = s);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = serverMessage(e));
    }
  }

  Future<void> _sendTest() async {
    final number = _testNumber.text.trim();
    if (!WhatsAppLink.isUsableNumber(number)) {
      setState(() => _testResult = 'Enter a valid test number with the country code.');
      return;
    }
    setState(() => _busy = true);
    try {
      final (status, error) = await _repo.sendWhatsAppTest(
          number: number, message: 'Test message from Numberspeaks. No action needed.');
      _testPassed = status == 'queued' || status == 'sent';
      _testResult = _testPassed
          ? 'Test accepted by the provider. Check that it arrived on that phone.'
          : 'Test not accepted: ${error ?? status}';
    } on ApiException catch (e) {
      _testResult = serverMessage(e);
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _start() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final p = await _repo.startCustomerReportBulk(widget.reportId, _channel, _summary!.eligible);
      if (!mounted) return;
      setState(() {
        _progress = p;
        _busy = false;
      });
      if (p.isRunning) _startPolling(p.batchId);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '${serverMessage(e)} If you are unsure what was sent, check the sending history before trying again.';
      });
    }
  }

  void _startPolling(String batchId) {
    _poll = Timer.periodic(const Duration(seconds: 2), (_) async {
      try {
        final p = await _repo.customerReportBulkProgress(widget.reportId, batchId);
        if (!mounted) return;
        _pollFailures = 0;
        setState(() => _progress = p);
        if (!p.isRunning) _poll?.cancel();
      } on ApiException {
        if (++_pollFailures >= 5 && mounted) {
          _poll?.cancel();
          setState(() => _error = 'Lost contact with the server. The run continues there; '
              'check the sending history for the result.');
        }
      }
    });
  }

  static const _muted = TextStyle(fontSize: 12.5, color: AppTheme.textMuted);

  Widget _group(String title, List<Recipient> people) => people.isEmpty
      ? const SizedBox.shrink()
      : ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text('$title: ${people.length}', style: const TextStyle(fontSize: 13, color: AppTheme.warning)),
          children: [
            for (final p in people)
              ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(p.username.isEmpty ? 'Unknown user' : p.username),
                  subtitle: Text(p.reason ?? '')),
          ],
        );

  List<Widget> _preview(BulkSummary s) => [
        Text('${s.weekLabel} · ${Formatters.periodLabel(s.periodStart, s.periodEnd)}', style: _muted),
        Text('Selected: ${s.selected}', key: const Key('bulk-selected')),
        Text('Eligible recipients: ${s.eligible.length}', key: const Key('bulk-eligible')),
        Text('Excluded by exemption: ${s.exempt.length}', key: const Key('bulk-exempt')),
        Text('Missing or invalid number: ${s.invalidContact.length}', key: const Key('bulk-invalid')),
        Text('Other (already sent, unknown outcome…): ${s.other.length}', key: const Key('bulk-other')),
        Text('Channel: ${_channel == 'document' ? 'WhatsApp PDF' : 'WhatsApp text message'}'),
        _group('Exempt, not sent', s.exempt),
        _group('No usable number, not sent', s.invalidContact),
        _group('Not sent', s.other),
        if (s.eligible.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xs),
          const Text('Recipients (each gets only their own report)', style: TextStyle(fontWeight: FontWeight.w700)),
          for (final p in s.eligible)
            ExpansionTile(
              key: Key('bulk-recipient-${p.userId}'),
              tilePadding: EdgeInsets.zero,
              title: Text('${p.username} · ${p.destination}', style: const TextStyle(fontSize: 13)),
              children: [Text(p.message, style: const TextStyle(fontSize: 13))],
            ),
        ],
        if (_channel == 'text' && !_testPassed) ...[
          const Divider(),
          const Text('Bulk sending is locked until one test message is accepted.', style: _muted),
          TextField(
              key: const Key('bulk-test-number'),
              controller: _testNumber,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(labelText: 'Test number you are authorized to message')),
          OutlinedButton(
              key: const Key('bulk-test-send'), onPressed: _busy ? null : _sendTest, child: const Text('Send test message')),
        ],
        if (_testResult != null) Text(_testResult!, style: _muted),
        CheckboxListTile(
          key: const Key('bulk-reviewed'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _reviewed,
          onChanged: _busy ? null : (v) => setState(() => _reviewed = v ?? false),
          title: Text('I reviewed the ${s.eligible.length} recipient(s) and confirm sending.',
              style: const TextStyle(fontSize: 13)),
        ),
      ];

  List<Widget> _result(ReportBulkProgress p) => [
        Text(p.isRunning ? 'Sending… ${p.pending} to go' : p.status == 'interrupted' ? 'Interrupted on the server.' : 'Finished',
            key: const Key('bulk-state'), style: const TextStyle(fontWeight: FontWeight.w700)),
        Text('Queued: ${p.queued} (delivery not confirmed)', key: const Key('bulk-queued')),
        if (p.sent > 0) Text('Sent: ${p.sent}'),
        Text('Failed: ${p.failed}', key: const Key('bulk-failed')),
        Text('Unknown: ${p.unknown}'),
        Text('Skipped: ${p.skipped}', key: const Key('bulk-skipped')),
        for (final x in p.problems)
          ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text('${x.username}: ${customerStatusLabel(x.status)}'),
              subtitle: Text(x.reason)),
      ];

  @override
  Widget build(BuildContext context) {
    final s = _summary;
    final p = _progress;
    final canSend = s != null && s.eligible.isNotEmpty && _reviewed && !_busy && (_channel != 'text' || _testPassed);
    return PopScope(
      canPop: false,
      child: AlertDialog(
        scrollable: true,
        title: const Text('Send reports'),
        content: SizedBox(
          width: 520,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (p == null) ...[
              Wrap(spacing: AppSpacing.xs, children: [
                ChoiceChip(
                    label: const Text('Text message'),
                    selected: _channel == 'text',
                    onSelected: _busy
                        ? null
                        : (_) {
                            _channel = 'text';
                            _load();
                          }),
                ChoiceChip(
                    key: const Key('bulk-channel-document'),
                    label: const Text('PDF'),
                    selected: _channel == 'document',
                    onSelected: (_busy || !widget.setup.documentUnlocked)
                        ? null
                        : (_) {
                            _channel = 'document';
                            _load();
                          }),
              ]),
              if (s != null)
                ..._preview(s)
              else if (_error == null)
                const Padding(padding: EdgeInsets.all(AppSpacing.lg), child: Center(child: CircularProgressIndicator())),
            ] else
              ..._result(p),
            if (_error != null) Text(_error!, style: const TextStyle(color: AppTheme.danger)),
          ]),
        ),
        actions: [
          TextButton(
              key: const Key('bulk-close'),
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
              child: Text(p == null ? 'Cancel' : p.isRunning ? 'Close (keeps running)' : 'Close')),
          if (p == null)
            FilledButton(
              key: const Key('bulk-confirm'),
              onPressed: canSend ? _start : null,
              child: Text('Confirm & Send ${s?.eligible.length ?? ''}'),
            ),
        ],
      ),
    );
  }
}
