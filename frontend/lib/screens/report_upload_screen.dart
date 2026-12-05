import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../models/upload_report_response.dart';
import '../repositories/report_repository.dart';
import '../routing/app_router.dart';
import '../routing/app_routes.dart';

enum _UploadState { idle, uploading, success, error }

/// Screen 3 — Report Upload.
///
/// Uses POST /api/v1/reports/upload. The PDF can have any number of pages —
/// nothing here checks or limits page count, only that a PDF was selected.
/// After a successful upload the admin reviews (and can correct) the
/// extracted rows before confirming any calculation.
class ReportUploadScreen extends StatefulWidget {
  const ReportUploadScreen({super.key});

  static const int maxPeriodDays = 31;

  /// Why the chosen period can't be uploaded, or null when it is acceptable.
  /// Weeks follow each other automatically, so a week a little ahead of today is normal.
  static const int maxDaysAhead = 366;

  static String? periodProblem(DateTimeRange? period, {DateTime? today}) {
    if (period == null) return 'Select the reporting period (required).';
    if (period.end.isBefore(period.start)) return 'The period end date is before its start date.';
    if (period.end.difference(period.start).inDays >= maxPeriodDays) {
      return 'A reporting period can span at most $maxPeriodDays days.';
    }
    final now = today ?? DateTime.now();
    if (period.start.isAfter(DateTime(now.year, now.month, now.day).add(const Duration(days: maxDaysAhead)))) {
      return 'The period start date is more than a year ahead.';
    }
    return null;
  }

  static final DateTime pickerFirstDate = DateTime(2020);

  static DateTime pickerLastDate(DateTime today) => today.add(const Duration(days: maxDaysAhead + 7));

  /// showDateRangePicker asserts when the initial range is outside [first, last] (it crashed on a
  /// suggested week that started after today), so anything outside is dropped.
  static DateTimeRange? pickerInitialRange(DateTimeRange? current, DateTime today) {
    if (current == null) return null;
    final last = pickerLastDate(today);
    return current.start.isBefore(pickerFirstDate) || current.end.isAfter(last) ? null : current;
  }

  @override
  State<ReportUploadScreen> createState() => _ReportUploadScreenState();
}

class _ReportUploadScreenState extends State<ReportUploadScreen> {
  PlatformFile? _selectedFile;
  _UploadState _state = _UploadState.idle;
  double _progress = 0;
  String? _errorMessage;
  UploadReportResponse? _uploadResponse;

  /// The week this PDF covers. It is filled in automatically with the week right after the latest
  /// report (the current week if there is none yet), so the admin does not type dates every week;
  /// tapping it changes it. Week order comes from these dates only, never from the file name.
  DateTimeRange? _period;
  bool _periodEdited = false;

  /// What the automatic date is based on, e.g. "the week after 30 Nov–6 Dec 2026".
  String _periodSource = '';

  @override
  void initState() {
    super.initState();
    _period = _currentWeek();
    _periodSource = 'the current week';
    _suggestNextWeek();
  }

  static DateTimeRange _currentWeek() {
    final now = DateTime.now();
    final monday = DateTime(now.year, now.month, now.day).subtract(Duration(days: now.weekday - 1));
    return DateTimeRange(start: monday, end: monday.add(const Duration(days: 6)));
  }

  Future<void> _suggestNextWeek() async {
    try {
      final reports = await context.read<ReportRepository>().listReports();
      final latest = reports.where((r) => r.periodEnd != null).toList()
        ..sort((a, b) => b.periodEnd!.compareTo(a.periodEnd!));
      if (latest.isEmpty || !mounted) return;
      final start = DateTime.parse(latest.first.periodStart!);
      final end = DateTime.parse(latest.first.periodEnd!);
      final length = end.difference(start);
      final next = end.add(const Duration(days: 1));
      final label = Formatters.periodLabel(latest.first.periodStart, latest.first.periodEnd);
      setState(() {
        if (_periodEdited) return; // the admin already chose dates
        _period = DateTimeRange(start: next, end: next.add(length));
        _periodSource = 'the week after $label';
      });
    } on ApiException {
      // Keep the current week; the backend still guards duplicates and overlaps.
    }
  }

