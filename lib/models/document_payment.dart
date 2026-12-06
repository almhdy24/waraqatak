class PaymentOrigin {
  static const String upfront = 'upfront';
  static const String receipt = 'receipt';
  static const String reversal = 'reversal';
  // S2-02: part of a return credited against the original's open balance;
  // receipt_document_id = the return.
  static const String returnCredit = 'return_credit';
  // S2-06: customer deposit (2130) applied to an invoice: no money moves;
  // receipt_document_id is NULL. Cancelled by a `deposit_reversal` row
  // (negative amount, reverses_payment_id = the applied row).
  static const String depositApplied = 'deposit_applied';
  static const String depositReversal = 'deposit_reversal';

  static bool isDeposit(String? origin) =>
      origin == depositApplied || origin == depositReversal;
}

/// S2-06: refused customer-deposit application / cancellation / edit.
class CustomerDepositException implements Exception {
  static const String invalidInvoice = 'invalid_invoice';
  static const String invalidAmount = 'invalid_amount';
  static const String exceedsBalance = 'exceeds_balance';
  static const String exceedsRemaining = 'exceeds_remaining';
  static const String notFound = 'not_found';
  static const String alreadyReversed = 'already_reversed';
  // A receipt cancel/edit would leave less deposit than already applied.
  static const String depositInUse = 'deposit_in_use';
  // Contact or paid amount of an invoice with applied deposits changed.
  static const String invoiceHasDeposits = 'invoice_has_deposits';
  // S2-R4: invoice date moved after one of its deposit applications.
  static const String invoiceDateAfterDeposit = 'invoice_date_after_deposit';
  // S2-R4: receipt linked to a draft invoice (create or issue).
  static const String draftInvoiceReceipt = 'draft_invoice_receipt';

  final String code;
  final String? detail;
  const CustomerDepositException(this.code, [this.detail]);

  @override
  String toString() =>
      'CustomerDepositException($code${detail == null ? '' : ': $detail'})';
}

class DocumentPayment {
  final int? id;
  final int documentId;
  final double amount;
  final String? paymentMethod;
  final DateTime date;
  final String? notes;
  final int? receiptDocumentId;
  final String? paymentOrigin;
  final String? reference; // transfer / cheque / wallet reference number
  final int? reversesPaymentId; // S2-06: deposit_reversal -> applied row

  const DocumentPayment({
    this.id,
    required this.documentId,
    required this.amount,
    this.paymentMethod,
    required this.date,
    this.notes,
    this.receiptDocumentId,
    this.paymentOrigin,
    this.reference,
    this.reversesPaymentId,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'document_id': documentId,
        'amount': amount,
        'payment_method': paymentMethod,
        'date': date.toIso8601String(),
        'notes': notes,
        'receipt_document_id': receiptDocumentId,
        'payment_origin': paymentOrigin,
        'reference': reference,
        if (reversesPaymentId != null) 'reverses_payment_id': reversesPaymentId,
      };

  factory DocumentPayment.fromMap(Map<String, dynamic> map) => DocumentPayment(
        id: map['id'] as int?,
        documentId: map['document_id'] as int,
        amount: (map['amount'] as num).toDouble(),
        paymentMethod: map['payment_method'] as String?,
        date: DateTime.parse(map['date'] as String),
        notes: map['notes'] as String?,
        receiptDocumentId: map['receipt_document_id'] as int?,
        paymentOrigin: map['payment_origin'] as String?,
        reference: map['reference'] as String?,
        reversesPaymentId: map['reverses_payment_id'] as int?,
      );
}
