import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../models/carry_forward.dart';
import '../models/report_summary.dart';
import '../repositories/report_repository.dart';
import '../widgets/carry_forward_widgets.dart';

/// Carry Forward Bonus — upload the SURPLUS PDF and attach it to ONE weekly report.
///
///  1. The admin picks the target week (nothing is pre-selected unless they came from that week's
///     own card) and the PDF.
///  2. The PDF is read and validated, and a preview shows exactly what would be imported — nothing
///     is saved yet.
///  3. The admin confirms, naming the week once more. A second PDF for the same week is a
///     deliberate, reasoned replacement; the earlier version stays in the history.
///
/// The imported value is reference data: it is shown next to a user's bonus figures and never
/// added to, or subtracted from, any of them.
class CarryForwardUploadScreen extends StatefulWidget {
  /// Optional: the week whose card the admin tapped. It is only a starting selection — the admin
  /// still sees it, can change it, and confirms it before anything is saved.
  final String? initialReportId;

  const CarryForwardUploadScreen({super.key, this.initialReportId});

  @override
  State<CarryForwardUploadScreen> createState() => _CarryForwardUploadScreenState();
}

enum _Step { pick, reading, preview, saving, done }

enum _RowFilter { all, matched, attention }

class _CarryForwardUploadScreenState extends State<CarryForwardUploadScreen> {
  List<ReportSummary> _reports = [];
  bool _loadingReports = true;
  String? _loadError;

  String? _reportId;
  PlatformFile? _file;
  _Step _step = _Step.pick;
  double _progress = 0;
  String? _error;

  CarryForwardPreview? _preview;
  CarryForwardImportResult? _result;
  bool _acknowledge = false;
  _RowFilter _filter = _RowFilter.all;
  final TextEditingController _reason = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadReports();
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _loadReports() async {
    setState(() {
      _loadingReports = true;
      _loadError = null;
    });
    try {
      final reports = await context.read<ReportRepository>().listReports();
      if (!mounted) return;
      setState(() {
        _reports = reports;
        _loadingReports = false;
        if (widget.initialReportId != null && reports.any((r) => r.reportId == widget.initialReportId)) {
          _reportId = widget.initialReportId;
        }
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingReports = false;
        _loadError = e.userMessage;
      });
    }
  }

  ReportSummary? get _report {
    for (final r in _reports) {
      if (r.reportId == _reportId) return r;
    }
    return null;
  }

  String _weekTitle(ReportSummary r) {
    final week = r.periodStart != null ? r.periodLabel : 'No dates';
    return '$week  —  ${r.fileName.isEmpty ? 'Report' : r.fileName}';
  }

  void _resetPreview() {
    _preview = null;
    _result = null;
    _acknowledge = false;
    _reason.clear();
    _error = null;
    _step = _Step.pick;
    _filter = _RowFilter.all;
  }

