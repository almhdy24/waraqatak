import '../../models/document.dart';
import '../../models/document_item.dart';
import '../../models/document_payment.dart';
import '../../models/document_status.dart';
import '../../models/product.dart';
import '../../models/stock_movement.dart';
import '../../utils/money_utils.dart';
import 'posting_service.dart';

/// Account classes of the chart of accounts.
enum AccountType { asset, liability, equity, revenue, expense }

class Account {
  final String code;
  final AccountType type;
  const Account(this.code, this.type);

  /// Assets and expenses increase on the debit side.
  bool get debitNormal =>
      type == AccountType.asset || type == AccountType.expense;

  /// S3-01: an account is identified by its code (system constants and
  /// accounts loaded from the `accounts` table compare equal).
  @override
  bool operator ==(Object other) => other is Account && other.code == code;

  @override
  int get hashCode => code.hashCode;
}

/// S3-02: refused chart-of-accounts change (localized via ErrorUtils).
class ChartOfAccountsException implements Exception {
  static const String invalidCode = 'invalid_code';
  static const String codeOutOfRange = 'code_out_of_range';
  static const String duplicateCode = 'duplicate_code';
  static const String nameRequired = 'name_required';
  static const String systemAccount = 'system_account';
  static const String notFound = 'not_found';
  static const String hasJournalLines = 'has_journal_lines';
  static const String invalidParent = 'invalid_parent';
  static const String inUse = 'in_use';
  static const String notMoneyAccount = 'not_money_account'; // S3-03

  final String code;
  const ChartOfAccountsException(this.code);

  @override
  String toString() => 'ChartOfAccountsException($code)';
}

/// S3-01: one row of the `accounts` table (chart of accounts).
class ChartAccount {
  final String code;
  final String nameAr;
  final String nameEn;
  final AccountType type;
  final String? parent;
  final bool isSystem;
  final bool isActive;

  const ChartAccount({
    required this.code,
    required this.nameAr,
    required this.nameEn,
    required this.type,
    this.parent,
    this.isSystem = false,
    this.isActive = true,
  });

  Account get account => Account(code, type);

  String name(bool isArabic) => isArabic ? nameAr : nameEn;

  /// Parses a table row; null when the type is unknown (never guessed).
  static ChartAccount? fromRow(Map<String, Object?> r) {
    final type = AccountType.values
        .where((t) => t.name == r['type'])
        .firstOrNull;
    final code = r['code'] as String?;
    if (type == null || code == null) return null;
    return ChartAccount(
      code: code,
      nameAr: (r['name_ar'] as String?) ?? code,
      nameEn: (r['name_en'] as String?) ?? code,
      type: type,
      parent: r['parent'] as String?,
      isSystem: ((r['is_system'] as num?) ?? 1).toInt() == 1,
      isActive: ((r['is_active'] as num?) ?? 1).toInt() == 1,
    );
  }
}

/// Standard chart of accounts used by the derived ledger. Codes follow the
/// usual 1 assets / 2 liabilities / 3 equity / 4 revenue / 5–6 expenses
/// layout. Names are localized in AppLocalizations.accountName.
class Accounts {
  Accounts._();

  static const cash = Account('1110', AccountType.asset);
  static const bank = Account('1120', AccountType.asset);
  static const receivables = Account('1130', AccountType.asset);
  static const inventory = Account('1140', AccountType.asset);
  static const vatInput = Account('1150', AccountType.asset);
  static const payables = Account('2110', AccountType.liability);
  static const vatOutput = Account('2120', AccountType.liability);
  static const customerDeposits = Account('2130', AccountType.liability);
  static const openingEquity = Account('3100', AccountType.equity);
  // S3-07: owner equity movements (contra-equity drawings, contributions).
  static const ownerDrawings = Account('3200', AccountType.equity);
  static const ownerContributions = Account('3300', AccountType.equity);
  // S3-09: year-end closing target.
  static const retainedEarnings = Account('3400', AccountType.equity);
  static const salesRevenue = Account('4100', AccountType.revenue);
  static const otherIncome = Account('4900', AccountType.revenue);
  static const cogs = Account('5100', AccountType.expense);
  static const inventoryAdjustments = Account('5200', AccountType.expense);
  static const operatingExpenses = Account('6100', AccountType.expense);

  /// Explicit sink for sub-minor-unit rounding differences created when
  /// derived (double) amounts are converted to balanced integer entries
  /// (journal backfill). Reported with operating expenses.
  static const roundingDifference = Account('5900', AccountType.expense);

  static const all = [
    cash,
    bank,
    receivables,
    inventory,
    vatInput,
    payables,
    vatOutput,
    customerDeposits,
    openingEquity,
    ownerDrawings,
    ownerContributions,
    retainedEarnings,
    salesRevenue,
    otherIncome,
    cogs,
    inventoryAdjustments,
    operatingExpenses,
    roundingDifference,
  ];

  static final Map<String, Account> _systemByCode = {
    for (final a in all) a.code: a,
  };

  /// S3-01: chart rows loaded from the `accounts` table (system + user).
  /// System accounts keep their constant type whatever the table says.
  static Map<String, ChartAccount> _chart = const {};

  /// Replaces the loaded chart (see ChartOfAccountsService.load).
  static void setChart(Iterable<ChartAccount> rows) {
    _chart = {for (final r in rows) r.code: r};
  }

  /// Loaded chart rows ordered by code (empty until loaded).
  static List<ChartAccount> get chartRows =>
      _chart.values.toList()..sort((a, b) => a.code.compareTo(b.code));

  /// Chart row of [code], when loaded.
  static ChartAccount? chartRow(String code) => _chart[code];

  /// System accounts followed by loaded user accounts, ordered by code.
  static List<Account> get chart {
    final out = <String, Account>{for (final a in all) a.code: a};
    for (final r in _chart.values) {
      out.putIfAbsent(r.code, () => r.account);
    }
    return out.values.toList()..sort((a, b) => a.code.compareTo(b.code));
  }

  /// S3-R2: type implied by a 4-digit code range (D-S3-02), used for codes
  /// missing from the loaded chart instead of folding them into 6100.
  static AccountType typeOfCode(String code) {
    final c = int.tryParse(code) ?? 6000;
    if (c < 2000) return AccountType.asset;
    if (c < 3000) return AccountType.liability;
    if (c < 4000) return AccountType.equity;
    if (c < 5000) return AccountType.revenue;
    return AccountType.expense;
  }

  /// System constant or loaded user account; null when unknown.
  static Account? tryByCode(String code) =>
      _systemByCode[code] ?? _chart[code]?.account;

