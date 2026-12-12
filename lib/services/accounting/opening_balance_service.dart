import 'package:sqflite/sqflite.dart';

import '../../database/database_helper.dart';
import '../../models/contact.dart';
import '../../models/currency.dart';
import '../../models/document.dart';
import '../../models/document_status.dart';
import '../../models/stock_movement.dart';
import '../../utils/money_utils.dart';
import '../access/access_guard.dart';
import '../access/audit_service.dart';
import '../access/permission_registry.dart';
import 'chart_of_accounts_service.dart';
import 'journal_draft.dart';
import 'ledger.dart';
import 'manual_journal_service.dart';

/// S3-08: opening-balance errors (localized via ErrorUtils).
class OpeningBalanceException implements Exception {
  static const String nothingToPost = 'nothing_to_post';
  static const String invalidAmount = 'invalid_amount';
  static const String alreadyHasOpening = 'already_has_opening';
  static const String invalidAccount = 'invalid_account';
  static const String invalidContact = 'invalid_contact';

  final String code;
  final String? detail;
  const OpeningBalanceException(this.code, [this.detail]);

  @override
  String toString() =>
      'OpeningBalanceException($code${detail == null ? '' : ': $detail'})';
}

/// Current state shown by the wizard.
class OpeningBalanceState {
  /// contact id -> active opening document number (customers + suppliers).
  final Map<int, String> contactsWithOpening;

  /// money account code -> id of its active opening manual entry.
  final Map<String, int> accountsWithOpening;

  /// Money accounts that can take an opening balance (code order).
  final List<ChartAccount> moneyAccounts;

  /// Existing opening stock (stock movements of type 'opening').
  final int openingStockCount;
  final double openingStockValue;

  final List<Contact> customers;
  final List<Contact> suppliers;
  final int decimalDigits;

  const OpeningBalanceState({
    required this.customers,
    required this.suppliers,
    required this.decimalDigits,
    required this.contactsWithOpening,
    required this.accountsWithOpening,
    required this.moneyAccounts,
    required this.openingStockCount,
    required this.openingStockValue,
  });
}

/// Result of [OpeningBalanceService.post].
class OpeningBalanceResult {
  final List<int> documentIds;
  final int? manualEntryId;
  final int receivablesMinor;
  final int payablesMinor;
  final int moneyMinor;
  const OpeningBalanceResult({
    required this.documentIds,
    required this.manualEntryId,
    required this.receivablesMinor,
    required this.payablesMinor,
    required this.moneyMinor,
  });
}

/// S3-08: opening-balances wizard backend.
///
/// - Customer/supplier balances become ONE issued `invoice` / `purchase`
///   document per contact with `equity_kind = 'opening'`, no lines, number
///   OB-C-/OB-S-, posted Dr 1130 / Cr 3100 (customer) or Dr 3100 / Cr 2110
///   (supplier) by the same rule in `PostingService` and `LedgerBuilder`.
///   Contact balances, statements, aging, payments (FIFO/linked), the
///   1130/2110 reconciliation and credit limits therefore see them like any
///   open invoice/purchase; sales/purchase/VAT totals leave them out.
/// - Cash/bank/wallet balances become ONE manual entry (`kind 'opening'`):
///   Dr each money account / Cr 3100 (credit balances the other way).
/// - Opening inventory stays the existing opening-stock flow (pointer only).
///
/// Everything is written in one transaction (all or nothing), dated at the
/// opening date (period lock), audited. Idempotent: a contact or money
/// account that already has an active opening balance is refused; the
/// correction is cancelling the document / reversing the entry (append-only).
class OpeningBalanceService {
  OpeningBalanceService._();

  static const String kind = 'opening';

  /// Accounts that cannot take a money opening balance.
  /// S3-R3: the fixed-asset register accounts (1500/1590) are posted only
  /// by the register, never as an opening money balance.
  static const Set<String> _notMoney = {'1130', '1140', '1150', '1500', '1590'};

  static Future<int> _digits(DatabaseExecutor db) async {
    final b = await db.query('businesses', limit: 1);
    final code = b.isEmpty ? 'SDG' : (b.first['currency_code'] as String?);
    return Currency.decimalDigitsForCode(code ?? 'SDG');
  }