  Future<void> _pickFile() async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf'], withData: true);
    if (picked == null || picked.files.isEmpty) return;
    final file = picked.files.single;
    if (!file.name.toLowerCase().endsWith('.pdf')) {
      setState(() => _error = 'Please select a PDF file.');
      return;
    }
    setState(() {
      _file = file;
      _resetPreview();
    });
  }

  Future<void> _readPreview() async {
    final report = _report;
    final file = _file;
    if (report == null || file == null || file.bytes == null) return;
    setState(() {
      _step = _Step.reading;
      _progress = 0;
      _error = null;
    });
    try {
      final preview = await context.read<ReportRepository>().previewCarryForward(
            reportId: report.reportId,
            fileBytes: file.bytes!,
            fileName: file.name,
            onProgress: (p) {
              if (mounted) setState(() => _progress = p);
            },
          );
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _step = _Step.preview;
        _acknowledge = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _step = _Step.pick;
        _error = e.userMessage;
      });
    }
  }

  bool get _canConfirm {
    final p = _preview;
    if (p == null || !p.canConfirm || _step != _Step.preview) return false;
    if (p.skippedCount > 0 && !_acknowledge) return false;
    if (p.requiresReplace && _reason.text.trim().length < 3) return false;
    return true;
  }

  Future<void> _confirm() async {
    final p = _preview;
    final report = _report;
    final file = _file;
    if (p == null || report == null || file == null || file.bytes == null) return;

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('carry-forward-confirm-dialog'),
        scrollable: true,
        title: Text(p.requiresReplace ? 'Replace the Carry Forward PDF?' : 'Attach to this week?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Week: ${report.periodStart != null ? report.periodLabel : 'No dates'}',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            Text('Weekly report: ${report.fileName}'),
            const SizedBox(height: 6),
            Text('SURPLUS PDF: ${file.name}'),
            Text('${p.matchedCount} user(s) will get a Carry Forward Bonus value'
                '${p.skippedCount > 0 ? '; ${p.skippedCount} row(s) will not be imported' : ''}.'),
            const SizedBox(height: 8),
            if (p.requiresReplace && p.existingImport != null)
              Text(
                'This replaces version ${p.existingImport!.version} (${p.existingImport!.fileName}). '
                'That version stays in the history.',
              ),
            const SizedBox(height: 8),
            const Text(
              'The values are saved for reference only. Personal Bonus, Referral Bonus, Previous '
              'Balance and Final Payable are not changed.',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          ElevatedButton(
            key: const Key('carry-forward-confirm-yes'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(p.requiresReplace ? 'Replace' : 'Attach'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() {
      _step = _Step.saving;
      _progress = 0;
      _error = null;
    });
    try {
      final result = await context.read<ReportRepository>().importCarryForward(
            reportId: report.reportId,
            fileBytes: file.bytes!,
            fileName: file.name,
            expectedFileHash: p.fileHash,
            acknowledgeSkipped: _acknowledge,
            replace: p.requiresReplace,
            replaceReason: p.requiresReplace ? _reason.text.trim() : null,
            onProgress: (v) {
              if (mounted) setState(() => _progress = v);
            },
          );
      if (!mounted) return;
      setState(() {
        _result = result;
        _step = _Step.done;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _step = _Step.preview;
        _error = e.userMessage;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Carry Forward Bonus')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _intro(),
            const SizedBox(height: AppSpacing.md),
            if (_step == _Step.done && _result != null)
              _doneCard(_result!)
            else ...[
              _pickCard(),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.md),
                  child: Text(_error!,
                      key: const Key('carry-forward-error'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AppTheme.danger)),
                ),
              if (_step == _Step.reading || _step == _Step.saving) ...[
                const SizedBox(height: AppSpacing.md),
                LinearProgressIndicator(value: _progress > 0 && _progress < 1 ? _progress : null),
                const SizedBox(height: AppSpacing.sm),
                Text(_step == _Step.reading ? 'Reading the PDF…' : 'Saving…',
                    textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
              ],
              if (_preview != null && (_step == _Step.preview || _step == _Step.saving)) ...[
                const SizedBox(height: AppSpacing.md),
                _previewCard(_preview!),
                const SizedBox(height: AppSpacing.md),
                _confirmArea(_preview!),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _intro() => Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: kCarryForwardColor.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: kCarryForwardColor.withValues(alpha: 0.20)),
        ),
        child: const Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.history_edu_outlined, color: kCarryForwardColor),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Upload the SURPLUS PDF and choose the week it belongs to. The values are shown as '
                '"$kCarryForwardLabel" for reference only; they never change a bonus or a payable amount.',
                style: TextStyle(fontSize: 13),
              ),
            ),
          ],
        ),
      );

  Widget _pickCard() {
    final busy = _step == _Step.reading || _step == _Step.saving;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('1. Weekly report', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: AppSpacing.sm),
            if (_loadingReports)
              const Center(child: Padding(padding: EdgeInsets.all(AppSpacing.md), child: CircularProgressIndicator()))
            else if (_loadError != null)
              Row(children: [
                Expanded(child: Text(_loadError!, style: const TextStyle(color: AppTheme.danger))),
                TextButton(onPressed: _loadReports, child: const Text('Retry')),
              ])
            else if (_reports.isEmpty)
              const Text('Upload a weekly report first — the SURPLUS PDF is attached to one.',
                  style: TextStyle(color: AppTheme.textMuted))
            else
              DropdownButtonFormField<String>(
                key: const Key('carry-forward-week-dropdown'),
                isExpanded: true,
                initialValue: _reportId,
                hint: const Text('Select the week this PDF belongs to'),
                items: [
                  for (final r in _reports)
                    DropdownMenuItem(
                      value: r.reportId,
                      child: Text(
                        _weekTitle(r) + (r.hasCarryForward ? '  (has SURPLUS PDF)' : ''),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: busy
                    ? null
                    : (v) => setState(() {
                          _reportId = v;
                          _resetPreview();
                        }),
              ),
            if (_report != null && _report!.hasCarryForward) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                'This week already has "${_report!.carryForwardFileName}" (version ${_report!.carryForwardVersion}). '
                'Uploading another PDF replaces it; the earlier version is kept in the history.',
                style: const TextStyle(fontSize: 12.5, color: AppTheme.warning),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            const Text('2. SURPLUS PDF', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              key: const Key('carry-forward-pick-file'),
              onPressed: busy ? null : _pickFile,
              icon: const Icon(Icons.folder_open_outlined),
              label: Text(_file == null ? 'Choose SURPLUS PDF' : _file!.name, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(height: AppSpacing.md),
            ElevatedButton.icon(
              key: const Key('carry-forward-preview-button'),
              onPressed: busy || _reportId == null || _file == null ? null : _readPreview,
              icon: const Icon(Icons.fact_check_outlined),
              label: const Text('Read PDF & Preview'),
            ),
            if (_reportId == null)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('Choose the week first — a PDF is never attached automatically.',
                    textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _previewCard(CarryForwardPreview p) {
    final shown = switch (_filter) {
      _RowFilter.all => p.rows,
      _RowFilter.matched => p.rows.where((r) => r.status.isImported).toList(),
      _RowFilter.attention => p.rows.where((r) => !r.status.isImported).toList(),
    };
    return Card(
      key: const Key('carry-forward-preview'),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Preview — ${p.weekLabel ?? 'selected week'}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
            Text('${p.fileName}  •  ${p.pagesProcessed} page(s)', style: const TextStyle(color: AppTheme.textMuted, fontSize: 12.5)),
            const SizedBox(height: AppSpacing.sm + 2),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _stat('Rows read', '${p.totalRows}', AppTheme.blue),
                _stat('Matched', '${p.matchedCount}', AppTheme.success),
                _stat('With amount', '${p.positiveCount}', AppTheme.success),
                _stat('Explicit 0', '${p.zeroCount}', AppTheme.textMuted),
                _stat('Not in this week', '${p.unmatchedCount}', p.unmatchedCount > 0 ? AppTheme.warning : AppTheme.textMuted),
                _stat('Duplicates', '${p.duplicateCount}', p.duplicateCount > 0 ? AppTheme.warning : AppTheme.textMuted),
                _stat('Invalid amount', '${p.invalidAmountCount}', p.invalidAmountCount > 0 ? AppTheme.danger : AppTheme.textMuted),
                _stat('Unreadable', '${p.parseErrorCount}', p.parseErrorCount > 0 ? AppTheme.danger : AppTheme.textMuted),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text('Total of matched rows: ${Formatters.rupees(p.totalAmount)}', style: const TextStyle(fontWeight: FontWeight.w500)),
            if (p.usersWithoutEntryCount > 0) ...[
              const SizedBox(height: 4),
              Text(
                '${p.usersWithoutEntryCount} of ${p.reportUserCount} user(s) in the weekly report are not in this PDF. '
                'They will show "—", not 0.',
                style: const TextStyle(fontSize: 12.5, color: AppTheme.textMuted),
              ),
            ],
            for (final w in p.warnings)
              Padding(padding: const EdgeInsets.only(top: 4), child: Text('• $w', style: const TextStyle(fontSize: 12, color: AppTheme.warning))),
            if (p.blockingReasons.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.sm),
              for (final reason in p.blockingReasons)
                Container(
                  key: const Key('carry-forward-blocking'),
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.danger.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(reason, style: const TextStyle(color: AppTheme.danger, fontSize: 13)),
                ),
            ],
            const SizedBox(height: AppSpacing.sm),
            SegmentedButton<_RowFilter>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: _RowFilter.all, label: Text('All (${p.rows.length})')),
                ButtonSegment(value: _RowFilter.matched, label: Text('Matched (${p.matchedCount})')),
                ButtonSegment(value: _RowFilter.attention, label: Text('Skipped (${p.skippedCount})')),
              ],
              selected: {_filter},
              onSelectionChanged: (s) => setState(() => _filter = s.first),
            ),
            const SizedBox(height: AppSpacing.sm),
            Container(
              height: 340,
              decoration: BoxDecoration(
                border: Border.all(color: AppTheme.hairline),
                borderRadius: BorderRadius.circular(12),
              ),
              child: shown.isEmpty
                  ? const Center(child: Text('No rows.', style: TextStyle(color: AppTheme.textMuted)))
                  : ListView.separated(
                      itemCount: shown.length,
                      separatorBuilder: (_, __) => const Divider(height: 1, color: AppTheme.hairline),
                      itemBuilder: (context, i) => _rowTile(shown[i]),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stat(String label, String value, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(12)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(value, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 16)),
            Text(label, style: const TextStyle(fontSize: 11, color: AppTheme.textMuted)),
          ],
        ),
      );

  Widget _rowTile(CarryForwardRow r) {
    final color = switch (r.status) {
      CarryForwardRowStatus.matched => AppTheme.success,
      CarryForwardRowStatus.unmatched || CarryForwardRowStatus.duplicate => AppTheme.warning,
      _ => AppTheme.danger,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 34, child: Text('${r.rowNumber}', style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted))),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(r.username.isEmpty ? '(no username)' : r.username, style: const TextStyle(fontWeight: FontWeight.w500)),
                if (r.message != null) Text(r.message!, style: TextStyle(fontSize: 11.5, color: color)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(r.amount == null ? (r.rawAmount.isEmpty ? '—' : r.rawAmount) : Formatters.rupees(r.amount!),
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              _RowChip(label: r.status.label, color: color),
            ],
          ),
        ],
      ),
    );
  }

  Widget _confirmArea(CarryForwardPreview p) {
    final saving = _step == _Step.saving;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (p.requiresReplace && p.existingImport != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.warning.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              'This week already has "${p.existingImport!.fileName}" (version ${p.existingImport!.version}, '
              'submitted ${p.existingImport!.submittedLabel}). Confirming saves this PDF as version '
              '${p.existingImport!.version + 1}; the earlier version stays in the history.',
              style: const TextStyle(fontSize: 13),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            key: const Key('carry-forward-replace-reason'),
            controller: _reason,
            enabled: !saving,
            maxLength: 200,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Why is the PDF being replaced? (required)', border: OutlineInputBorder()),
          ),
        ],
        if (p.skippedCount > 0)
          CheckboxListTile(
            key: const Key('carry-forward-acknowledge'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _acknowledge,
            onChanged: saving ? null : (v) => setState(() => _acknowledge = v ?? false),
            title: Text('I have reviewed the ${p.skippedCount} row(s) that will NOT be imported.',
                style: const TextStyle(fontSize: 13)),
          ),
        const SizedBox(height: AppSpacing.sm),
        ElevatedButton.icon(
          key: const Key('carry-forward-confirm-button'),
          onPressed: _canConfirm ? _confirm : null,
          icon: Icon(p.requiresReplace ? Icons.swap_horiz_rounded : Icons.check_circle_outline),
          label: Text(p.requiresReplace ? 'Replace Carry Forward PDF' : 'Attach to ${p.weekLabel ?? 'this week'}'),
        ),
      ],
    );
  }

  Widget _doneCard(CarryForwardImportResult result) {
    final i = result.imported;
    return Card(
      key: const Key('carry-forward-done'),
      color: AppTheme.success.withValues(alpha: 0.08),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          children: [
            const Icon(Icons.check_circle_outline, color: AppTheme.success, size: 36),
            const SizedBox(height: AppSpacing.sm),
            Text(result.replacedImportId != null ? 'Replaced with version ${i.version}' : 'Carry Forward PDF attached',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(color: AppTheme.success, fontWeight: FontWeight.w600)),
            const SizedBox(height: AppSpacing.xs),
            Text(i.fileName, textAlign: TextAlign.center),
            Text('${i.matchedCount} user(s) imported'
                '${i.skippedCount > 0 ? ' • ${i.skippedCount} row(s) not imported' : ''}',
                textAlign: TextAlign.center),
            Text('Submitted ${i.submittedLabel}', style: const TextStyle(color: AppTheme.textMuted, fontSize: 12.5)),
            const SizedBox(height: AppSpacing.md),
            ElevatedButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Done')),
          ],
        ),
      ),
    );
  }
}

/// A tiny status chip for the preview rows (kept local: the shared TintChip is sized for headers).
class _RowChip extends StatelessWidget {
  final String label;
  final Color color;

  const _RowChip({required this.label, required this.color});

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(top: 2),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
        child: Text(label, style: TextStyle(color: color, fontSize: 10.5, fontWeight: FontWeight.w600)),
      );
}