  Future<void> _pickPeriod() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final first = ReportUploadScreen.pickerFirstDate;
    final last = ReportUploadScreen.pickerLastDate(today);
    final initial = ReportUploadScreen.pickerInitialRange(_period, today);
    final picked = await showDateRangePicker(
      context: context,
      firstDate: first,
      lastDate: last,
      initialDateRange: initial,
      helpText: 'Select the dates this report covers',
    );
    if (picked != null) {
      setState(() {
        _period = picked;
        _periodEdited = true;
        _periodSource = 'chosen by you';
      });
    }
  }

  Future<void> _pickFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;

    final file = result.files.single;
    if (!file.name.toLowerCase().endsWith('.pdf')) {
      setState(() {
        _errorMessage = 'Please select a PDF file.';
        _selectedFile = null;
      });
      return;
    }

    setState(() {
      _selectedFile = file;
      _errorMessage = null;
      _state = _UploadState.idle;
      _uploadResponse = null;
    });
  }

  Future<void> _upload({bool replace = false}) async {
    final file = _selectedFile;
    final period = _period;
    if (file == null || file.bytes == null) {
      setState(() => _errorMessage = 'Please select a PDF file first.');
      return;
    }
    final problem = ReportUploadScreen.periodProblem(period);
    if (problem != null || period == null) {
      setState(() => _errorMessage = problem);
      return;
    }

    setState(() {
      _state = _UploadState.uploading;
      _progress = 0;
      _errorMessage = null;
    });

    final repo = context.read<ReportRepository>();
    try {
      final response = await repo.uploadReport(
        fileBytes: file.bytes!,
        fileName: file.name,
        periodStart: Formatters.isoDate(period.start),
        periodEnd: Formatters.isoDate(period.end),
        replace: replace,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (!mounted) return;
      setState(() {
        _state = _UploadState.success;
        _uploadResponse = response;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      // Same week already imported: only a deliberate, confirmed replace goes on.
      if (!replace && e.statusCode == 409 && e.message.contains('already exists')) {
        setState(() => _state = _UploadState.idle);
        if (await _confirmReplace(period)) {
          await _upload(replace: true);
        }
        return;
      }
      setState(() {
        _state = _UploadState.error;
        _errorMessage = e.userMessage;
      });
    }
  }

  Future<bool> _confirmReplace(DateTimeRange period) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Replace this week?'),
        content: Text(
          'A report for ${Formatters.periodLabel(Formatters.isoDate(period.start), Formatters.isoDate(period.end))} '
          'has already been imported. Replacing it removes that week\'s extracted rows and results '
          '(your referral entries for the week are kept) and imports this PDF instead. '
          'Other weeks are not touched.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Keep existing')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.danger, foregroundColor: Colors.white),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Replace'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Upload Report')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Column(
                  children: [
                    Icon(
                      Icons.picture_as_pdf_outlined,
                      size: 48,
                      color: _selectedFile != null ? AppTheme.primary : Colors.black38,
                    ),
                    const SizedBox(height: AppSpacing.md),
                    if (_selectedFile == null)
                      Text(
                        'Select the PDF report to upload.\nAny number of pages is supported.',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.black54),
                      )
                    else ...[
                      Text(
                        _selectedFile!.name,
                        textAlign: TextAlign.center,
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        _formatFileSize(_selectedFile!.size),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.black54),
                      ),
                    ],
                    const SizedBox(height: AppSpacing.md),
                    OutlinedButton.icon(
                      onPressed: _state == _UploadState.uploading ? null : _pickFile,
                      icon: const Icon(Icons.folder_open_outlined),
                      label: Text(_selectedFile == null ? 'Choose PDF File' : 'Choose Different File'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Card(
              child: Column(
                children: [
                  ListTile(
                    key: const Key('period-tile'),
                    leading: const Icon(Icons.date_range_outlined, color: AppTheme.primary),
                    title: const Text('Reporting period'),
                    subtitle: Text(
                      _period == null
                          ? 'Not selected — choose the dates this PDF covers'
                          : '${Formatters.periodLabel(Formatters.isoDate(_period!.start), Formatters.isoDate(_period!.end))}'
                              '${ReportUploadScreen.periodProblem(_period) == null ? '' : '\n${ReportUploadScreen.periodProblem(_period)} Tap to change.'}',
                      style: TextStyle(
                          color: _period == null || ReportUploadScreen.periodProblem(_period) != null
                              ? AppTheme.danger
                              : null),
                    ),
                    trailing: const Icon(Icons.edit_calendar_outlined),
                    enabled: _state != _UploadState.uploading,
                    onTap: _state == _UploadState.uploading ? null : _pickPeriod,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.md, 0, AppSpacing.md, AppSpacing.sm),
                    child: Text(
                      _periodSource.isEmpty
                          ? 'Tap to change the dates.'
                          : 'Filled in automatically: $_periodSource. Tap to change. Week order and '
                              'previous totals follow these dates, never the file name.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.black54),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            if (_state == _UploadState.uploading) ...[
              LinearProgressIndicator(value: _progress > 0 ? _progress : null),
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Uploading… ${(_progress * 100).clamp(0, 100).toStringAsFixed(0)}%',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (_errorMessage != null && _state != _UploadState.uploading)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.md),
                child: Text(
                  _errorMessage!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppTheme.danger),
                ),
              ),
            if (_state == _UploadState.success && _uploadResponse != null)
              Card(
                color: AppTheme.success.withValues(alpha: 0.08),
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Column(
                    children: [
                      const Icon(Icons.check_circle_outline, color: AppTheme.success, size: 32),
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        'Upload successful',
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(color: AppTheme.success, fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        '${_uploadResponse!.totalRecords} records extracted from '
                        '${_uploadResponse!.pagesProcessed} page(s).',
                        textAlign: TextAlign.center,
                      ),
                      if (_uploadResponse!.warnings.isNotEmpty) ...[
                        const SizedBox(height: AppSpacing.sm),
                        Text(
                          '${_uploadResponse!.warnings.length} warning(s) during extraction.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: AppTheme.warning),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            const SizedBox(height: AppSpacing.lg),
            if (_state == _UploadState.success && _uploadResponse != null)
              ElevatedButton.icon(
                onPressed: () => Navigator.of(context).pushReplacementNamed(
                  AppRoutes.review,
                  arguments: ReviewArgs(
                    reportId: _uploadResponse!.reportId,
                    warnings: _uploadResponse!.warnings,
                  ),
                ),
                icon: const Icon(Icons.fact_check_outlined),
                label: const Text('Review Extracted Data'),
              )
            else
              ElevatedButton.icon(
                key: const Key('upload-button'),
                onPressed: _selectedFile == null || ReportUploadScreen.periodProblem(_period) != null || _state == _UploadState.uploading
                    ? null
                    : () => _upload(),
                icon: const Icon(Icons.upload_outlined),
                label: const Text('Upload'),
              ),
          ],
        ),
      ),
    );
  }
}
