import 'dart:isolate';
import 'package:flutter/widgets.dart';
import 'package:sqflite/sqflite.dart';
import '../../database/database_helper.dart';
import '../../models/currency.dart';
import '../../models/document_item.dart';
import '../../utils/money_utils.dart';
import 'chart_of_accounts_service.dart';
import 'ledger.dart';
import 'manual_journal_service.dart';
import 'payment_account_service.dart';

/// The journal of one currency's books.
class LedgerBook {
  final String currencyCode;

  /// Every currency that has documents (the business currency first).
  final List<String> currencies;
  final List<JournalEntry> entries;

  const LedgerBook({
    required this.currencyCode,
    required this.currencies,
    required this.entries,
  });
}

/// Loads the app's financial data and double-entry books.
///
/// When [journal_reports_enabled] setting is 'true', the authoritative persisted
/// double-entry journal (`journal_entries` and `journal_lines`) is loaded.
/// When 'false' (default), or for foreign-currency books, the reference derived ledger
/// ([LedgerBuilder.build]) is used.
class LedgerService {
  LedgerService._();

  static const String settingKeyJournalReportsEnabled =
      'journal_reports_enabled';

  /// Returns whether reports read from the persisted journal.
  static Future<bool> isJournalReportsEnabled({DatabaseExecutor? txn}) async {
    final val = await DatabaseHelper.instance.getSetting(
      settingKeyJournalReportsEnabled,
      txn: txn,
    );
    return val == 'true';
  }

  static const settingKeySwitchPromptDone = 'journal_switch_prompt_done';

  /// The one-time "switch reports to the journal" prompt was answered.
  static Future<bool> isSwitchPromptDone() async =>
      (await DatabaseHelper.instance.getSetting(settingKeySwitchPromptDone)) ==
      'true';

  static Future<void> markSwitchPromptDone() =>
      DatabaseHelper.instance.setSetting(settingKeySwitchPromptDone, 'true');

  /// Turns journal-sourced reports ON for a fresh install: only when the
  /// database holds no document yet. Never changes an existing install.
  static Future<bool> enableForFreshInstall() async {
    final raw = await DatabaseHelper.instance.database;
    final n =
        (await raw.rawQuery('SELECT COUNT(*) AS c FROM documents')).first['c']
            as num;
    if (n.toInt() != 0) return false;
    await setJournalReportsEnabled(true);
    await markSwitchPromptDone();
    return true;
  }

  /// Sets the report source flag.
  static Future<void> setJournalReportsEnabled(bool enabled) async {
    await DatabaseHelper.instance.setSetting(
      settingKeyJournalReportsEnabled,
      enabled ? 'true' : 'false',
    );
  }

  /// Always derives double-entry journal on the fly (reference oracle).
  static Future<LedgerBook> buildDerived({
    String? currencyCode,
    DatabaseExecutor? executor,
  }) async {
    final db = DatabaseHelper.instance;
    await ChartOfAccountsService.load(executor: executor); // S3-01
    final business = await db.getFirstBusiness(txn: executor);
    final data = await db.getLedgerData(txn: executor);
    // S3-03: payment method -> account changes + document recorded times.
    final ex = executor ?? await db.database;
    final paymentAccounts = await PaymentAccountService.loadMap(ex);
    final recordedAt = paymentAccounts.isEmpty
        ? const <int, String>{}
        : await PaymentAccountService.loadRecordedAt(ex);
    final base = business?.currencyCode ?? 'SDG';

    final currencies = <String>{
      base,
      ...data.documents.map((d) => d.currencyCode),
    }.toList();
    final selected = currencyCode != null && currencies.contains(currencyCode)
        ? currencyCode
        : base;
    final isBase = selected == base;

    final docs = data.documents
        .where((d) => d.currencyCode == selected)
        .toList();
    final ids = {for (final d in docs) d.id};
    final itemsByDocument = <int, List<DocumentItem>>{};
    for (final it in data.items) {
      if (ids.contains(it.documentId)) {
        itemsByDocument.putIfAbsent(it.documentId, () => []).add(it);
      }
    }

    final input = LedgerInput(
      decimalDigits: Currency.decimalDigitsForCode(selected),
      documents: docs,
      itemsByDocument: itemsByDocument,
      products: {
        for (final p in data.products)
          if (p.id != null) p.id!: p,
      },
      stockMovements: isBase ? data.movements : const [],
      payments: data.payments.where((p) => ids.contains(p.documentId)).toList(),
      productPricesApply: isBase,
      paymentAccounts: paymentAccounts,
      recordedAt: recordedAt,
      // S3-06: manual entries are base-currency journal entries.
      manualEntries: isBase
          ? await ManualJournalService.loadEntries(
              ex,
              decimalDigits: Currency.decimalDigitsForCode(selected),
            )
          : const [],
    );

    List<JournalEntry> entries;
    try {
      if (WidgetsBinding.instance.runtimeType.toString().contains('Test')) {
        entries = LedgerBuilder.build(input);
      } else {
        entries = await Isolate.run(() => LedgerBuilder.build(input));
      }
    } catch (_) {
      entries = LedgerBuilder.build(input);
    }

    return LedgerBook(
      currencyCode: selected,
      currencies: currencies,
      entries: entries,
    );
  }