  static Account byCode(String code) {
    final a = tryByCode(code);
    if (a == null) throw StateError('Unknown account $code');
    return a;
  }

  /// Payment method key → money account. Legacy rule (and default): 'cash'
  /// is the till; every other method (bank transfer, wallets, cards…) goes
  /// to banks & e-wallets. S3-03: with [map], a method mapped to its own
  /// account (effective from a wall-clock time) uses that account for
  /// documents recorded at or after the change ([at] = the document's
  /// `recorded_at`); older documents keep the legacy/previous account.
  static Account forPaymentMethod(
    String? method, {
    PaymentAccountMap? map,
    String? at,
  }) =>
      map?.resolve(method, at) ??
      (method == null || method == 'cash' ? cash : bank);

  /// The legacy/default account code of a method (no mapping).
  static String defaultCodeForMethod(String? method) =>
      forPaymentMethod(method).code;
}

/// S3-03: one change of a payment method's money account, effective for
/// documents recorded at or after [effectiveAt] (same text format as
/// `documents.recorded_at`).
class PaymentAccountChange {
  final String method;
  final Account account;
  final String effectiveAt;
  const PaymentAccountChange(this.method, this.account, this.effectiveAt);
}

/// S3-03: effective-dated payment method → account mapping. Pure data (safe
/// to send to an isolate). Empty = legacy rule for every document.
class PaymentAccountMap {
  final Map<String, List<PaymentAccountChange>> _byMethod;

  const PaymentAccountMap.empty() : _byMethod = const {};

  PaymentAccountMap(Iterable<PaymentAccountChange> changes)
    : _byMethod = _group(changes);

  static Map<String, List<PaymentAccountChange>> _group(
    Iterable<PaymentAccountChange> changes,
  ) {
    final m = <String, List<PaymentAccountChange>>{};
    for (final c in changes) {
      m.putIfAbsent(c.method, () => []).add(c);
    }
    for (final l in m.values) {
      l.sort((a, b) => a.effectiveAt.compareTo(b.effectiveAt));
    }
    return m;
  }

  bool get isEmpty => _byMethod.isEmpty;

  /// Account in force for [method] at [at]; null = legacy rule (no change
  /// before [at], or a document without `recorded_at`, i.e. recorded before
  /// any mapping could exist).
  Account? resolve(String? method, String? at) {
    if (method == null || at == null) return null;
    final list = _byMethod[method];
    if (list == null) return null;
    Account? out;
    for (final c in list) {
      if (c.effectiveAt.compareTo(at) > 0) break;
      out = c.account;
    }
    return out;
  }
}

class JournalLine {
  final Account account;
  final double debit;
  final double credit;
  final int? contactId;
  const JournalLine(
    this.account, {
    this.debit = 0,
    this.credit = 0,
    this.contactId,
  });
}

/// What produced a journal entry.
enum EntrySource {
  invoice,
  invoicePayment,
  receipt,
  purchase,
  purchasePayment,
  expenseVoucher,
  costOfSales,
  openingStock,
  stockAdjustment,
  salesReturn,
  purchaseReturn,
  returnCost,
  depositApplication, // S2-06: Dr 2130 / Cr 1130, keyed by payment row id
  manual, // S3-06: manual journal entry, keyed by manual_journal_entries.id
  // S3-09: year-end closing entry (manual_journal_entries kind 'closing');
  // left out of the income statement.
  yearEndClosing,
}

class JournalEntry {
  final DateTime date;
  final EntrySource source;
  final int? documentId;
  final String reference;
  final List<JournalLine> lines;
  final bool isCostMissing;

  /// Persisted `source_id` when it is not [documentId] (S2-06: a deposit
  /// application is keyed by its document_payments row id).
  final int? sourceId;

  const JournalEntry({
    required this.date,
    required this.source,
    required this.reference,
    required this.lines,
    this.documentId,
    this.isCostMissing = false,
    this.sourceId,
  });

  double get totalDebit => lines.fold(0, (s, l) => s + l.debit);
  double get totalCredit => lines.fold(0, (s, l) => s + l.credit);

  /// S3-05: the document a ledger line opens (link-through), or null when
  /// the entry is not keyed by a document (stock adjustments / opening
  /// stock are keyed by movement or product, deposit applications by
  /// payment row).
  int? get linkedDocumentId => switch (source) {
    EntrySource.stockAdjustment ||
    EntrySource.openingStock ||
    EntrySource.depositApplication ||
    EntrySource.manual ||
    EntrySource.yearEndClosing => null,
    _ => documentId,
  };
}

/// Everything the ledger is derived from (read-only snapshot).
class LedgerInput {
  final List<Document> documents;
  final Map<int, List<DocumentItem>> itemsByDocument;
  final Map<int, Product> products;
  final List<StockMovement> stockMovements;
  final List<DocumentPayment> payments;

  /// Product prices (purchase price) are in these books' currency. When
  /// false, stock that has no cost in these books is costed at zero and
  /// unrecorded stock is not brought in.
  final bool productPricesApply;

  /// Minor-unit precision of these books' currency (2 for SDG/USD, 3 for
  /// KWD/BHD/…); costs are rounded per event exactly like the journal does.
  final int decimalDigits;

  /// S3-03: payment method → account changes, and `recorded_at` per
  /// document id (documents without one predate any mapping).
  final PaymentAccountMap paymentAccounts;
  final Map<int, String> recordedAt;

  /// S3-06: manual journal entries (base-currency books only), already in
  /// their final form; appended as-is so the journal and the derived
  /// ledger carry the same figures.
  final List<JournalEntry> manualEntries;

  const LedgerInput({
    this.manualEntries = const [],
    required this.documents,
    required this.itemsByDocument,
    required this.products,
    required this.stockMovements,
    this.payments = const [],
    this.productPricesApply = true,
    this.decimalDigits = 2,
    this.paymentAccounts = const PaymentAccountMap.empty(),
    this.recordedAt = const {},
  });
}

