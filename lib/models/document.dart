import 'currency.dart';

/// S3-R2: coded errors of owner-equity vouchers and opening balances
/// (localized via ErrorUtils). A [StateError] so existing callers that
/// catch state errors keep working.
class EquityDocumentException extends StateError {
  static const String invalidEquityVoucher = 'invalid_equity_voucher';
  static const String invalidOpening = 'invalid_opening';
  static const String notEditable = 'not_editable';
  static const String openingExists = 'opening_exists';

  final String code;
  EquityDocumentException(this.code) : super(code);
}

/// Document type keys that need shared handling (S2-01).
abstract final class DocumentTypes {
  static const String invoice = 'invoice';
  static const String purchase = 'purchase';
  static const String salesReturn = 'sales_return';
  static const String purchaseReturn = 'purchase_return';

  static bool isReturn(String type) =>
      type == salesReturn || type == purchaseReturn;

  /// Type of the original document a return of [returnType] must point to.
  static String originalTypeFor(String returnType) =>
      returnType == purchaseReturn ? purchase : invoice;
}

/// Why a return document was refused (S2-01). [code] maps to a localized
/// message via `AppLocalizations.returnErrorMessage`.
class ReturnDocumentException implements Exception {
  static const String originalNotFound = 'original_not_found';
  static const String originalWrongType = 'original_wrong_type';
  static const String originalNotIssued = 'original_not_issued';
  static const String lineNotInOriginal = 'line_not_in_original';
  static const String quantityExceeded = 'quantity_exceeded';
  static const String invalidReturn = 'invalid_return';
  static const String hasActiveReturns = 'has_active_returns';
  static const String notSupportedYet = 'not_supported_yet';
  static const String cancelCostAboveAverage = 'cancel_cost_above_average';
  static const String refundNeedsPayments = 'refund_needs_payments';

  final String code;
  final String? detail;
  const ReturnDocumentException(this.code, [this.detail]);

  @override
  String toString() =>
      'ReturnDocumentException($code${detail == null ? '' : ': $detail'})';
}

class Document {
  final int? id;
  final String type;
  final String documentNumber;
  final DateTime date;
  final int? contactId;
  final String? recipientName;
  final String? recipientPhone;
  final String? reference; // receipts/vouchers: transfer / cheque reference
  final double subtotal;
  final double discount;
  final double taxRate;
  final double taxAmount;
  final double total;
  final double paid;
  final double remaining;
  final String? paymentMethod;
  final DateTime? validUntil;
  final String? notes;
  final int? relatedDocumentId;

  /// Returns only: the invoice/purchase this return is taken from (S2-01).
  final int? originalDocumentId;

  /// Standalone expense vouchers only: `expense_categories.id` (S2-05).
  final int? categoryId;

  /// S4-03: stock location (NULL = default warehouse). Only written when
  /// set, so an edit that does not carry it keeps the stored value.
  final int? warehouseId;

  /// S3-07: 'drawing' (owner drawing voucher) / 'contribution' (capital
  /// contribution receipt) on standalone vouchers; null otherwise.
  final String? equityKind;
  final String status;
  final String currencyCode;

  const Document({
    this.id,
    required this.type,
    required this.documentNumber,
    required this.date,
    this.contactId,
    this.recipientName,
    this.recipientPhone,
    this.reference,
    required this.subtotal,
    required this.discount,
    required this.taxRate,
    required this.taxAmount,
    required this.total,
    required this.paid,
    required this.remaining,
    this.paymentMethod,
    this.validUntil,
    this.notes,
    this.relatedDocumentId,
    this.originalDocumentId,
    this.categoryId,
    this.warehouseId,
    this.equityKind,
    this.status = 'issued',
    this.currencyCode = 'SDG',
  });

  String get currencySymbol => Currency.symbolForCode(currencyCode);

