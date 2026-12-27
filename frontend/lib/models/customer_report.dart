/// Customer reports: what the server says about one week's customers. Figures arrive formatted; the app
/// never computes or edits them.
library;

List<T> _list<T>(dynamic value, T Function(Map<String, dynamic>) from) =>
    (value as List<dynamic>? ?? const []).map((e) => from(e as Map<String, dynamic>)).toList();

int _int(dynamic value) => (value as num?)?.toInt() ?? 0;

/// What each status means to the admin. "Queued" is never worded as sent or delivered.
String customerStatusLabel(String status) => switch (status) {
      'ready' => 'Ready',
      'draft' => 'Draft (edited)',
      'sending' => 'Sending',
      'queued' => 'Queued (delivery not confirmed)',
      'sent' => 'Sent',
      'delivered' => 'Delivered',
      'failed' => 'Failed',
      'unknown' => 'Unknown: check WhatsApp',
      'skipped' => 'Skipped',
      'opened' => 'Opened in WhatsApp (not confirmed)',
      'not_eligible' => 'Not eligible',
      _ => status,
    };

bool wasAccepted(String status) => status == 'queued' || status == 'sent' || status == 'delivered';

class CustomerRow {
  final String userId;
  final String username;
  final String destination; // masked
  final bool eligible;
  final bool exempt;
  final String? reason;
  final String status;
  final String? error;
  final String? lastAttemptAt;

  CustomerRow.fromJson(Map<String, dynamic> j)
      : userId = j['user_id'] as String,
        username = j['username'] as String? ?? '',
        destination = j['destination'] as String? ?? '',
        eligible = j['eligible'] as bool? ?? false,
        exempt = j['exempt'] as bool? ?? false,
        reason = j['reason'] as String?,
        status = j['status'] as String? ?? '',
        error = j['error'] as String?,
        lastAttemptAt = j['last_attempt_at'] as String?;
}

class SendingSetup {
  final bool providerAvailable;
  final bool textBulkUnlocked;
  final bool documentUnlocked;
  final bool documentTestPending;

  SendingSetup.fromJson(Map<String, dynamic> j)
      : providerAvailable = j['provider_available'] as bool? ?? false,
        textBulkUnlocked = j['text_bulk_unlocked'] as bool? ?? false,
        documentUnlocked = j['document_unlocked'] as bool? ?? false,
        documentTestPending = j['document_test_pending'] as bool? ?? false;
}

class CustomerList {
  final String weekLabel;
  final SendingSetup setup;
  final List<CustomerRow> rows;

  CustomerList.fromJson(Map<String, dynamic> j)
      : weekLabel = j['week_label'] as String? ?? '',
        setup = SendingSetup.fromJson(j['setup'] as Map<String, dynamic>),
        rows = _list(j['rows'], CustomerRow.fromJson);
}

class ReportFigure {
  final String key;
  final String label;
  final String value;
  final bool shown;

  ReportFigure.fromJson(Map<String, dynamic> j)
      : key = j['key'] as String,
        label = j['label'] as String,
        value = j['value'] as String,
        shown = j['shown'] as bool? ?? false;
}

class SendRecord {
  final String username;
  final String weekLabel;
  final String channel;
  final String destination; // masked
  final String status;
  final String? error;
  final String? providerMessageId;
  final String? at;

  SendRecord.fromJson(Map<String, dynamic> j)
      : username = j['username'] as String? ?? '',
        weekLabel = j['week_label'] as String? ?? '',
        channel = j['channel'] as String? ?? '',
        destination = j['destination'] as String? ?? '',
        status = j['status'] as String? ?? '',
        error = j['error'] as String?,
        providerMessageId = j['provider_message_id'] as String?,
        at = j['at'] as String?;

  String get channelLabel => switch (channel) {
        'document' => 'PDF',
        'manual' => 'Manual',
        _ => 'Text message',
      };
}

