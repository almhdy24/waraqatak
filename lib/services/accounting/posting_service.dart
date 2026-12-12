import '../../models/currency.dart';
import '../../models/document.dart';
import '../../models/document_item.dart';
import '../../models/document_status.dart';
import '../../models/journal_entry_entity.dart';
import '../../models/product.dart';
import '../../utils/money_utils.dart';
import 'journal_draft.dart';
import 'ledger.dart';

/// Pure functional posting engine for Waraqatak.
/// Transforms domain business events into balanced, immutable [JournalEntryDraft] objects.
///
/// Posting rules correspond 1:1 with the reference specifications in
/// `docs/accounting_backbone_design.md` and `lib/services/accounting/ledger.dart`.
class PostingService {
  PostingService._();

  static const String sourceInvoice = 'invoice';
  static const String sourcePurchase = 'purchase';
  static const String sourcePayment = 'payment';
  static const String sourceReceipt = 'receipt';
  static const String sourceVoucher = 'voucher';
  static const String sourceCogs = 'cogs';
  static const String sourceAdjustment = 'stock_adjustment';
  static const String sourceStocktake = 'stocktake';
  static const String sourceOpeningStock = 'opening_stock';
  static const String sourceSalesReturn = 'sales_return';
  static const String sourcePurchaseReturn = 'purchase_return';
  static const String sourceReturnCogs = 'return_cogs';

  /// Generates journal entries for an issued document.
  /// Returns a list of balanced [JournalEntryDraft] objects (e.g. document entry,
  /// upfront settlement entry, and cost of goods sold entry).
  static List<JournalEntryDraft> postDocumentIssued({
    required Document doc,
    required List<DocumentItem> items,
    required Map<int, Product> products,
    required String Function(String prefix) nextEntryNo,
    DateTime? now,
    String origin = 'live',
    Document? parentDoc,
    bool isAllocated = false,
    double? upfrontPaid,

    /// S3-03: money account of [doc]'s payment method in force when the
    /// document was recorded (JournalWriter resolves it); null = legacy rule.
    Account? moneyAccount,
  }) {
    final previous = _moneyOverride;
    _moneyOverride = moneyAccount;
    try {
      return _postDocumentIssued(
        doc: doc,
        items: items,
        products: products,
        nextEntryNo: nextEntryNo,
        now: now,
        origin: origin,
        parentDoc: parentDoc,
        isAllocated: isAllocated,
        upfrontPaid: upfrontPaid,
      );
    } finally {
      _moneyOverride = previous;
    }
  }

  static Account? _moneyOverride;

  static Account _money(Document doc) =>
      _moneyOverride ?? Accounts.forPaymentMethod(doc.paymentMethod);