  static Future<OpeningBalanceState> load() async {
    AccessGuard.require(PermissionRegistry.accountsOpeningBalances);
    final db = await DatabaseHelper.instance.database;
    await ChartOfAccountsService.load(executor: db);
    final contacts = <int, String>{
      for (final r in await db.query(
        'documents',
        columns: ['contact_id', 'document_number'],
        where: "equity_kind = ? AND status != 'cancelled'",
        whereArgs: [DatabaseHelper.openingEquityKind],
      ))
        if (r['contact_id'] != null)
          (r['contact_id'] as num).toInt(): r['document_number'] as String,
    };
    final stock = (await db.rawQuery(
      'SELECT COUNT(*) c, COALESCE(SUM(total_cost), 0) v '
      'FROM stock_movements WHERE type = ?',
      [StockMovement.typeOpening],
    )).first;
    return OpeningBalanceState(
      customers: await DatabaseHelper.instance.getAllContacts(type: 'customer'),
      suppliers: await DatabaseHelper.instance.getAllContacts(type: 'supplier'),
      decimalDigits: await _digits(db),
      contactsWithOpening: contacts,
      accountsWithOpening: await _accountsWithOpening(db),
      moneyAccounts: Accounts.chartRows
          .where(
            (a) =>
                a.isActive &&
                a.type == AccountType.asset &&
                !_notMoney.contains(a.code),
          )
          .toList(),
      openingStockCount: (stock['c'] as num).toInt(),
      openingStockValue: (stock['v'] as num).toDouble(),
    );
  }

  static Future<Map<String, int>> _accountsWithOpening(
    DatabaseExecutor db,
  ) async {
    final rows = await db.rawQuery(
      '''
      SELECT DISTINCT l.account_code, e.id
      FROM manual_journal_entries e
      JOIN manual_journal_lines l ON l.manual_entry_id = e.id
      WHERE e.kind = ?
        AND l.account_code != ?
        AND NOT EXISTS (SELECT 1 FROM manual_journal_entries r
                        WHERE r.reverses_manual_id = e.id)
      ''',
      [kind, Accounts.openingEquity.code],
    );
    return {
      for (final r in rows)
        r['account_code'] as String: (r['id'] as num).toInt(),
    };
  }