class CustomerReport {
  final String userId;
  final String username;
  final String weekLabel;
  final String? periodStart;
  final String? periodEnd;
  final String destination;
  final bool eligible;
  final String? reason;
  final String title;
  final String message;
  final String note;
  final List<ReportFigure> figures;
  final String text;
  final String previewHash;
  final bool edited;
  final String status;
  final List<SendRecord> history;

  CustomerReport.fromJson(Map<String, dynamic> j)
      : userId = j['user_id'] as String,
        username = j['username'] as String? ?? '',
        weekLabel = j['week_label'] as String? ?? '',
        periodStart = j['period_start'] as String?,
        periodEnd = j['period_end'] as String?,
        destination = j['destination'] as String? ?? '',
        eligible = j['eligible'] as bool? ?? false,
        reason = j['reason'] as String?,
        title = j['title'] as String? ?? '',
        message = j['message'] as String? ?? '',
        note = j['note'] as String? ?? '',
        figures = _list(j['figures'], ReportFigure.fromJson),
        text = j['text'] as String? ?? '',
        previewHash = j['preview_hash'] as String? ?? '',
        edited = j['edited'] as bool? ?? false,
        status = j['status'] as String? ?? '',
        history = _list(j['history'], SendRecord.fromJson);

  bool get alreadyAccepted => history.any((h) => wasAccepted(h.status));

  /// The newest real attempt ended without an answer.
  bool get lastOutcomeUnknown {
    final attempts = history.where((h) => h.status != 'skipped' && h.status != 'opened');
    return attempts.isNotEmpty && attempts.first.status == 'unknown';
  }
}

class Recipient {
  final String userId;
  final String username;
  final String destination;
  final String previewHash;
  final String message;
  final String? reason;

  Recipient.fromJson(Map<String, dynamic> j)
      : userId = j['user_id'] as String,
        username = j['username'] as String? ?? '',
        destination = j['destination'] as String? ?? '',
        previewHash = j['preview_hash'] as String? ?? '',
        message = j['message'] as String? ?? '',
        reason = j['reason'] as String?;
}

class BulkSummary {
  final String weekLabel;
  final String? periodStart;
  final String? periodEnd;
  final int selected;
  final List<Recipient> eligible;
  final List<Recipient> exempt;
  final List<Recipient> invalidContact;
  final List<Recipient> other;

  BulkSummary.fromJson(Map<String, dynamic> j)
      : weekLabel = j['week_label'] as String? ?? '',
        periodStart = j['period_start'] as String?,
        periodEnd = j['period_end'] as String?,
        selected = _int(j['selected']),
        eligible = _list(j['eligible'], Recipient.fromJson),
        exempt = _list(j['exempt'], Recipient.fromJson),
        invalidContact = _list(j['invalid_contact'], Recipient.fromJson),
        other = _list(j['other'], Recipient.fromJson);
}

class ReportBulkProblem {
  final String username;
  final String status;
  final String reason;

  ReportBulkProblem.fromJson(Map<String, dynamic> j)
      : username = j['username'] as String? ?? '',
        status = j['status'] as String? ?? '',
        reason = j['reason'] as String? ?? '';
}

class ReportBulkProgress {
  final String batchId;
  final String status;
  final int total;
  final int queued;
  final int sent;
  final int failed;
  final int unknown;
  final int skipped;
  final int pending;
  final List<ReportBulkProblem> problems;

  ReportBulkProgress.fromJson(Map<String, dynamic> j)
      : batchId = j['batch_id'] as String,
        status = j['status'] as String? ?? '',
        total = _int(j['total']),
        queued = _int(j['queued']),
        sent = _int(j['sent']),
        failed = _int(j['failed']),
        unknown = _int(j['unknown']),
        skipped = _int(j['skipped']),
        pending = _int(j['pending']),
        problems = _list(j['problems'], ReportBulkProblem.fromJson);

  bool get isRunning => status == 'running';
}