/// Builds a double-entry journal from the app's documents.
///
/// The ledger is *derived*: nothing is stored, so it always matches the
/// documents and can never drift. Posting rules:
/// - Invoice: Dr receivables (total) / Cr sales (net) / Cr output VAT.
///   Payments recorded without an active receipt are posted as
///   Dr cash / Cr receivables on the payment's date with its method; any
///   remaining paid amount (older data) on the invoice date.
/// - Payment receipt: Dr cash or bank (by method) / Cr receivables, or other
///   income when not linked to an invoice.
/// - Purchase: Dr inventory (stocked products) or operating expenses
///   (services, free-text lines) / Dr input VAT / Cr payables; amounts paid
///   at creation: Dr payables / Cr cash.
/// - Expense voucher: Dr payables (linked to a purchase) or operating
///   expenses / Cr cash or bank.
/// - Cost of sales and inventory use the perpetual weighted-average cost
///   method (IAS 2): purchases, opening stock and adjustments are replayed in
///   date order per product; each sale is costed at the running average.
/// - Opening stock: Dr inventory / Cr opening balance equity, at the
///   product's purchase price. Stock that predates movement tracking (current
///   stock not explained by any movement) is treated as opening stock too.
///   Stock adjustments: inventory vs inventory adjustments.
/// Drafts, quotations, custom documents and cancelled documents post
/// nothing (cancelled stock movements are ignored with their documents).
class LedgerBuilder {
  LedgerBuilder._();

  static const _eps = 1e-9;

  /// Input of the build in progress (build is synchronous; used to resolve
  /// money accounts in the per-document helpers).
  static LedgerInput? _current;

  static Account _money(Document d, String? method) =>
      Accounts.forPaymentMethod(
        method,
        map: _current?.paymentAccounts,
        at: d.id == null ? null : _current?.recordedAt[d.id],
      );

  static List<JournalEntry> build(LedgerInput input) {
    final previous = _current;
    _current = input;
    try {
      return _build(input);
    } finally {
      _current = previous;
    }
  }

  static List<JournalEntry> _build(LedgerInput input) {
    final entries = <JournalEntry>[];
    final docs = input.documents
        .where(
          (d) =>
              d.status != DocumentStatus.cancelled &&
              d.status != DocumentStatus.draft,
        )
        .toList();
    final byId = {
      for (final d in input.documents)
        if (d.id != null) d.id!: d,
    };

    // Active vouchers set (S2-02: active returns settle their original
    // through `return_credit` payment rows exactly like a linked receipt).
    final activeVoucherIds = docs
        .where(
          (d) =>
              (d.type == 'payment_receipt' ||
                  d.type == 'expense_voucher' ||
                  d.type == 'sales_return' ||
                  d.type == 'purchase_return') &&
              d.id != null,
        )
        .map((d) => d.id!)
        .toSet();
    // Credit rows of ANY return (cancelled ones too) are never own payments;
    // a cancelled return's credit nets to zero with its reversal row.
    final returnIds = {
      for (final d in input.documents)
        if (d.id != null &&
            (d.type == 'sales_return' || d.type == 'purchase_return'))
          d.id!,
    };

    // Payments posted by active linked receipts/vouchers, per parent doc.
    final linkedPaid = <int, double>{};
    final activeLinkIds = <int>{};

    for (final p in input.payments) {
      if (p.receiptDocumentId != null &&
          activeVoucherIds.contains(p.receiptDocumentId) &&
          p.paymentOrigin != PaymentOrigin.reversal &&
          p.amount > _eps) {
        activeLinkIds.add(p.receiptDocumentId!);
        linkedPaid.update(
          p.documentId,
          (v) => v + p.amount,
          ifAbsent: () => p.amount,
        );
      }
    }

    // Historical linked vouchers that might not have document_payments rows
    for (final d in docs) {
      if ((d.type == 'payment_receipt' || d.type == 'expense_voucher') &&
          d.relatedDocumentId != null) {
        if (!activeLinkIds.contains(d.id)) {
          linkedPaid.update(
            d.relatedDocumentId!,
            (v) => v + d.total,
            ifAbsent: () => d.total,
          );
          if (d.id != null) activeLinkIds.add(d.id!);
        }
      }
    }

    // S2-06: customer deposits applied to invoices (non-cash). An applied
    // row not cancelled by a `deposit_reversal` row settles the invoice like
    // a linked receipt and moves the amount 2130 -> 1130 on its own date; a
    // cancelled application nets to zero (journal: append-only reversal at
    // the original date).
    final reversedDepositIds = {
      for (final p in input.payments)
        if (p.paymentOrigin == PaymentOrigin.depositReversal &&
            p.reversesPaymentId != null)
          p.reversesPaymentId!,
    };
    for (final p in input.payments) {
      if (p.paymentOrigin != PaymentOrigin.depositApplied ||
          p.amount <= _eps ||
          reversedDepositIds.contains(p.id)) {
        continue;
      }
      linkedPaid.update(
        p.documentId,
        (v) => v + p.amount,
        ifAbsent: () => p.amount,
      );
      final inv = byId[p.documentId];
      entries.add(
        JournalEntry(
          date: p.date,
          source: EntrySource.depositApplication,
          documentId: p.documentId,
          sourceId: p.id,
          reference: inv?.documentNumber ?? '',
          lines: [
            JournalLine(
              Accounts.customerDeposits,
              debit: p.amount,
              contactId: inv?.contactId,
            ),
            JournalLine(
              Accounts.receivables,
              credit: p.amount,
              contactId: inv?.contactId,
            ),
          ],
        ),
      );
    }

    // Payment rows not covered by an active receipt/voucher, per parent doc.
    final ownPayments = <int, List<DocumentPayment>>{};
    for (final p in input.payments) {
      if (PaymentOrigin.isDeposit(p.paymentOrigin)) continue;
      if (p.receiptDocumentId != null &&
          (activeLinkIds.contains(p.receiptDocumentId) ||
              returnIds.contains(p.receiptDocumentId))) {
        continue;
      }
      if (p.paymentOrigin == PaymentOrigin.reversal || p.amount <= _eps) {
        continue;
      }
      ownPayments.putIfAbsent(p.documentId, () => []).add(p);
    }

    for (final d in docs) {
      switch (d.type) {
        case 'invoice':
          _invoice(d, entries);
          _payments(d, linkedPaid[d.id] ?? 0, ownPayments[d.id], entries);
        case 'purchase':
          _purchase(d, input, entries);
          _payments(d, linkedPaid[d.id] ?? 0, ownPayments[d.id], entries);
        case 'payment_receipt':
          _receipt(d, byId, activeLinkIds, entries);
        case 'expense_voucher':
          _voucher(d, byId, activeLinkIds, entries);
        case 'sales_return':
          _salesReturn(d, entries);
        case 'purchase_return':
          _purchaseReturn(d, input, entries);
      }
    }

    _inventory(input, docs, entries);
    entries.addAll(input.manualEntries); // S3-06

    // Stable by date: same-date entries keep posting order (a document
    // before its payment and its cost of sales).
    final order = {for (var i = 0; i < entries.length; i++) entries[i]: i};
    entries.sort((a, b) {
      final c = a.date.compareTo(b.date);
      return c != 0 ? c : order[a]!.compareTo(order[b]!);
    });
    return entries;
  }