  /// Loads double-entry books.
  /// If [forceDerived] is true, bypasses the persisted journal regardless of setting.
  static Future<LedgerBook> load({
    String? currencyCode,
    bool forceDerived = false,

    /// Load the persisted journal regardless of the report-source setting
    /// (used by the derived-vs-journal diff report).
    bool forcePersisted = false,
  }) async {
    final db = DatabaseHelper.instance;
    final business = await db.getFirstBusiness();
    final base = business?.currencyCode ?? 'SDG';

    final rawDb = await db.database;
    await ChartOfAccountsService.load(executor: rawDb); // S3-01
    final docCurrencyRows = await rawDb.rawQuery(
      'SELECT DISTINCT currency_code FROM documents',
    );
    final currencies = <String>{
      base,
      ...docCurrencyRows
          .map((r) => r['currency_code'] as String?)
          .where((c) => c != null && c.isNotEmpty)
          .cast<String>(),
    }.toList();

    final selected = currencyCode != null && currencies.contains(currencyCode)
        ? currencyCode
        : base;
    final isBase = selected == base;

    final reportsEnabled = forceDerived
        ? false
        : (forcePersisted || await isJournalReportsEnabled(txn: rawDb));

    // Foreign currencies and non-journal mode always use derived ledger
    if (!reportsEnabled || !isBase) {
      return buildDerived(currencyCode: selected, executor: rawDb);
    }

    // Load persisted journal entries for base currency
    final decimalDigits = Currency.decimalDigitsForCode(base);
    final rows = await rawDb.rawQuery('''
      SELECT 
        e.id as entry_id,
        e.entry_no,
        e.effective_date,
        e.source_type,
        e.source_id,
        e.memo,
        e.settlement_kind,
        l.id as line_id,
        l.account_code,
        l.debit_minor,
        l.credit_minor,
        l.contact_id
      FROM journal_entries e
      LEFT JOIN journal_lines l ON e.id = l.entry_id
      ORDER BY e.effective_date ASC, e.id ASC, l.id ASC
    ''');

    final entryMap = <int, _EntryAccumulator>{};
    for (final r in rows) {
      final entryId = (r['entry_id'] as num).toInt();
      final acc = entryMap.putIfAbsent(
        entryId,
        () => _EntryAccumulator(
          id: entryId,
          entryNo: (r['entry_no'] as String?) ?? '',
          effectiveDate: (r['effective_date'] as String?) ?? '',
          sourceType: (r['source_type'] as String?) ?? '',
          sourceId: r['source_id'] as int?,
          memo: r['memo'] as String?,
          settlementKind: r['settlement_kind'] as String?,
        ),
      );

      final accountCode = r['account_code'] as String?;
      if (accountCode != null) {
        // S3-01: user accounts resolve through the loaded chart.
        // S3-R2: never fold an unknown code into 6100 (it would move the
        // amount between accounts); keep the code with its range type.
        final acct =
            Accounts.tryByCode(accountCode) ??
            Account(accountCode, Accounts.typeOfCode(accountCode));
        final drMinor = (r['debit_minor'] as num?)?.toInt() ?? 0;
        final crMinor = (r['credit_minor'] as num?)?.toInt() ?? 0;
        acc.lines.add(
          JournalLine(
            acct,
            debit: MoneyUtils.fromMinorUnits(drMinor, decimalDigits),
            credit: MoneyUtils.fromMinorUnits(crMinor, decimalDigits),
            contactId: (r['contact_id'] as num?)?.toInt(), // S3-05
          ),
        );
      }
    }

    final entries = <JournalEntry>[];
    for (final acc in entryMap.values) {
      DateTime date;
      try {
        date = DateTime.parse(acc.effectiveDate);
      } catch (_) {
        date = DateTime.now();
      }

      entries.add(
        JournalEntry(
          date: date,
          source: _mapSourceType(acc.sourceType),
          reference: acc.entryNo.isNotEmpty
              ? acc.entryNo
              : (acc.memo ?? 'JE-${acc.id}'),
          // S2-06: deposit applications are keyed by payment row id; S3-05:
          // so are standalone payments (never a document link).
          documentId:
              acc.sourceType == 'deposit_application' ||
                  acc.sourceType == 'manual' ||
                  acc.sourceType == 'closing' ||
                  (acc.sourceType == 'payment' &&
                      acc.settlementKind == 'standalone')
              ? null
              : acc.sourceId,
          sourceId: acc.sourceId,
          lines: acc.lines,
        ),
      );
    }

    return LedgerBook(
      currencyCode: selected,
      currencies: currencies,
      entries: entries,
    );
  }

  static EntrySource _mapSourceType(String sourceType) {
    switch (sourceType) {
      case 'invoice':
        return EntrySource.invoice;
      case 'payment':
      case 'invoice_payment':
        return EntrySource.invoicePayment;
      case 'receipt':
        return EntrySource.receipt;
      case 'purchase':
        return EntrySource.purchase;
      case 'purchase_payment':
        return EntrySource.purchasePayment;
      case 'voucher':
      case 'expense_voucher':
        return EntrySource.expenseVoucher;
      case 'cogs':
      case 'cost_of_sales':
        return EntrySource.costOfSales;
      case 'opening_stock':
        return EntrySource.openingStock;
      case 'sales_return':
        return EntrySource.salesReturn;
      case 'purchase_return':
        return EntrySource.purchaseReturn;
      case 'return_cogs':
        return EntrySource.returnCost;
      case 'deposit_application':
        return EntrySource.depositApplication;
      case 'manual':
        return EntrySource.manual;
      case 'closing':
        return EntrySource.yearEndClosing;
      case 'stock_adjustment':
      case 'stocktake':
      default:
        return EntrySource.stockAdjustment;
    }
  }
}

class _EntryAccumulator {
  final int id;
  final String entryNo;
  final String effectiveDate;
  final String sourceType;
  final int? sourceId;
  final String? memo;
  final String? settlementKind;
  final List<JournalLine> lines = [];

  _EntryAccumulator({
    this.settlementKind,
    required this.id,
    required this.entryNo,
    required this.effectiveDate,
    required this.sourceType,
    this.sourceId,
    this.memo,
  });
}
