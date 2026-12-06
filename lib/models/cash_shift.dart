/// S2-08: a cashier shift (drawer session). Reporting only: no journal
/// posting. `expected_cash` and `difference` are frozen when it is closed.
class CashShift {
  final int id;
  final String openedBy;
  final String? openedByName;
  final DateTime openedAt;
  final double openingCash;
  final DateTime? closedAt;
  final String? closedBy;
  final double? countedCash;
  final double? expectedCash;
  final double? difference;
  final String? note;

  const CashShift({
    required this.id,
    required this.openedBy,
    this.openedByName,
    required this.openedAt,
    required this.openingCash,
    this.closedAt,
    this.closedBy,
    this.countedCash,
    this.expectedCash,
    this.difference,
    this.note,
  });

  bool get isOpen => closedAt == null;

  factory CashShift.fromMap(Map<String, Object?> m) => CashShift(
    id: m['id'] as int,
    openedBy: m['opened_by'] as String,
    openedByName: m['opened_by_name'] as String?,
    openedAt: DateTime.parse(m['opened_at'] as String),
    openingCash: (m['opening_cash'] as num?)?.toDouble() ?? 0.0,
    closedAt: m['closed_at'] == null
        ? null
        : DateTime.parse(m['closed_at'] as String),
    closedBy: m['closed_by'] as String?,
    countedCash: (m['counted_cash'] as num?)?.toDouble(),
    expectedCash: (m['expected_cash'] as num?)?.toDouble(),
    difference: (m['difference'] as num?)?.toDouble(),
    note: m['note'] as String?,
  );
}

/// Money movements of one shift by cash method (base currency).
class CashShiftTotals {
  final double openingCash;
  final double cashIn;
  final double cashOut;
  final double expectedCash;

  const CashShiftTotals({
    required this.openingCash,
    required this.cashIn,
    required this.cashOut,
    required this.expectedCash,
  });
}

/// S2-08: refused shift operation. [code] is localized by
/// `AppLocalizations.cashShiftErrorMessage`.
class CashShiftException implements Exception {
  static const String alreadyOpen = 'already_open';
  static const String notFound = 'not_found';
  static const String alreadyClosed = 'already_closed';
  static const String notOwner = 'not_owner';
  static const String invalidAmount = 'invalid_amount';
  static const String openShiftRequired = 'open_shift_required';

  final String code;
  const CashShiftException(this.code);

  @override
  String toString() => 'CashShiftException($code)';
}