  static void _invoice(Document d, List<JournalEntry> out) {
    final net = d.total - d.taxAmount;
    out.add(
      JournalEntry(
        date: d.date,
        source: EntrySource.invoice,
        documentId: d.id,
        reference: d.documentNumber,
        lines: [
          JournalLine(
            Accounts.receivables,
            debit: d.total,
            contactId: d.contactId,
          ),
          if (net.abs() > _eps)
            JournalLine(
              // S3-08: opening receivable against opening equity.
              d.equityKind == 'opening'
                  ? Accounts.openingEquity
                  : Accounts.salesRevenue,
              credit: net,
            ),
          if (d.taxAmount.abs() > _eps)
            JournalLine(Accounts.vatOutput, credit: d.taxAmount),
        ],
      ),
    );
  }

  /// Settlement of an invoice/purchase not already posted by an active
  /// receipt/voucher. The document's `paid` is authoritative: only
  /// `paid - linked` is posted, first from the payment rows (their date and
  /// method), then any rest on the document date — so nothing is counted
  /// twice even for data recorded before receipts were linked.
  static void _payments(
    Document d,
    double linked,
    List<DocumentPayment>? rows,
    List<JournalEntry> out,
  ) {
    var left = d.paid - linked;
    if (left <= _eps) return;
    final sorted = [...?rows]..sort((a, b) => a.date.compareTo(b.date));
    for (final p in sorted) {
      if (left <= _eps) break;
      final amount = p.amount < left ? p.amount : left;
      if (amount <= _eps) continue;
      out.add(_settlement(d, p.date, p.paymentMethod, amount));
      left -= amount;
    }
    if (left > _eps) out.add(_settlement(d, d.date, d.paymentMethod, left));
  }

  static JournalEntry _settlement(
    Document d,
    DateTime date,
    String? method,
    double amount,
  ) {
    final money = _money(d, method);
    final isSale = d.type == 'invoice';
    return JournalEntry(
      date: date,
      source: isSale ? EntrySource.invoicePayment : EntrySource.purchasePayment,
      documentId: d.id,
      reference: d.documentNumber,
      lines: isSale
          ? [
              JournalLine(money, debit: amount),
              JournalLine(
                Accounts.receivables,
                credit: amount,
                contactId: d.contactId,
              ),
            ]
          : [
              JournalLine(
                Accounts.payables,
                debit: amount,
                contactId: d.contactId,
              ),
              JournalLine(money, credit: amount),
            ],
    );
  }

  static void _purchase(Document d, LedgerInput input, List<JournalEntry> out) {
    final items = input.itemsByDocument[d.id] ?? const <DocumentItem>[];
    final net = d.total - d.taxAmount;
    final isOpening = d.equityKind == 'opening'; // S3-08
    double stocked = 0;
    for (final it in items) {
      if (_isStocked(it, input.products)) stocked += _allocatedNet(d, it);
    }
    final expensed = isOpening ? 0.0 : net - stocked;
    out.add(
      JournalEntry(
        date: d.date,
        source: EntrySource.purchase,
        documentId: d.id,
        reference: d.documentNumber,
        lines: [
          if (isOpening && net.abs() > _eps)
            JournalLine(Accounts.openingEquity, debit: net),
          if (stocked.abs() > _eps)
            JournalLine(Accounts.inventory, debit: stocked),
          if (expensed.abs() > _eps)
            JournalLine(Accounts.operatingExpenses, debit: expensed),
          if (d.taxAmount.abs() > _eps)
            JournalLine(Accounts.vatInput, debit: d.taxAmount),
          JournalLine(
            Accounts.payables,
            credit: d.total,
            contactId: d.contactId,
          ),
        ],
      ),
    );
  }

  /// S2-02: mirror of [_invoice] plus the refund of any excess (doc.paid).
  static void _salesReturn(Document d, List<JournalEntry> out) {
    final net = d.total - d.taxAmount;
    if (d.total.abs() <= _eps) return;
    out.add(
      JournalEntry(
        date: d.date,
        source: EntrySource.salesReturn,
        documentId: d.id,
        reference: d.documentNumber,
        lines: [
          if (net.abs() > _eps) JournalLine(Accounts.salesRevenue, debit: net),
          if (d.taxAmount.abs() > _eps)
            JournalLine(Accounts.vatOutput, debit: d.taxAmount),
          JournalLine(
            Accounts.receivables,
            credit: d.total,
            contactId: d.contactId,
          ),
        ],
      ),
    );
    if (d.paid > _eps) {
      out.add(
        JournalEntry(
          date: d.date,
          source: EntrySource.invoicePayment,
          documentId: d.id,
          reference: d.documentNumber,
          lines: [
            JournalLine(
              Accounts.receivables,
              debit: d.paid,
              contactId: d.contactId,
            ),
            JournalLine(_money(d, d.paymentMethod), credit: d.paid),
          ],
        ),
      );
    }
  }

  /// S2-02: mirror of [_purchase] plus the supplier's refund of any excess.
  static void _purchaseReturn(
    Document d,
    LedgerInput input,
    List<JournalEntry> out,
  ) {
    if (d.total.abs() <= _eps) return;
    final items = input.itemsByDocument[d.id] ?? const <DocumentItem>[];
    final net = d.total - d.taxAmount;
    double stocked = 0;
    for (final it in items) {
      if (_isStocked(it, input.products)) stocked += _allocatedNet(d, it);
    }
    final expensed = net - stocked;
    // S2-R2: same rule as PostingService (value that left stock only).
    var costBack = PostingService.purchaseReturnCostBack(
      d,
      items,
      input.products,
      input.decimalDigits,
    );
    // S2-R3: clamp exactly like PostingService (in minor units).
    final digits = input.decimalDigits;
    costBack = MoneyUtils.fromMinorUnits(
      MoneyUtils.toMinorUnits(
        costBack,
        digits,
      ).clamp(0, MoneyUtils.toMinorUnits(stocked, digits)),
      digits,
    );
    stocked -= costBack;
    out.add(
      JournalEntry(
        date: d.date,
        source: EntrySource.purchaseReturn,
        documentId: d.id,
        reference: d.documentNumber,
        lines: [
          JournalLine(
            Accounts.payables,
            debit: d.total,
            contactId: d.contactId,
          ),
          if (stocked.abs() > _eps)
            JournalLine(Accounts.inventory, credit: stocked),
          if (costBack.abs() > _eps)
            JournalLine(Accounts.cogs, credit: costBack),
          if (expensed.abs() > _eps)
            JournalLine(Accounts.operatingExpenses, credit: expensed),
          if (d.taxAmount.abs() > _eps)
            JournalLine(Accounts.vatInput, credit: d.taxAmount),
        ],
      ),
    );
    if (d.paid > _eps) {
      out.add(
        JournalEntry(
          date: d.date,
          source: EntrySource.purchasePayment,
          documentId: d.id,
          reference: d.documentNumber,
          lines: [
            JournalLine(_money(d, d.paymentMethod), debit: d.paid),
            JournalLine(
              Accounts.payables,
              credit: d.paid,
              contactId: d.contactId,
            ),
          ],
        ),
      );
    }
  }