  Map<String, dynamic> toMap() => {
    'id': id,
    'type': type,
    'document_number': documentNumber,
    'date': date.toIso8601String(),
    'contact_id': contactId,
    'recipient_name': recipientName,
    'recipient_phone': recipientPhone,
    'reference': reference,
    'subtotal': subtotal,
    'discount': discount,
    'tax_rate': taxRate,
    'tax_amount': taxAmount,
    'total': total,
    'paid': paid,
    'remaining': remaining,
    'payment_method': paymentMethod,
    'valid_until': validUntil?.toIso8601String(),
    'notes': notes,
    'related_document_id': relatedDocumentId,
    if (originalDocumentId != null) 'original_document_id': originalDocumentId,
    if (categoryId != null) 'category_id': categoryId,
    if (warehouseId != null) 'warehouse_id': warehouseId,
    if (equityKind != null) 'equity_kind': equityKind,
    'status': status,
    'currency_code': currencyCode,
  };

  factory Document.fromMap(Map<String, dynamic> map) => Document(
    id: map['id'] as int?,
    type: map['type'] as String,
    documentNumber: map['document_number'] as String,
    date: DateTime.parse(map['date'] as String),
    contactId: map['contact_id'] as int?,
    recipientName: map['recipient_name'] as String?,
    recipientPhone: map['recipient_phone'] as String?,
    reference: map['reference'] as String?,
    subtotal: (map['subtotal'] as num?)?.toDouble() ?? 0,
    discount: (map['discount'] as num?)?.toDouble() ?? 0,
    taxRate: (map['tax_rate'] as num?)?.toDouble() ?? 0,
    taxAmount: (map['tax_amount'] as num?)?.toDouble() ?? 0,
    total: (map['total'] as num?)?.toDouble() ?? 0,
    paid: (map['paid'] as num?)?.toDouble() ?? 0,
    remaining: (map['remaining'] as num?)?.toDouble() ?? 0,
    paymentMethod: map['payment_method'] as String?,
    validUntil: map['valid_until'] != null
        ? DateTime.parse(map['valid_until'] as String)
        : null,
    notes: map['notes'] as String?,
    relatedDocumentId: map['related_document_id'] as int?,
    originalDocumentId: map['original_document_id'] as int?,
    categoryId: map['category_id'] as int?,
    warehouseId: map['warehouse_id'] as int?,
    equityKind: map['equity_kind'] as String?,
    status: map['status'] as String? ?? 'issued',
    currencyCode: map['currency_code'] as String? ?? 'SDG',
  );

  Document copyWith({
    int? id,
    String? type,
    String? documentNumber,
    DateTime? date,
    int? contactId,
    String? recipientName,
    String? recipientPhone,
    String? reference,
    double? subtotal,
    double? discount,
    double? taxRate,
    double? taxAmount,
    double? total,
    double? paid,
    double? remaining,
    String? paymentMethod,
    DateTime? validUntil,
    String? notes,
    int? relatedDocumentId,
    int? originalDocumentId,
    int? categoryId,
    int? warehouseId,
    String? equityKind,
    String? status,
    String? currencyCode,
  }) => Document(
    id: id ?? this.id,
    type: type ?? this.type,
    documentNumber: documentNumber ?? this.documentNumber,
    date: date ?? this.date,
    contactId: contactId ?? this.contactId,
    recipientName: recipientName ?? this.recipientName,
    recipientPhone: recipientPhone ?? this.recipientPhone,
    reference: reference ?? this.reference,
    subtotal: subtotal ?? this.subtotal,
    discount: discount ?? this.discount,
    taxRate: taxRate ?? this.taxRate,
    taxAmount: taxAmount ?? this.taxAmount,
    total: total ?? this.total,
    paid: paid ?? this.paid,
    remaining: remaining ?? this.remaining,
    paymentMethod: paymentMethod ?? this.paymentMethod,
    validUntil: validUntil ?? this.validUntil,
    notes: notes ?? this.notes,
    relatedDocumentId: relatedDocumentId ?? this.relatedDocumentId,
    originalDocumentId: originalDocumentId ?? this.originalDocumentId,
    categoryId: categoryId ?? this.categoryId,
    warehouseId: warehouseId ?? this.warehouseId,
    equityKind: equityKind ?? this.equityKind,
    status: status ?? this.status,
    currencyCode: currencyCode ?? this.currencyCode,
  );
}