  /// Posts the opening balances. [receivables] / [payables]: contact id ->
  /// amount owed by / to the contact (> 0). [money]: account code -> balance
  /// (a negative amount = credit balance, e.g. an overdrawn bank).
  static Future<OpeningBalanceResult> post({
    required DateTime date,
    Map<int, double> receivables = const {},
    Map<int, double> payables = const {},
    Map<String, double> money = const {},
  }) async {
    AccessGuard.require(PermissionRegistry.accountsOpeningBalances);
    final ar = {...receivables}..removeWhere((_, v) => v == 0);
    final ap = {...payables}..removeWhere((_, v) => v == 0);
    final cash = {...money}..removeWhere((_, v) => v == 0);
    if (ar.isEmpty && ap.isEmpty && cash.isEmpty) {
      throw const OpeningBalanceException(
        OpeningBalanceException.nothingToPost,
      );
    }
    for (final v in [...ar.values, ...ap.values]) {
      if (!MoneyUtils.isValidAmount(v) || v < 0) {
        throw const OpeningBalanceException(
          OpeningBalanceException.invalidAmount,
        );
      }
    }
    for (final v in cash.values) {
      if (!MoneyUtils.isValidAmount(v.abs())) {
        throw const OpeningBalanceException(
          OpeningBalanceException.invalidAmount,
        );
      }
    }
    final day = DateTime(date.year, date.month, date.day);
    final db = await DatabaseHelper.instance.database;
    await ChartOfAccountsService.load(executor: db);
    return db.transaction((txn) async {
      await DatabaseHelper.instance.assertPeriodOpen(day, txn: txn);
      final digits = await _digits(txn);
      final base =
          (await txn.query(
                'businesses',
                limit: 1,
              )).firstOrNull?['currency_code']
              as String? ??
          'SDG';
      final docIds = <int>[];
      var arMinor = 0, apMinor = 0;
      Future<void> party(int contactId, double amount, bool customer) async {
        final c = await txn.query(
          'contacts',
          columns: ['type'],
          where: 'id = ?',
          whereArgs: [contactId],
          limit: 1,
        );
        final type = c.firstOrNull?['type'];
        if (type != (customer ? 'customer' : 'supplier')) {
          throw OpeningBalanceException(
            OpeningBalanceException.invalidContact,
            '$contactId',
          );
        }
        final minor = MoneyUtils.toMinorUnits(amount, digits);
        if (minor <= 0) {
          throw const OpeningBalanceException(
            OpeningBalanceException.invalidAmount,
          );
        }
        final value = MoneyUtils.fromMinorUnits(minor, digits);
        try {
          docIds.add(
            await DatabaseHelper.instance.insertDocumentWithItemsTxn(
              txn,
              Document(
                type: customer ? 'invoice' : 'purchase',
                documentNumber: '',
                date: day,
                contactId: contactId,
                subtotal: value,
                discount: 0,
                taxRate: 0,
                taxAmount: 0,
                paid: 0,
                total: value,
                remaining: value,
                equityKind: DatabaseHelper.openingEquityKind,
                status: DocumentStatus.issued,
                currencyCode: base,
              ),
              const [],
            ),
          );
        } on EquityDocumentException catch (e) {
          if (e.code == EquityDocumentException.openingExists) {
            throw OpeningBalanceException(
              OpeningBalanceException.alreadyHasOpening,
              '$contactId',
            );
          }
          rethrow;
        }
        if (customer) {
          arMinor += minor;
        } else {
          apMinor += minor;
        }
      }

      for (final e in ar.entries) {
        await party(e.key, e.value, true);
      }
      for (final e in ap.entries) {
        await party(e.key, e.value, false);
      }

      int? manualId;
      var moneyMinor = 0;
      if (cash.isNotEmpty) {
        final existing = await _accountsWithOpening(txn);
        final lines = <JournalLineDraft>[];
        for (final e in cash.entries) {
          final code = e.key.trim();
          if (existing.containsKey(code)) {
            throw OpeningBalanceException(
              OpeningBalanceException.alreadyHasOpening,
              code,
            );
          }
          final r = await txn.query(
            'accounts',
            where: 'code = ?',
            whereArgs: [code],
            limit: 1,
          );
          final a = r.isEmpty ? null : ChartAccount.fromRow(r.first);
          if (a == null ||
              !a.isActive ||
              a.type != AccountType.asset ||
              _notMoney.contains(code)) {
            throw OpeningBalanceException(
              OpeningBalanceException.invalidAccount,
              code,
            );
          }
          final minor = MoneyUtils.toMinorUnits(e.value, digits);
          if (minor == 0) continue;
          lines.add(
            JournalLineDraft(
              accountCode: code,
              debitMinor: minor > 0 ? minor : 0,
              creditMinor: minor < 0 ? -minor : 0,
            ),
          );
          moneyMinor += minor;
        }
        if (lines.isNotEmpty && moneyMinor != 0) {
          lines.add(
            JournalLineDraft(
              accountCode: Accounts.openingEquity.code,
              debitMinor: moneyMinor < 0 ? -moneyMinor : 0,
              creditMinor: moneyMinor > 0 ? moneyMinor : 0,
            ),
          );
        }
        if (lines.length >= 2) {
          manualId = await ManualJournalService.writeInTxn(
            txn,
            date: day,
            memo: 'Opening balances',
            lines: lines,
            kind: kind,
          );
        }
      }

      await AuditService.instance.logEvent(
        txn,
        'opening_balances_posted',
        entityType: 'opening_balances',
        entityId: manualId ?? (docIds.isEmpty ? null : docIds.first),
        details:
            'date=${day.toIso8601String().substring(0, 10)} '
            'receivables_minor=$arMinor customers=${ar.length} '
            'payables_minor=$apMinor suppliers=${ap.length} '
            'money_minor=$moneyMinor accounts=${cash.length} '
            'documents=${docIds.join(',')} manual_entry=${manualId ?? '-'}',
      );
      return OpeningBalanceResult(
        documentIds: docIds,
        manualEntryId: manualId,
        receivablesMinor: arMinor,
        payablesMinor: apMinor,
        moneyMinor: moneyMinor,
      );
    });
  }
}
