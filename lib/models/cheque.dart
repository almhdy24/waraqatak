/// S2-14: post-dated cheques register.
abstract final class ChequeDirection {
  /// From a customer (clears into a receipt).
  static const String received = 'received';

  /// To a supplier (clears into a payment voucher).
  static const String issued = 'issued';
  static const List<String> values = [received, issued];
}

abstract final class ChequeStatus {
  static const String pending = 'pending';
  static const String cleared = 'cleared';
  static const String bounced = 'bounced';
  static const String cancelled = 'cancelled';
}

class ChequeException implements Exception {
  static const String notFound = 'not_found';
  static const String notPending = 'not_pending';
  static const String invalidAmount = 'invalid_amount';
  static const String invalidData = 'invalid_data';
  static const String invalidDocument = 'invalid_document';
  static const String exceedsBalance = 'exceeds_balance';
  static const String notDueYet = 'not_due_yet';

  final String code;
  const ChequeException(this.code);

  @override
  String toString() => 'ChequeException($code)';
}

class Cheque {
  final int id;
  final String direction;
  final int contactId;
  final String? contactName;
  final String chequeNumber;
  final String? bankName;
  final double amount;
  final DateTime dueDate;
  final String status;
  final int? documentId;
  final String? documentNumber;
  final String? notes;
  final DateTime createdAt;
  final DateTime? clearedAt;
  final DateTime? bouncedAt;

  /// Receipt / voucher ids created when the cheque cleared (comma list).
  final String? paymentDocumentIds;

  const Cheque({
    required this.id,
    required this.direction,
    required this.contactId,
    this.contactName,
    required this.chequeNumber,
    this.bankName,
    required this.amount,
    required this.dueDate,
    required this.status,
    this.documentId,
    this.documentNumber,
    this.notes,
    required this.createdAt,
    this.clearedAt,
    this.bouncedAt,
    this.paymentDocumentIds,
  });

  bool get isPending => status == ChequeStatus.pending;

  factory Cheque.fromMap(Map<String, Object?> m) => Cheque(
    id: m['id'] as int,
    direction: m['direction'] as String,
    contactId: m['contact_id'] as int,
    contactName: m['contact_name'] as String?,
    chequeNumber: m['cheque_number'] as String,
    bankName: m['bank_name'] as String?,
    amount: (m['amount'] as num).toDouble(),
    dueDate: DateTime.parse(m['due_date'] as String),
    status: m['status'] as String,
    documentId: m['document_id'] as int?,
    documentNumber: m['document_number'] as String?,
    notes: m['notes'] as String?,
    createdAt: DateTime.parse(m['created_at'] as String),
    clearedAt: m['cleared_at'] == null
        ? null
        : DateTime.parse(m['cleared_at'] as String),
    bouncedAt: m['bounced_at'] == null
        ? null
        : DateTime.parse(m['bounced_at'] as String),
    paymentDocumentIds: m['payment_document_ids'] as String?,
  );
}