  static void _receipt(
    Document d,
    Map<int, Document> byId,
    Set<int> activeLinkIds,
    List<JournalEntry> out,
  ) {
    if (d.total.abs() <= _eps) return;
    final parent = d.relatedDocumentId == null
        ? null
        : byId[d.relatedDocumentId];
    final isParentCancelledOrDraftInvoice =
        parent?.type == 'invoice' &&
        (parent!.status == DocumentStatus.cancelled ||
            parent.status == DocumentStatus.draft);

    final Account creditAccount;
    if (d.equityKind == 'contribution') {
      creditAccount = Accounts.ownerContributions; // S3-07
    } else if (isParentCancelledOrDraftInvoice) {
      // Customer advance / credit balance owed back to customer
      creditAccount = Accounts.customerDeposits;
    } else if (d.id != null && activeLinkIds.contains(d.id!)) {
      creditAccount = Accounts.receivables;
    } else if (d.relatedDocumentId != null && parent?.type == 'invoice') {
      creditAccount = Accounts.receivables;
    } else if (d.contactId != null) {
      creditAccount =
          Accounts.customerDeposits; // Customer advance liability (2130)
    } else {
      creditAccount = Accounts.otherIncome;
    }

    out.add(
      JournalEntry(
        date: d.date,
        source: EntrySource.receipt,
        documentId: d.id,
        reference: d.documentNumber,
        lines: [
          JournalLine(_money(d, d.paymentMethod), debit: d.total),
          JournalLine(creditAccount, credit: d.total, contactId: d.contactId),
        ],
      ),
    );
  }

  static void _voucher(
    Document d,
    Map<int, Document> byId,
    Set<int> activeLinkIds,
    List<JournalEntry> out,
  ) {
    if (d.total.abs() <= _eps) return;
    final parent = d.relatedDocumentId == null
        ? null
        : byId[d.relatedDocumentId];
    final isParentCancelledOrDraftPurchase =
        parent?.type == 'purchase' &&
        (parent!.status == DocumentStatus.cancelled ||
            parent.status == DocumentStatus.draft);

    final Account debitAccount;
    if (d.equityKind == 'drawing') {
      debitAccount = Accounts.ownerDrawings; // S3-07
    } else if (isParentCancelledOrDraftPurchase) {
      // Supplier advance / refund receivable owed back by supplier
      debitAccount = Accounts.receivables;
    } else if (d.id != null && activeLinkIds.contains(d.id!)) {
      debitAccount = Accounts.payables;
    } else if (d.relatedDocumentId != null && parent?.type == 'purchase') {
      debitAccount = Accounts.payables;
    } else {
      debitAccount = Accounts.operatingExpenses;
    }

    out.add(
      JournalEntry(
        date: d.date,
        source: EntrySource.expenseVoucher,
        documentId: d.id,
        reference: d.documentNumber,
        lines: [
          JournalLine(debitAccount, debit: d.total, contactId: d.contactId),
          JournalLine(_money(d, d.paymentMethod), credit: d.total),
        ],
      ),
    );
  }

  static bool _isStocked(DocumentItem it, Map<int, Product> products) {
    final p = it.productId == null ? null : products[it.productId];
    return p != null &&
        p.type == Product.typeProduct &&
        it.effectiveBaseQuantity > 0;
  }

  /// Item's share of the document's net amount (after discount, before tax).
  static double _allocatedNet(Document d, DocumentItem it) {
    if (d.subtotal.abs() <= _eps) return 0;
    return it.total / d.subtotal * (d.total - d.taxAmount);
  }