  static List<JournalEntryDraft> _postDocumentIssued({
    required Document doc,
    required List<DocumentItem> items,
    required Map<int, Product> products,
    required String Function(String prefix) nextEntryNo,
    DateTime? now,
    String origin = 'live',
    Document? parentDoc,
    bool isAllocated = false,
    double? upfrontPaid,
  }) {
    // Drafts and quotations post nothing
    if (doc.status == DocumentStatus.draft ||
        doc.status == DocumentStatus.cancelled ||
        doc.type == 'quotation') {
      return const [];
    }

    final timestamp = now ?? DateTime.now();
    final decimalDigits = Currency.decimalDigitsForCode(doc.currencyCode);
    final results = <JournalEntryDraft>[];

    switch (doc.type) {
      case 'invoice':
        _postInvoice(
          doc: doc,
          items: items,
          products: products,
          decimalDigits: decimalDigits,
          timestamp: timestamp,
          nextEntryNo: nextEntryNo,
          origin: origin,
          out: results,
          upfrontPaid: upfrontPaid,
        );
        break;

      case 'purchase':
        _postPurchase(
          doc: doc,
          items: items,
          products: products,
          decimalDigits: decimalDigits,
          timestamp: timestamp,
          nextEntryNo: nextEntryNo,
          origin: origin,
          out: results,
          upfrontPaid: upfrontPaid,
        );
        break;

      case 'payment_receipt':
        _postReceipt(
          doc: doc,
          decimalDigits: decimalDigits,
          timestamp: timestamp,
          nextEntryNo: nextEntryNo,
          origin: origin,
          out: results,
          parentDoc: parentDoc,
          isAllocated: isAllocated,
        );
        break;

      case 'expense_voucher':
        _postVoucher(
          doc: doc,
          decimalDigits: decimalDigits,
          timestamp: timestamp,
          nextEntryNo: nextEntryNo,
          origin: origin,
          out: results,
          parentDoc: parentDoc,
          isAllocated: isAllocated,
        );
        break;

      case 'sales_return':
        _postSalesReturn(
          doc: doc,
          items: items,
          products: products,
          decimalDigits: decimalDigits,
          timestamp: timestamp,
          nextEntryNo: nextEntryNo,
          origin: origin,
          out: results,
        );
        break;

      case 'purchase_return':
        _postPurchaseReturn(
          doc: doc,
          items: items,
          products: products,
          decimalDigits: decimalDigits,
          timestamp: timestamp,
          nextEntryNo: nextEntryNo,
          origin: origin,
          out: results,
        );
        break;
    }

    return results;
  }

  static void _postInvoice({
    required Document doc,
    required List<DocumentItem> items,
    required Map<int, Product> products,
    required int decimalDigits,
    required DateTime timestamp,
    required String Function(String prefix) nextEntryNo,
    required String origin,
    required List<JournalEntryDraft> out,
    double? upfrontPaid,
  }) {
    final totalMinor = MoneyUtils.toMinorUnits(doc.total, decimalDigits);
    final taxMinor = MoneyUtils.toMinorUnits(doc.taxAmount, decimalDigits);
    final netMinor = totalMinor - taxMinor;

    if (totalMinor > 0) {
      final lines = <JournalLineDraft>[
        JournalLineDraft(
          accountCode: Accounts.receivables.code,
          debitMinor: totalMinor,
          contactId: doc.contactId,
        ),
        if (netMinor > 0)
          JournalLineDraft(
            // S3-08: an opening receivable is brought forward against
            // opening equity, not sold.
            accountCode: doc.equityKind == 'opening'
                ? Accounts.openingEquity.code
                : Accounts.salesRevenue.code,
            creditMinor: netMinor,
          ),
        if (taxMinor > 0)
          JournalLineDraft(
            accountCode: Accounts.vatOutput.code,
            creditMinor: taxMinor,
          ),
      ];

      if (lines.isNotEmpty) {
        out.add(
          JournalEntryDraft(
            entryNo: nextEntryNo('JE-INV'),
            effectiveDate: doc.date,
            postedAt: timestamp,
            sourceType: sourceInvoice,
            sourceId: doc.id,
            memo: 'Invoice ${doc.documentNumber}',
            origin: origin,
            lines: lines,
          ),
        );
      }

      // Upfront settlement recorded with invoice
      final effectiveUpfrontPaid = upfrontPaid ?? doc.paid;
      final paidMinor = MoneyUtils.toMinorUnits(
        effectiveUpfrontPaid,
        decimalDigits,
      );
      if (paidMinor > 0) {
        final moneyAccount = _money(doc);
        out.add(
          JournalEntryDraft(
            entryNo: nextEntryNo('JE-PAY'),
            effectiveDate: doc.date,
            postedAt: timestamp,
            sourceType: sourcePayment,
            settlementKind: 'upfront',
            sourceId: doc.id,
            memo: 'Settlement for Invoice ${doc.documentNumber}',
            origin: origin,
            lines: [
              JournalLineDraft(
                accountCode: moneyAccount.code,
                debitMinor: paidMinor,
              ),
              JournalLineDraft(
                accountCode: Accounts.receivables.code,
                creditMinor: paidMinor,
                contactId: doc.contactId,
              ),
            ],
          ),
        );
      }
    }

    // Cost of Goods Sold for stocked items with known cost
    final cogsLines = <JournalLineDraft>[];
    var hasProvisionalCogs = false;
    for (final it in items) {
      final p = it.productId == null ? null : products[it.productId];
      final isStocked =
          p != null &&
          p.type == Product.typeProduct &&
          it.effectiveBaseQuantity > 0;
      if (!isStocked) continue;

      // F-05: a stocked line without a recorded cost (oversold in non-strict
      // mode) is costed provisionally at the product's last known average
      // cost instead of being silently left out of cost of sales. The
      // document line itself stays uncosted (reports keep flagging it as
      // unreliable); only the journal carries the estimate.
      var unitCost = it.unitCost;
      var provisional = false;
      if (unitCost == null || unitCost <= 0.000000001) {
        final est =
            it.provisionalUnitCost ??
            (p.costStatus == Product.costStatusKnown ? p.averageCost : null);
        if (est != null && est > 0.000000001) {
          unitCost = est;
          provisional = true;
        }
      }
      if (provisional) hasProvisionalCogs = true;
      if (unitCost != null && unitCost > 0.000000001) {
        final lineCost = it.effectiveBaseQuantity * unitCost;
        final costMinor = MoneyUtils.toMinorUnits(lineCost, decimalDigits);
        if (costMinor > 0) {
          cogsLines.add(
            JournalLineDraft(
              accountCode: Accounts.cogs.code,
              debitMinor: costMinor,
              productId: it.productId,
            ),
          );
          cogsLines.add(
            JournalLineDraft(
              accountCode: Accounts.inventory.code,
              creditMinor: costMinor,
              productId: it.productId,
            ),
          );
        }
      }
    }

    if (cogsLines.isNotEmpty) {
      out.add(
        JournalEntryDraft(
          entryNo: nextEntryNo('JE-COGS'),
          effectiveDate: doc.date,
          postedAt: timestamp,
          sourceType: sourceCogs,
          sourceId: doc.id,
          memo: hasProvisionalCogs
              ? 'COGS for Invoice ${doc.documentNumber} (provisional cost)'
              : 'COGS for Invoice ${doc.documentNumber}',
          origin: origin,
          lines: cogsLines,
        ),
      );
    }
  }

