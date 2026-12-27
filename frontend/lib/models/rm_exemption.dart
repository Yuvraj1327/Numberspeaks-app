/// Exempted IDs. Mirrors app/schemas/rm_exemption.py.
library;

/// The three exemption types, with the wire value the backend uses.
enum ExemptionType {
  bonus('bonus', 'Bonus Exempt', 'Exempt from RM bonus benefits.'),
  customerReport('customer_report', 'Customer Report Exempt', 'Exempt from customer reports.'),
  both('both', 'Both', 'Exempt from both.');

  final String wire;
  final String label;
  final String meaning;

  const ExemptionType(this.wire, this.label, this.meaning);

  static ExemptionType? fromWire(String? value) {
    for (final t in values) {
      if (t.wire == value) return t;
    }
    return null;
  }
}

class Exemption {
  final String userId;
  final String username;
  final ExemptionType type;
  final String? reason;
  final String? createdAt;
  final String? updatedAt;

  const Exemption({
    required this.userId,
    required this.username,
    required this.type,
    this.reason,
    this.createdAt,
    this.updatedAt,
  });

  factory Exemption.fromJson(Map<String, dynamic> json) => Exemption(
        userId: json['user_id'] as String? ?? '',
        username: json['username'] as String? ?? '',
        // An unknown type is shown as the widest one, never as "not exempt".
        type: ExemptionType.fromWire(json['exemption_type'] as String?) ?? ExemptionType.both,
        reason: json['reason'] as String?,
        createdAt: json['created_at'] as String?,
        updatedAt: json['updated_at'] as String?,
      );
}

class ExemptionEvent {
  final String action; // 'added' | 'changed' | 'removed'
  final String username;
  final ExemptionType? oldType;
  final ExemptionType? newType;
  final String? reason;
  final String? at;

  const ExemptionEvent({
    required this.action,
    required this.username,
    this.oldType,
    this.newType,
    this.reason,
    this.at,
  });

  factory ExemptionEvent.fromJson(Map<String, dynamic> json) => ExemptionEvent(
        action: json['action'] as String? ?? '',
        username: json['username'] as String? ?? '',
        oldType: ExemptionType.fromWire(json['old_type'] as String?),
        newType: ExemptionType.fromWire(json['new_type'] as String?),
        reason: json['reason'] as String?,
        at: json['at'] as String?,
      );
}