  /// Weighted-average inventory replay → cost of sales, opening stock and
  /// adjustment entries.
  static void _inventory(
    LedgerInput input,
    List<Document> postedDocs,
    List<JournalEntry> out,
  ) {
    final events = <_StockEvent>[];
    // Cost recorded on the sale movement of a (document, product): the
    // average at the time of sale. Used for lines whose document item has no
    // cost (partially oversold), exactly like the journal's provisional cost.
    final saleMovementCost = <(int, int), double>{};
    for (final m in input.stockMovements) {
      if (m.type == StockMovement.typeSale &&
          m.referenceDocumentId != null &&
          m.unitCost != null &&
          m.unitCost! > _eps) {
        saleMovementCost.putIfAbsent((
          m.referenceDocumentId!,
          m.productId,
        ), () => m.unitCost!);
      }
    }
    // S2-02: returns. A sales return brings stock back at the cost recorded
    // on its line (posted Dr 1140 / Cr 5100 like the journal); an uncosted
    // line only counts as explained quantity. A purchase return takes out
    // its allocated net (the 1140 credit is in the return entry itself).
    final uncostedReturnQty = <int, double>{};
    for (final d in postedDocs) {
      if (d.type != 'sales_return' && d.type != 'purchase_return') continue;
      for (final it in input.itemsByDocument[d.id] ?? const <DocumentItem>[]) {
        if (!_isStocked(it, input.products)) continue;
        final q = it.effectiveBaseQuantity;
        if (d.type == 'sales_return') {
          final c = it.unitCost;
          if (c == null || c <= _eps) {
            uncostedReturnQty.update(
              it.productId!,
              (v) => v + q,
              ifAbsent: () => q,
            );
            continue;
          }
          events.add(
            _StockEvent(
              d.date,
              it.productId!,
              q,
              unitCost: c,
              doc: d,
              returnIn: true,
            ),
          );
        } else {
          final allocated = _allocatedNet(d, it);
          final removed = it.unitCost == null
              ? allocated
              : (it.quantity * it.unitCost! < allocated
                    ? it.quantity * it.unitCost!
                    : allocated);
          events.add(
            _StockEvent(
              d.date,
              it.productId!,
              -q,
              unitCost: removed / q,
              doc: d,
              valueOnly: true,
            ),
          );
        }
      }
    }
    for (final d in postedDocs) {
      if (d.type != 'invoice' && d.type != 'purchase') continue;
      for (final it in input.itemsByDocument[d.id] ?? const <DocumentItem>[]) {
        if (!_isStocked(it, input.products)) continue;
        if (d.type == 'purchase') {
          events.add(
            _StockEvent(
              d.date,
              it.productId!,
              it.effectiveBaseQuantity,
              unitCost: _allocatedNet(d, it) / it.effectiveBaseQuantity,
              doc: d,
            ),
          );
        } else {
          events.add(
            _StockEvent(
              d.date,
              it.productId!,
              -it.effectiveBaseQuantity,
              doc: d,
              unitCost:
                  it.unitCost ??
                  it.provisionalUnitCost ??
                  (d.id == null
                      ? null
                      : saleMovementCost[(d.id!, it.productId!)]),
            ),
          );
        }
      }
    }
    for (final m in input.stockMovements) {
      final p = input.products[m.productId];
      if (p == null || p.type != Product.typeProduct) continue;
      if (m.type == StockMovement.typeOpening && m.quantity > 0) {
        final openingCost =
            m.unitCost ??
            (p.costStatus == Product.costStatusKnown ? p.averageCost : null) ??
            (input.productPricesApply && p.purchasePrice > 0
                ? p.purchasePrice
                : null);
        events.add(
          _StockEvent(
            m.date,
            m.productId,
            m.quantity,
            unitCost: openingCost,
            opening: true,
          ),
        );
      } else if (m.type == StockMovement.typeAdjustment && m.quantity != 0) {
        events.add(
          _StockEvent(
            m.date,
            m.productId,
            m.quantity,
            unitCost: m.unitCost,
            adjustment: true,
          ),
        );
      } else if (m.type == StockMovement.typeCancellation && m.quantity > 0) {
        events.add(
          _StockEvent(m.date, m.productId, m.quantity, unitCost: m.unitCost),
        );
      }
    }
    // Stock the records do not explain (e.g. stock entered before movements
    // were tracked) enters as opening stock before the product's first
    // event, so ledger quantities reconcile with the current stock.
    final net = <int, double>{};
    final first = <int, DateTime>{};
    for (final e in events) {
      net.update(
        e.productId,
        (v) => v + e.quantity,
        ifAbsent: () => e.quantity,
      );
      final f = first[e.productId];
      if (f == null || e.date.isBefore(f)) first[e.productId] = e.date;
    }
    for (final e in uncostedReturnQty.entries) {
      net.update(e.key, (v) => v + e.value, ifAbsent: () => e.value);
    }
    // Units sold beyond physical stock (non-strict mode) have a sale event
    // (full document quantity, costed provisionally like the journal does) but
    // no stock movement; they are NOT unexplained opening stock.
    // Only documents processed by the movement-tracked flow (they own at
    // least one sale/cancellation movement, including the zero-quantity
    // oversold marker) qualify; legacy documents without any movement stay
    // on the "unexplained stock = opening stock" path.
    final trackedDocIds = {
      for (final m in input.stockMovements)
        if (m.referenceDocumentId != null &&
            (m.type == StockMovement.typeSale ||
                m.type == StockMovement.typeCancellation))
          m.referenceDocumentId!,
    };
    final postedIds = {
      for (final d in postedDocs)
        if (d.id != null && d.type == 'invoice' && trackedDocIds.contains(d.id))
          d.id!,
    };
    final docSold = <int, double>{};
    for (final d in postedDocs) {
      if (d.type != 'invoice' || !postedIds.contains(d.id)) continue;
      for (final it in input.itemsByDocument[d.id] ?? const <DocumentItem>[]) {
        if (!_isStocked(it, input.products)) continue;
        docSold.update(
          it.productId!,
          (v) => v + it.effectiveBaseQuantity,
          ifAbsent: () => it.effectiveBaseQuantity,
        );
      }
    }
    final backedSold = <int, double>{};
    for (final m in input.stockMovements) {
      if (m.referenceDocumentId == null ||
          !postedIds.contains(m.referenceDocumentId)) {
        continue;
      }
      if (m.type == StockMovement.typeSale ||
          m.type == StockMovement.typeCancellation) {
        backedSold.update(
          m.productId,
          (v) => v - m.quantity,
          ifAbsent: () => -m.quantity,
        );
      }
    }
    for (final p in input.products.values) {
      if (!input.productPricesApply) break;
      if (p.id == null || p.type != Product.typeProduct) continue;
      final oversold = ((docSold[p.id] ?? 0) - (backedSold[p.id] ?? 0));
      final unexplained =
          p.stockQuantity - (net[p.id] ?? 0) - (oversold > _eps ? oversold : 0);
      if (unexplained <= _eps) continue;
      final date =
          first[p.id]?.subtract(const Duration(milliseconds: 1)) ??
          p.createdAt ??
          DateTime(2000);
      final openingCost =
          (p.costStatus == Product.costStatusKnown ? p.averageCost : null) ??
          (input.productPricesApply && p.purchasePrice > 0
              ? p.purchasePrice
              : null);
      if (openingCost == null || openingCost <= 0) continue;
      events.add(
        _StockEvent(
          date,
          p.id!,
          unexplained,
          unitCost: openingCost,
          opening: true,
        ),
      );
    }

    // Same moment: stock in before stock out, so a sale is costed after a
    // purchase recorded at the same time.
    events.sort((a, b) {
      final c = a.date.compareTo(b.date);
      if (c != 0) return c;
      return (b.quantity > 0 ? 1 : 0).compareTo(a.quantity > 0 ? 1 : 0);
    });

    final qty = <int, double>{};
    final value = <int, double>{};
    for (final e in events) {
      final q = qty[e.productId] ?? 0;
      final v = value[e.productId] ?? 0;
      final p = input.products[e.productId]!;

      double? resolvedAvg;
      if (q > _eps && v > _eps) {
        resolvedAvg = v / q;
      } else if (e.unitCost != null && e.unitCost! > 0) {
        resolvedAvg = e.unitCost!;
      } else if (p.costStatus == Product.costStatusKnown &&
          p.averageCost != null &&
          p.averageCost! > 0) {
        resolvedAvg = p.averageCost!;
      } else if (input.productPricesApply && p.purchasePrice > 0) {
        resolvedAvg = p.purchasePrice;
      }

      final avg = resolvedAvg ?? 0.0;

      if (e.returnIn) {
        final cost = MoneyUtils.round(
          e.quantity * e.unitCost!,
          input.decimalDigits,
        );
        qty[e.productId] = q + e.quantity;
        value[e.productId] = v + cost;
        if (cost.abs() > _eps) {
          out.add(
            JournalEntry(
              date: e.date,
              source: EntrySource.returnCost,
              documentId: e.doc?.id,
              reference: e.doc?.documentNumber ?? p.name,
              lines: [
                JournalLine(Accounts.inventory, debit: cost),
                JournalLine(Accounts.cogs, credit: cost),
              ],
            ),
          );
        }
        continue;
      }
      if (e.valueOnly) {
        final newQty = q + e.quantity;
        qty[e.productId] = newQty;
        value[e.productId] = newQty.abs() <= _eps
            ? 0
            : v + e.quantity * (e.unitCost ?? avg);
        continue;
      }

      if (e.quantity > 0 && e.unitCost != null && !e.adjustment) {
        // Purchase or opening stock: enters at its own cost.
        final cost = e.quantity * e.unitCost!;
        qty[e.productId] = q + e.quantity;
        value[e.productId] = v + cost;
        if (e.opening && cost.abs() > _eps) {
          out.add(
            JournalEntry(
              date: e.date,
              source: EntrySource.openingStock,
              reference: p.name,
              lines: [
                JournalLine(Accounts.inventory, debit: cost),
                JournalLine(Accounts.openingEquity, credit: cost),
              ],
            ),
          );
        }
        continue;
      }

      // Sale or adjustment: S1-10 — the RECORDED cost (document line /
      // movement unit cost, the same figure the persisted journal posts) is
      // authoritative; the running average is only a fallback for events
      // that carry no recorded cost. Replaying averages here made reports
      // drift from the journal after purchase edits/cancellations.
      final recorded = e.unitCost;
      final cost = (recorded != null && recorded > _eps)
          ? MoneyUtils.round(e.quantity.abs() * recorded, input.decimalDigits)
          : MoneyUtils.round(e.quantity.abs() * avg, input.decimalDigits);
      final newQty = q + e.quantity;
      qty[e.productId] = newQty;
      value[e.productId] = newQty.abs() <= _eps
          ? 0
          : v + (e.quantity > 0 ? cost : -cost);

      if (!e.adjustment && cost.abs() <= _eps) {
        // Missing COGS: record an explicit journal entry indicating uncosted sale
        // so the income statement can disclose that cost of sales is incomplete
        // rather than silently presenting 100% gross profit.
        out.add(
          JournalEntry(
            date: e.date,
            source: EntrySource.costOfSales,
            documentId: e.doc?.id,
            reference: e.doc?.documentNumber ?? p.name,
            lines: const [],
            isCostMissing: true,
          ),
        );
        continue;
      }

      if (cost.abs() <= _eps) continue;

      if (e.adjustment) {
        final gain = e.quantity > 0;
        out.add(
          JournalEntry(
            date: e.date,
            source: EntrySource.stockAdjustment,
            reference: p.name,
            lines: gain
                ? [
                    JournalLine(Accounts.inventory, debit: cost),
                    JournalLine(Accounts.inventoryAdjustments, credit: cost),
                  ]
                : [
                    JournalLine(Accounts.inventoryAdjustments, debit: cost),
                    JournalLine(Accounts.inventory, credit: cost),
                  ],
          ),
        );
      } else {
        out.add(
          JournalEntry(
            date: e.date,
            source: EntrySource.costOfSales,
            documentId: e.doc?.id,
            reference: e.doc?.documentNumber ?? p.name,
            lines: [
              JournalLine(Accounts.cogs, debit: cost),
              JournalLine(Accounts.inventory, credit: cost),
            ],
          ),
        );
      }
    }
  }
}