  static void _postPurchase({
    required Document doc,
    required List<DocumentItem> items,
    required Map<int, Product> products,
    required int decimalDigits,
    required DateTime timestamp,
    required String Function(String prefix) nextEntryNo,
    required String origin,
    required List<JournalEntryDraft> out,
    double? upfrontPaid,
  }) {
    final totalMinor = MoneyUtils.toMinorUnits(doc.total, decimalDigits);
    final taxMinor = MoneyUtils.toMinorUnits(doc.taxAmount, decimalDigits);
    final netMinor = totalMinor - taxMinor;

    if (totalMinor <= 0) return;

    final isOpening = doc.equityKind == 'opening'; // S3-08
    final (stockedMinor, expensedMinor) = isOpening
        ? (0, 0)
        : _purchaseSplit(doc, items, products, netMinor, decimalDigits);

    final lines = <JournalLineDraft>[
      if (isOpening && netMinor > 0)
        JournalLineDraft(
          accountCode: Accounts.openingEquity.code,
          debitMinor: netMinor,
        ),
      if (stockedMinor > 0)
        JournalLineDraft(
          accountCode: Accounts.inventory.code,
          debitMinor: stockedMinor,
        ),
      if (expensedMinor > 0)
        JournalLineDraft(
          accountCode: Accounts.operatingExpenses.code,
          debitMinor: expensedMinor,
        ),
      if (taxMinor > 0)
        JournalLineDraft(
          accountCode: Accounts.vatInput.code,
          debitMinor: taxMinor,
        ),
      JournalLineDraft(
        accountCode: Accounts.payables.code,
        creditMinor: totalMinor,
        contactId: doc.contactId,
      ),
    ];

    if (lines.isNotEmpty) {
      out.add(
        JournalEntryDraft(
          entryNo: nextEntryNo('JE-PUR'),
          effectiveDate: doc.date,
          postedAt: timestamp,
          sourceType: sourcePurchase,
          sourceId: doc.id,
          memo: 'Purchase ${doc.documentNumber}',
          origin: origin,
          lines: lines,
        ),
      );
    }

    // Upfront settlement recorded with purchase
    final effectiveUpfrontPaid = upfrontPaid ?? doc.paid;
    final paidMinor = MoneyUtils.toMinorUnits(
      effectiveUpfrontPaid,
      decimalDigits,
    );
    if (paidMinor > 0) {
      final moneyAccount = _money(doc);
      out.add(
        JournalEntryDraft(
          entryNo: nextEntryNo('JE-PAY'),
          effectiveDate: doc.date,
          postedAt: timestamp,
          sourceType: sourcePayment,
          settlementKind: 'upfront',
          sourceId: doc.id,
          memo: 'Settlement for Purchase ${doc.documentNumber}',
          origin: origin,
          lines: [
            JournalLineDraft(
              accountCode: Accounts.payables.code,
              debitMinor: paidMinor,
              contactId: doc.contactId,
            ),
            JournalLineDraft(
              accountCode: moneyAccount.code,
              creditMinor: paidMinor,
            ),
          ],
        ),
      );
    }
  }

