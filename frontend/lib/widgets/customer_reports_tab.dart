import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/whatsapp_link.dart';
import '../models/customer_report.dart';
import '../repositories/report_repository.dart';
import 'customer_bulk_send_dialog.dart';
import 'customer_report_view.dart';
import 'error_view.dart';
import 'loading_view.dart';

/// The Reports tab of the RM Report: each customer's own weekly report - preview, edit, send, history.
/// Its selection is only for sending; it is not the bonus approval checkbox of the Users tab.
class CustomerReportsTab extends StatefulWidget {
  final String reportId;

  const CustomerReportsTab({super.key, required this.reportId});

  @override
  State<CustomerReportsTab> createState() => _CustomerReportsTabState();
}

class _CustomerReportsTabState extends State<CustomerReportsTab> {
  CustomerList? _list;
  String? _error;
  String _query = '';
  final Set<String> _selected = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await context.read<ReportRepository>().getCustomerReports(widget.reportId);
      if (!mounted) return;
      setState(() {
        _list = list;
        _error = null;
        _selected.removeWhere((id) => !list.rows.any((r) => r.userId == id && !r.exempt));
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = serverMessage(e));
    }
  }

  Future<void> _open(CustomerRow row, ReportAction action) async {
    await showCustomerReport(context,
        reportId: widget.reportId, userId: row.userId, setup: _list!.setup, action: action);
    if (mounted) await _load();
  }

  Future<void> _bulk() async {
    await showCustomerBulkSend(context,
        reportId: widget.reportId, userIds: _selected.toList(), setup: _list!.setup);
    if (!mounted) return;
    setState(_selected.clear);
    await _load();
  }

  Future<void> _history() async {
    final repo = context.read<ReportRepository>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      final records = await repo.getCustomerReportHistory(widget.reportId);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          key: const Key('customer-history'),
          scrollable: true,
          title: const Text('Sending history'),
          content: SizedBox(
            width: 520,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (records.isEmpty) const Text('Nothing has been sent for this week.'),
              for (final r in records) SendRecordTile(record: r, showUser: true),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.of(dialog).pop(), child: const Text('Close'))],
        ),
      );
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(serverMessage(e))));
    }
  }

  Future<void> _pdfTest() async {
    await showDialog<void>(
        context: context, builder: (_) => _PdfTest(pending: _list!.setup.documentTestPending));
    if (mounted) await _load();
  }

  static const _muted = TextStyle(fontSize: 12.5, color: AppTheme.textMuted);

  Widget _head(CustomerList list, List<CustomerRow> shown) {
    final eligible = shown.where((r) => r.eligible).map((r) => r.userId).toList();
    final failed = shown.where((r) => r.eligible && r.status == 'failed').map((r) => r.userId).toList();
    final exempt = list.rows.where((r) => r.exempt).length;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(list.weekLabel, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
      const Text('Each customer receives only their own report. This selection does not approve any bonus.',
          style: _muted),
      if (exempt > 0) Text('$exempt Customer Report Exempt: cannot be selected or sent.', style: _muted),
      const SizedBox(height: AppSpacing.xs),
      TextField(
        key: const Key('customer-search'),
        onChanged: (v) => setState(() => _query = v),
        decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search ID', isDense: true),
      ),
      Wrap(spacing: AppSpacing.xs, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text('${_selected.length} selected', key: const Key('customer-selected-count')),
        TextButton(
            key: const Key('customer-select-all'),
            onPressed: eligible.isEmpty ? null : () => setState(() => _selected.addAll(eligible)),
            child: Text('Select all eligible (${eligible.length})')),
        if (failed.isNotEmpty)
          TextButton(
              key: const Key('customer-select-failed'),
              onPressed: () => setState(() {
                    _selected
                      ..clear()
                      ..addAll(failed);
                  }),
              child: Text('Select failed (${failed.length})')),
        if (_selected.isNotEmpty)
          TextButton(
              key: const Key('customer-clear'),
              onPressed: () => setState(_selected.clear),
              child: const Text('Clear')),
      ]),
      Wrap(spacing: AppSpacing.xs, runSpacing: AppSpacing.xs, children: [
        FilledButton.icon(
            key: const Key('customer-bulk-send'),
            onPressed: _selected.isEmpty || !list.setup.providerAvailable ? null : _bulk,
            icon: const Icon(Icons.send_outlined, size: 18),
            label: Text('Send selected (${_selected.length})')),
        OutlinedButton(key: const Key('customer-history-button'), onPressed: _history, child: const Text('History')),
        if (!list.setup.documentUnlocked && list.setup.providerAvailable)
          OutlinedButton(key: const Key('customer-pdf-test'), onPressed: _pdfTest, child: const Text('PDF test')),
      ]),
      if (!list.setup.providerAvailable)
        const Text('WhatsApp sending is not configured on the server. Preview and manual sharing still work.',
            style: _muted),
      const Divider(),
    ]);
  }

  Widget _row(CustomerRow r) => Padding(
        key: Key('customer-${r.userId}'),
        padding: const EdgeInsets.only(bottom: AppSpacing.xs),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Checkbox(
            key: Key('select-customer-${r.userId}'),
            value: _selected.contains(r.userId),
            onChanged: r.exempt
                ? null
                : (v) => setState(() => v == true ? _selected.add(r.userId) : _selected.remove(r.userId)),
          ),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(r.username, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(
                  [
                    customerStatusLabel(r.status),
                    if (r.destination.isNotEmpty) r.destination,
                  ].join(' · '),
                  key: Key('customer-status-${r.userId}'),
                  style: _muted),
              if (r.reason != null) Text(r.reason!, style: const TextStyle(fontSize: 12, color: Colors.deepOrange)),
              if (r.status == 'failed' && r.error != null)
                Text(r.error!, style: const TextStyle(fontSize: 12, color: AppTheme.danger)),
              if (!r.exempt)
                Wrap(children: [
                  TextButton(
                      key: Key('preview-${r.userId}'),
                      onPressed: () => _open(r, ReportAction.preview),
                      child: const Text('Preview')),
                  TextButton(
                      key: Key('edit-${r.userId}'),
                      onPressed: () => _open(r, ReportAction.edit),
                      child: const Text('Edit')),
                  TextButton(
                      key: Key('send-${r.userId}'),
                      onPressed: r.eligible ? () => _open(r, ReportAction.send) : null,
                      child: const Text('Send')),
                ]),
            ]),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final list = _list;
    if (_error != null) return ErrorView(message: _error!, onRetry: _load);
    if (list == null) return const LoadingView();
    final q = _query.trim().toLowerCase();
    final shown = q.isEmpty ? list.rows : list.rows.where((r) => r.username.toLowerCase().contains(q)).toList();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        key: const Key('customer-list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppSpacing.md),
        itemCount: shown.length + 1,
        itemBuilder: (_, i) => i == 0 ? _head(list, shown) : _row(shown[i - 1]),
      ),
    );
  }
}