class _StockEvent {
  final DateTime date;
  final int productId;
  final double quantity;
  final double? unitCost;
  final Document? doc;
  final bool opening;
  final bool adjustment;
  final bool returnIn; // S2-02 sales return: Dr 1140 / Cr 5100 at unitCost
  final bool valueOnly; // S2-02 purchase return: value out, no entry

  _StockEvent(
    this.date,
    this.productId,
    this.quantity, {
    this.unitCost,
    this.doc,
    this.opening = false,
    this.adjustment = false,
    this.returnIn = false,
    this.valueOnly = false,
  });
}

// ─── Reports ──────────────────────────────────────────────────────────────

class AccountBalance {
  final Account account;
  final double debit;
  final double credit;
  const AccountBalance(this.account, this.debit, this.credit);

  /// Balance on the account's normal side (positive = normal).
  double get balance => account.debitNormal ? debit - credit : credit - debit;
}

class TrialBalance {
  final List<AccountBalance> rows;
  const TrialBalance(this.rows);
  double get totalDebit => rows.fold(0, (s, r) => s + r.debit);
  double get totalCredit => rows.fold(0, (s, r) => s + r.credit);
  bool get isBalanced => (totalDebit - totalCredit).abs() < 0.005;
}

class IncomeStatement {
  final double salesRevenue;
  final double otherIncome;
  final double costOfSales;
  final double inventoryAdjustments;
  final double operatingExpenses;
  final bool hasIncompleteCostOfSales;
  final int uncostedSalesCount;

  const IncomeStatement({
    required this.salesRevenue,
    required this.otherIncome,
    required this.costOfSales,
    required this.inventoryAdjustments,
    required this.operatingExpenses,
    this.hasIncompleteCostOfSales = false,
    this.uncostedSalesCount = 0,
  });

  /// Trusted gross profit only when all sales have known cost of sales; null otherwise.
  double? get trustedGrossProfit =>
      hasIncompleteCostOfSales ? null : grossProfit;

  /// Trusted net profit only when all sales have known cost of sales; null otherwise.
  double? get trustedNetProfit => hasIncompleteCostOfSales ? null : netProfit;

  double get grossProfit => salesRevenue - costOfSales;
  double get netProfit =>
      grossProfit + otherIncome - inventoryAdjustments - operatingExpenses;
}

class BalanceSheet {
  final Map<Account, double> assets;
  final Map<Account, double> liabilities;
  final Map<Account, double> equity;

  /// Cumulative profit up to the report date (not yet closed to equity).
  final double retainedEarnings;

  const BalanceSheet({
    required this.assets,
    required this.liabilities,
    required this.equity,
    required this.retainedEarnings,
  });

  double get totalAssets => assets.values.fold(0, (s, v) => s + v);
  double get totalLiabilities => liabilities.values.fold(0, (s, v) => s + v);
  double get totalEquity =>
      equity.values.fold(0.0, (s, v) => s + v) + retainedEarnings;
  bool get isBalanced =>
      (totalAssets - totalLiabilities - totalEquity).abs() < 0.005;
}