  /// Net (after discount, before tax) of a purchase-like document split into
  /// the stocked part (inventory 1140) and the rest (expenses), in minor
  /// units. Shared by purchases and purchase returns (S2-02).
  static (int, int) _purchaseSplit(
    Document doc,
    List<DocumentItem> items,
    Map<int, Product> products,
    int netMinor,
    int decimalDigits,
  ) {
    final netAmount = doc.total - doc.taxAmount;

    double stockedNet = 0.0;
    for (final it in items) {
      final p = it.productId == null ? null : products[it.productId];
      final isStocked =
          p != null &&
          p.type == Product.typeProduct &&
          it.effectiveBaseQuantity > 0;
      if (isStocked) {
        if (doc.subtotal > 0.000000001) {
          stockedNet += (it.total / doc.subtotal) * netAmount;
        }
      }
    }

    final hasStocked = items.any((it) {
      final p = it.productId == null ? null : products[it.productId];
      return p != null &&
          p.type == Product.typeProduct &&
          it.effectiveBaseQuantity > 0;
    });
    final hasNonStocked = items.any((it) {
      final p = it.productId == null ? null : products[it.productId];
      return p == null ||
          p.type != Product.typeProduct ||
          it.effectiveBaseQuantity <= 0;
    });

    final int stockedMinor;
    final int expensedMinor;
    if (!hasStocked) {
      stockedMinor = 0;
      expensedMinor = netMinor;
    } else if (!hasNonStocked) {
      stockedMinor = netMinor;
      expensedMinor = 0;
    } else {
      final rawStockedMinor = MoneyUtils.toMinorUnits(
        stockedNet,
        decimalDigits,
      );
      stockedMinor = rawStockedMinor.clamp(0, netMinor);
      expensedMinor = netMinor - stockedMinor;
    }

    return (stockedMinor, expensedMinor);
  }