/// PDF sending is unlocked by the admin seeing a test PDF arrive, not by the provider merely accepting it.
class _PdfTest extends StatefulWidget {
  final bool pending;

  const _PdfTest({required this.pending});

  @override
  State<_PdfTest> createState() => _PdfTestState();
}

class _PdfTestState extends State<_PdfTest> {
  final _number = TextEditingController();
  bool _authorized = false;
  bool _busy = false;
  late bool _pending = widget.pending;
  String? _result;

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  Future<void> _run(Future<String> Function() action) async {
    setState(() => _busy = true);
    try {
      _result = await action();
    } on ApiException catch (e) {
      _result = serverMessage(e);
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _send() => _run(() async {
        if (!WhatsAppLink.isUsableNumber(_number.text)) return 'Enter a valid test number with the country code.';
        final r = await context.read<ReportRepository>().sendReportPdfTest(_number.text.trim());
        _pending = wasAccepted(r.status);
        return _pending
            ? 'Accepted by the provider. Open that phone and check that the PDF really arrived.'
            : 'Not accepted: ${r.error ?? r.status}';
      });

  Future<void> _confirm() => _run(() async {
        await context.read<ReportRepository>().confirmReportPdfTest();
        _pending = false;
        return 'PDF sending is now unlocked.';
      });

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Test PDF sending'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Sends a PDF with no customer data. PDF sending through this provider is not yet proven.'),
        TextField(
            key: const Key('pdf-test-number'),
            controller: _number,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(labelText: 'Test number (with country code)')),
        CheckboxListTile(
          key: const Key('pdf-test-authorized'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _authorized,
          onChanged: (v) => setState(() => _authorized = v ?? false),
          title: const Text('I am authorized to message this number.', style: TextStyle(fontSize: 13)),
        ),
        OutlinedButton(
            key: const Key('pdf-test-send'),
            onPressed: _busy || !_authorized ? null : _send,
            child: const Text('Send test PDF')),
        if (_pending)
          FilledButton(
              key: const Key('pdf-test-arrived'),
              onPressed: _busy ? null : _confirm,
              child: const Text('The test PDF arrived')),
        if (_result != null) Text(_result!),
      ]),
      actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close'))],
    );
  }
}