class LedgerLine {
  final JournalEntry entry;
  final double debit;
  final double credit;
  final double runningBalance;
  const LedgerLine(this.entry, this.debit, this.credit, this.runningBalance);
}

class GeneralLedger {
  final Account account;
  final double openingBalance;
  final List<LedgerLine> lines;
  const GeneralLedger(this.account, this.openingBalance, this.lines);

  /// S3-05: contacts that appear on [account]'s lines (filter choices).
  static Set<int> contactsOf(List<JournalEntry> entries, Account account) => {
    for (final e in entries)
      for (final l in e.lines)
        if (l.account == account && l.contactId != null) l.contactId!,
  };
  double get closingBalance =>
      lines.isEmpty ? openingBalance : lines.last.runningBalance;
}

class AccountingReports {
  AccountingReports._();

  static bool _inRange(DateTime d, DateTime? from, DateTime? to) =>
      (from == null || !d.isBefore(from)) && (to == null || !d.isAfter(to));

  static Map<Account, (double, double)> _sums(Iterable<JournalEntry> entries) {
    final m = <Account, (double, double)>{};
    for (final e in entries) {
      for (final l in e.lines) {
        final (d, c) = m[l.account] ?? (0.0, 0.0);
        m[l.account] = (d + l.debit, c + l.credit);
      }
    }
    return m;
  }

  static TrialBalance trialBalance(
    List<JournalEntry> entries, {
    DateTime? from,
    DateTime? to,
  }) {
    final sums = _sums(entries.where((e) => _inRange(e.date, from, to)));
    // System accounts in their usual order, then any other account that has
    // lines (S3-01 user accounts), ordered by code.
    final extra = sums.keys.where((a) => !Accounts.all.contains(a)).toList()
      ..sort((a, b) => a.code.compareTo(b.code));
    return TrialBalance([
      for (final a in [...Accounts.all, ...extra])
        if (sums[a] != null) AccountBalance(a, sums[a]!.$1, sums[a]!.$2),
    ]);
  }

  static IncomeStatement incomeStatement(
    List<JournalEntry> entries, {
    DateTime? from,
    DateTime? to,
  }) {
    // S3-09: closing entries move the year's result to 3400; the income
    // statement of the closed year still shows it.
    final tb = trialBalance(
      entries.where((e) => e.source != EntrySource.yearEndClosing).toList(),
      from: from,
      to: to,
    );
    double bal(Account a) =>
        tb.rows
            .where((r) => r.account == a)
            .map((r) => r.balance)
            .firstOrNull ??
        0;
    final inRange = entries.where((e) => _inRange(e.date, from, to));
    final uncosted = inRange
        .where((e) => e.source == EntrySource.costOfSales && e.isCostMissing)
        .length;
    // S3-R2: user (non-system) revenue/expense accounts count by type, so
    // net profit equals the balance sheet's retained earnings.
    final named = {
      Accounts.salesRevenue,
      Accounts.otherIncome,
      Accounts.cogs,
      Accounts.inventoryAdjustments,
      Accounts.operatingExpenses,
      Accounts.roundingDifference,
    };
    double userRevenue = 0, userExpense = 0;
    for (final r in tb.rows) {
      if (named.contains(r.account)) continue;
      if (r.account.type == AccountType.revenue) userRevenue += r.balance;
      if (r.account.type == AccountType.expense) userExpense += r.balance;
    }
    return IncomeStatement(
      salesRevenue: bal(Accounts.salesRevenue),
      otherIncome: bal(Accounts.otherIncome) + userRevenue,
      costOfSales: bal(Accounts.cogs),
      inventoryAdjustments: bal(Accounts.inventoryAdjustments),
      operatingExpenses:
          bal(Accounts.operatingExpenses) +
          bal(Accounts.roundingDifference) +
          userExpense,
      hasIncompleteCostOfSales: uncosted > 0,
      uncostedSalesCount: uncosted,
    );
  }

  static BalanceSheet balanceSheet(
    List<JournalEntry> entries, {
    DateTime? asOf,
  }) {
    final tb = trialBalance(entries, to: asOf);
    final assets = <Account, double>{};
    final liabilities = <Account, double>{};
    final equity = <Account, double>{};
    double earnings = 0;
    for (final r in tb.rows) {
      switch (r.account.type) {
        case AccountType.asset:
          assets[r.account] = r.balance;
        case AccountType.liability:
          liabilities[r.account] = r.balance;
        case AccountType.equity:
          equity[r.account] = r.balance;
        case AccountType.revenue:
          earnings += r.balance;
        case AccountType.expense:
          earnings -= r.balance;
      }
    }
    return BalanceSheet(
      assets: assets,
      liabilities: liabilities,
      equity: equity,
      retainedEarnings: earnings,
    );
  }

  /// Ledger of [account]: opening balance before [from], then each line in
  /// range with a running balance. S3-05: [contactId] keeps only the lines
  /// of that customer/supplier (opening included).
  /// S3-07: owner equity movements in [from]..[to]: capital contributions
  /// (credit to 3300) and drawings (debit to 3200), net of reversals.
  static ({double contributions, double drawings}) equityMovements(
    List<JournalEntry> entries, {
    DateTime? from,
    DateTime? to,
  }) {
    double c = 0, d = 0;
    for (final e in entries.where((e) => _inRange(e.date, from, to))) {
      for (final l in e.lines) {
        if (l.account == Accounts.ownerContributions) c += l.credit - l.debit;
        if (l.account == Accounts.ownerDrawings) d += l.debit - l.credit;
      }
    }
    return (contributions: c, drawings: d);
  }

  static GeneralLedger generalLedger(
    List<JournalEntry> entries,
    Account account, {
    DateTime? from,
    DateTime? to,
    int? contactId,
  }) {
    double signed(JournalLine l) =>
        account.debitNormal ? l.debit - l.credit : l.credit - l.debit;
    double opening = 0;
    final lines = <LedgerLine>[];
    for (final e in entries) {
      for (final l in e.lines.where(
        (l) =>
            l.account == account &&
            (contactId == null || l.contactId == contactId),
      )) {
        if (from != null && e.date.isBefore(from)) {
          opening += signed(l);
        } else if (_inRange(e.date, from, to)) {
          final prev = lines.isEmpty ? opening : lines.last.runningBalance;
          lines.add(LedgerLine(e, l.debit, l.credit, prev + signed(l)));
        }
      }
    }
    return GeneralLedger(account, opening, lines);
  }
}