  /// S2-02 sales return: mirror of the invoice entry (revenue and output tax
  /// back, customer credited), refund of any excess in money, and stock back
  /// in at the cost recorded on the return line (the original sale cost).
  static void _postSalesReturn({
    required Document doc,
    required List<DocumentItem> items,
    required Map<int, Product> products,
    required int decimalDigits,
    required DateTime timestamp,
    required String Function(String prefix) nextEntryNo,
    required String origin,
    required List<JournalEntryDraft> out,
  }) {
    final totalMinor = MoneyUtils.toMinorUnits(doc.total, decimalDigits);
    final taxMinor = MoneyUtils.toMinorUnits(doc.taxAmount, decimalDigits);
    final netMinor = totalMinor - taxMinor;
    if (totalMinor > 0) {
      out.add(
        JournalEntryDraft(
          entryNo: nextEntryNo('JE-SRT'),
          effectiveDate: doc.date,
          postedAt: timestamp,
          sourceType: sourceSalesReturn,
          sourceId: doc.id,
          memo: 'Sales return ${doc.documentNumber}',
          origin: origin,
          lines: [
            if (netMinor > 0)
              JournalLineDraft(
                accountCode: Accounts.salesRevenue.code,
                debitMinor: netMinor,
              ),
            if (taxMinor > 0)
              JournalLineDraft(
                accountCode: Accounts.vatOutput.code,
                debitMinor: taxMinor,
              ),
            JournalLineDraft(
              accountCode: Accounts.receivables.code,
              creditMinor: totalMinor,
              contactId: doc.contactId,
            ),
          ],
        ),
      );
      final refundMinor = MoneyUtils.toMinorUnits(doc.paid, decimalDigits);
      if (refundMinor > 0) {
        out.add(
          JournalEntryDraft(
            entryNo: nextEntryNo('JE-PAY'),
            effectiveDate: doc.date,
            postedAt: timestamp,
            sourceType: sourcePayment,
            settlementKind: 'upfront',
            sourceId: doc.id,
            memo: 'Settlement for Sales return ${doc.documentNumber}',
            origin: origin,
            lines: [
              JournalLineDraft(
                accountCode: Accounts.receivables.code,
                debitMinor: refundMinor,
                contactId: doc.contactId,
              ),
              JournalLineDraft(
                accountCode: _money(doc).code,
                creditMinor: refundMinor,
              ),
            ],
          ),
        );
      }
    }
    final costLines = <JournalLineDraft>[];
    for (final it in items) {
      final p = it.productId == null ? null : products[it.productId];
      if (p == null ||
          p.type != Product.typeProduct ||
          it.effectiveBaseQuantity <= 0) {
        continue;
      }
      final unitCost = it.unitCost;
      if (unitCost == null || unitCost <= 0.000000001) continue;
      final costMinor = MoneyUtils.toMinorUnits(
        it.effectiveBaseQuantity * unitCost,
        decimalDigits,
      );
      if (costMinor <= 0) continue;
      costLines
        ..add(
          JournalLineDraft(
            accountCode: Accounts.inventory.code,
            debitMinor: costMinor,
            productId: it.productId,
          ),
        )
        ..add(
          JournalLineDraft(
            accountCode: Accounts.cogs.code,
            creditMinor: costMinor,
            productId: it.productId,
          ),
        );
    }
    if (costLines.isNotEmpty) {
      out.add(
        JournalEntryDraft(
          entryNo: nextEntryNo('JE-RCOGS'),
          effectiveDate: doc.date,
          postedAt: timestamp,
          sourceType: sourceReturnCogs,
          sourceId: doc.id,
          memo: 'Cost reversal for Sales return ${doc.documentNumber}',
          origin: origin,
          lines: costLines,
        ),
      );
    }
  }

  /// S2-R2: part of a purchase return's stocked net NOT taken out of 1140:
  /// per stocked line, allocated net minus the value that actually left
  /// stock (quantity x the unit cost recorded on the return line), when that
  /// difference is at least one minor unit. Shared with the derived ledger.
  static double purchaseReturnCostBack(
    Document doc,
    List<DocumentItem> items,
    Map<int, Product> products,
    int decimalDigits,
  ) {
    if (doc.subtotal.abs() <= 0.000000001) return 0;
    final minorUnit = 1 / MoneyUtils.toMinorUnits(1, decimalDigits);
    final net = doc.total - doc.taxAmount;
    var back = 0.0;
    for (final it in items) {
      final p = it.productId == null ? null : products[it.productId];
      if (p == null ||
          p.type != Product.typeProduct ||
          it.effectiveBaseQuantity <= 0 ||
          it.unitCost == null) {
        continue;
      }
      final allocated = it.total / doc.subtotal * net;
      final removed = it.quantity * it.unitCost!;
      if (allocated - removed >= minorUnit) back += allocated - removed;
    }
    return back;
  }

  /// S2-02 purchase return: mirror of the purchase entry (payable debited,
  /// inventory/expenses and input tax credited with the same split rule),
  /// and the supplier's refund of any excess received in money.
  static void _postPurchaseReturn({
    required Document doc,
    required List<DocumentItem> items,
    required Map<int, Product> products,
    required int decimalDigits,
    required DateTime timestamp,
    required String Function(String prefix) nextEntryNo,
    required String origin,
    required List<JournalEntryDraft> out,
  }) {
    final totalMinor = MoneyUtils.toMinorUnits(doc.total, decimalDigits);
    final taxMinor = MoneyUtils.toMinorUnits(doc.taxAmount, decimalDigits);
    final netMinor = totalMinor - taxMinor;
    if (totalMinor <= 0) return;
    final (rawStockedMinor, expensedMinor) = _purchaseSplit(
      doc,
      items,
      products,
      netMinor,
      decimalDigits,
    );
    // S2-R2: units that left stock at the current average (below their
    // original cost, D-S2-02) take only that value out of 1140; the rest of
    // their cost was already expensed through cost of sales -> back to 5100.
    final costBackMinor = MoneyUtils.toMinorUnits(
      purchaseReturnCostBack(doc, items, products, decimalDigits),
      decimalDigits,
    ).clamp(0, rawStockedMinor);
    final stockedMinor = rawStockedMinor - costBackMinor;
    out.add(
      JournalEntryDraft(
        entryNo: nextEntryNo('JE-PRT'),
        effectiveDate: doc.date,
        postedAt: timestamp,
        sourceType: sourcePurchaseReturn,
        sourceId: doc.id,
        memo: 'Purchase return ${doc.documentNumber}',
        origin: origin,
        lines: [
          JournalLineDraft(
            accountCode: Accounts.payables.code,
            debitMinor: totalMinor,
            contactId: doc.contactId,
          ),
          if (stockedMinor > 0)
            JournalLineDraft(
              accountCode: Accounts.inventory.code,
              creditMinor: stockedMinor,
            ),
          if (costBackMinor > 0)
            JournalLineDraft(
              accountCode: Accounts.cogs.code,
              creditMinor: costBackMinor,
            ),
          if (expensedMinor > 0)
            JournalLineDraft(
              accountCode: Accounts.operatingExpenses.code,
              creditMinor: expensedMinor,
            ),
          if (taxMinor > 0)
            JournalLineDraft(
              accountCode: Accounts.vatInput.code,
              creditMinor: taxMinor,
            ),
        ],
      ),
    );
    final refundMinor = MoneyUtils.toMinorUnits(doc.paid, decimalDigits);
    if (refundMinor > 0) {
      out.add(
        JournalEntryDraft(
          entryNo: nextEntryNo('JE-PAY'),
          effectiveDate: doc.date,
          postedAt: timestamp,
          sourceType: sourcePayment,
          settlementKind: 'upfront',
          sourceId: doc.id,
          memo: 'Settlement for Purchase return ${doc.documentNumber}',
          origin: origin,
          lines: [
            JournalLineDraft(
              accountCode: _money(doc).code,
              debitMinor: refundMinor,
            ),
            JournalLineDraft(
              accountCode: Accounts.payables.code,
              creditMinor: refundMinor,
              contactId: doc.contactId,
            ),
          ],
        ),
      );
    }
  }

  static void _postReceipt({
    required Document doc,
    required int decimalDigits,
    required DateTime timestamp,
    required String Function(String prefix) nextEntryNo,
    required String origin,
    required List<JournalEntryDraft> out,
    Document? parentDoc,
    bool isAllocated = false,
  }) {
    final totalMinor = MoneyUtils.toMinorUnits(doc.total, decimalDigits);
    if (totalMinor <= 0) return;

    final moneyAccount = _money(doc);
    final String creditAccountCode;
    if (doc.equityKind == 'contribution') {
      creditAccountCode = Accounts.ownerContributions.code; // S3-07
    } else if (parentDoc != null) {
      if (parentDoc.status == DocumentStatus.cancelled ||
          parentDoc.status == DocumentStatus.draft) {
        creditAccountCode =
            Accounts.customerDeposits.code; // Customer advance liability (2130)
      } else {
        creditAccountCode = Accounts.receivables.code;
      }
    } else if (isAllocated) {
      creditAccountCode = Accounts.receivables.code;
    } else if (doc.contactId != null) {
      creditAccountCode =
          Accounts.customerDeposits.code; // Customer advance liability (2130)
    } else {
      creditAccountCode = Accounts.otherIncome.code;
    }

    out.add(
      JournalEntryDraft(
        entryNo: nextEntryNo('JE-REC'),
        effectiveDate: doc.date,
        postedAt: timestamp,
        sourceType: sourceReceipt,
        sourceId: doc.id,
        memo: 'Payment Receipt ${doc.documentNumber}',
        origin: origin,
        lines: [
          JournalLineDraft(
            accountCode: moneyAccount.code,
            debitMinor: totalMinor,
          ),
          JournalLineDraft(
            accountCode: creditAccountCode,
            creditMinor: totalMinor,
            contactId: doc.contactId,
          ),
        ],
      ),
    );
  }

  static void _postVoucher({
    required Document doc,
    required int decimalDigits,
    required DateTime timestamp,
    required String Function(String prefix) nextEntryNo,
    required String origin,
    required List<JournalEntryDraft> out,
    Document? parentDoc,
    bool isAllocated = false,
  }) {
    final totalMinor = MoneyUtils.toMinorUnits(doc.total, decimalDigits);
    if (totalMinor <= 0) return;

    final moneyAccount = _money(doc);
    final String debitAccountCode;
    if (doc.equityKind == 'drawing') {
      debitAccountCode = Accounts.ownerDrawings.code; // S3-07
    } else if (parentDoc != null) {
      if (parentDoc.status == DocumentStatus.cancelled ||
          parentDoc.status == DocumentStatus.draft) {
        debitAccountCode =
            Accounts.receivables.code; // Supplier advance receivable
      } else {
        debitAccountCode = Accounts.payables.code;
      }
    } else if (isAllocated) {
      debitAccountCode = Accounts.payables.code;
    } else {
      debitAccountCode = Accounts.operatingExpenses.code;
    }

    out.add(
      JournalEntryDraft(
        entryNo: nextEntryNo('JE-VCH'),
        effectiveDate: doc.date,
        postedAt: timestamp,
        sourceType: sourceVoucher,
        sourceId: doc.id,
        memo: 'Expense Voucher ${doc.documentNumber}',
        origin: origin,
        lines: [
          JournalLineDraft(
            accountCode: debitAccountCode,
            debitMinor: totalMinor,
            contactId: doc.contactId,
          ),
          JournalLineDraft(
            accountCode: moneyAccount.code,
            creditMinor: totalMinor,
          ),
        ],
      ),
    );
  }

  /// Generates reversing entries for all live entries of a cancelled document.
  /// Reversals are dated at the original entry's effective date (D3).
  static List<JournalEntryDraft> postDocumentCancelled({
    required Document doc,
    required List<JournalEntryEntity> existingEntries,
    required String Function(String prefix) nextEntryNo,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final reversals = <JournalEntryDraft>[];

    // Find all non-reversed entries for this document
    final reversedIds = existingEntries
        .where((e) => e.reversesEntryId != null)
        .map((e) => e.reversesEntryId!)
        .toSet();

    for (final e in existingEntries) {
      if (reversedIds.contains(e.id)) continue; // already reversed
      if (e.reversesEntryId != null) continue; // this is itself a reversal

      final revLines = e.lines
          .map(
            (l) => JournalLineDraft(
              accountCode: l.accountCode,
              debitMinor: l.creditMinor,
              creditMinor: l.debitMinor,
              productId: l.productId,
              contactId: l.contactId,
            ),
          )
          .toList();

      reversals.add(
        JournalEntryDraft(
          entryNo: nextEntryNo('JE-REV'),
          effectiveDate: e.effectiveDate, // D3: dated at original date
          postedAt: timestamp,
          sourceType: e.sourceType,
          sourceId: e.sourceId,
          revision: e.revision + 1,
          memo:
              'Reversal of entry ${e.entryNo} (Cancelled ${doc.documentNumber})',
          reversesEntryId: e.id,
          origin: 'live',
          settlementKind: e.settlementKind,
          lines: revLines,
        ),
      );
    }

    return reversals;
  }

  /// Generates journal entries for an inventory stock adjustment.
  static JournalEntryDraft? postStockAdjusted({
    required int productId,
    required double quantity,
    required double unitCost,
    required String reason,
    required int decimalDigits,
    required DateTime date,
    required String Function(String prefix) nextEntryNo,
    DateTime? now,
    String? memo,
    int? targetMovementId,
    String origin = 'live',
  }) {
    final timestamp = now ?? DateTime.now();
    final costAmount = quantity.abs() * unitCost;
    final costMinor = MoneyUtils.toMinorUnits(costAmount, decimalDigits);
    if (costMinor <= 0) return null;

    final isGain = quantity > 0;
    final List<JournalLineDraft> lines;

    switch (reason) {
      case 'opening_stock':
        lines = [
          JournalLineDraft(
            accountCode: Accounts.inventory.code,
            debitMinor: costMinor,
            productId: productId,
          ),
          JournalLineDraft(
            accountCode: Accounts.openingEquity.code,
            creditMinor: costMinor,
          ),
        ];
        break;

      case 'entry_correction':
        // Correction of prior movement: reverses against the offset account without hitting P&L
        lines = isGain
            ? [
                JournalLineDraft(
                  accountCode: Accounts.inventory.code,
                  debitMinor: costMinor,
                  productId: productId,
                ),
                JournalLineDraft(
                  accountCode: Accounts.openingEquity.code,
                  creditMinor: costMinor,
                ),
              ]
            : [
                JournalLineDraft(
                  accountCode: Accounts.openingEquity.code,
                  debitMinor: costMinor,
                ),
                JournalLineDraft(
                  accountCode: Accounts.inventory.code,
                  creditMinor: costMinor,
                  productId: productId,
                ),
              ];
        break;

      case 'count_gain':
        lines = [
          JournalLineDraft(
            accountCode: Accounts.inventory.code,
            debitMinor: costMinor,
            productId: productId,
          ),
          JournalLineDraft(
            accountCode: Accounts.inventoryAdjustments.code,
            creditMinor: costMinor,
          ),
        ];
        break;

      case 'count_loss':
      case 'damage_loss':
      case 'expiry_loss':
      case 'other':
      default:
        lines = isGain
            ? [
                JournalLineDraft(
                  accountCode: Accounts.inventory.code,
                  debitMinor: costMinor,
                  productId: productId,
                ),
                JournalLineDraft(
                  accountCode: Accounts.inventoryAdjustments.code,
                  creditMinor: costMinor,
                ),
              ]
            : [
                JournalLineDraft(
                  accountCode: Accounts.inventoryAdjustments.code,
                  debitMinor: costMinor,
                ),
                JournalLineDraft(
                  accountCode: Accounts.inventory.code,
                  creditMinor: costMinor,
                  productId: productId,
                ),
              ];
        break;
    }

    return JournalEntryDraft(
      entryNo: nextEntryNo('JE-ADJ'),
      effectiveDate: date,
      postedAt: timestamp,
      sourceType: sourceAdjustment,
      sourceId: targetMovementId ?? productId,
      memo: memo ?? 'Stock adjustment ($reason)',
      origin: origin,
      lines: lines,
    );
  }
}
