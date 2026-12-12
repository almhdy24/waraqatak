import 'package:sqflite/sqflite.dart';

import '../../database/database_helper.dart';
import '../../models/currency.dart';
import '../../utils/money_utils.dart';
import '../access/access_context.dart';
import '../access/access_guard.dart';
import '../access/audit_service.dart';
import '../access/permission_registry.dart';
import '../csv_service.dart';
import 'chart_of_accounts_service.dart';
import 'ledger.dart';
import 'ledger_service.dart';
import 'payment_account_service.dart';

/// S3-04: reconciliation errors (localized via ErrorUtils).
class ReconciliationException implements Exception {
  static const String openExists = 'open_exists';
  static const String notOpen = 'not_open';
  static const String notLatest = 'not_latest';
  static const String notBalanced = 'not_balanced';
  static const String itemsChanged = 'items_changed';
  static const String invalidDate = 'invalid_date';
  static const String invalidAccount = 'invalid_account';
  static const String invalidAmount = 'invalid_amount';
  static const String notFound = 'not_found';

  final String code;
  const ReconciliationException(this.code);

  @override
  String toString() => 'ReconciliationException($code)';
}

/// A money movement of one account in the books, grouped by its source
/// (document / payment / manual entry) and business day. Amount is signed
/// on the account: positive = money in (debit), negative = money out.
class BookTransaction {
  final String key;
  final DateTime date;
  final int amountMinor;
  final EntrySource source;
  final int? documentId;
  final String label;

  const BookTransaction({
    required this.key,
    required this.date,
    required this.amountMinor,
    required this.source,
    required this.documentId,
    required this.label,
  });
}

class ReconciliationSession {
  final int id;
  final String accountCode;
  final DateTime statementDate;
  final int openingMinor;
  final int statementMinor;
  final String status;
  final int? bookMinor;
  final int? clearedMinor;
  final int? differenceMinor;
  final String? finalizedAt;

  const ReconciliationSession({
    required this.id,
    required this.accountCode,
    required this.statementDate,
    required this.openingMinor,
    required this.statementMinor,
    required this.status,
    this.bookMinor,
    this.clearedMinor,
    this.differenceMinor,
    this.finalizedAt,
  });

  bool get isOpen => status == BankReconciliationService.statusOpen;

  static ReconciliationSession fromRow(Map<String, Object?> r) =>
      ReconciliationSession(
        id: (r['id'] as num).toInt(),
        accountCode: r['account_code'] as String,
        statementDate: DateTime.parse(r['statement_date'] as String),
        openingMinor: (r['opening_balance_minor'] as num).toInt(),
        statementMinor: (r['statement_balance_minor'] as num).toInt(),
        status: r['status'] as String,
        bookMinor: (r['book_balance_minor'] as num?)?.toInt(),
        clearedMinor: (r['cleared_balance_minor'] as num?)?.toInt(),
        differenceMinor: (r['difference_minor'] as num?)?.toInt(),
        finalizedAt: r['finalized_at'] as String?,
      );
}

class StatementLine {
  final int id;
  final DateTime date;
  final int amountMinor;
  final String? reference;
  const StatementLine(this.id, this.date, this.amountMinor, this.reference);
}

/// Everything the reconciliation screen shows for one session.
class ReconciliationView {
  final ReconciliationSession session;
  final int decimalDigits;

  /// Book transactions up to the statement date not cleared by another
  /// session (plus this session's ticked ones).
  final List<BookTransaction> transactions;

  /// key -> amount stored when ticked (this session).
  final Map<String, int> ticked;
  final List<StatementLine> lines;

  /// Book balance of the account at the statement date (all movements).
  final int bookMinor;

  const ReconciliationView({
    required this.session,
    required this.decimalDigits,
    required this.transactions,
    required this.ticked,
    required this.lines,
    required this.bookMinor,
  });

  int get clearedMinor =>
      session.openingMinor + ticked.values.fold(0, (s, v) => s + v);

  /// Statement closing balance minus cleared balance (0 to finalize).
  int get differenceMinor => session.statementMinor - clearedMinor;

  /// Books minus statement (outstanding items: uncleared book movements).
  int get bookVsStatementMinor => bookMinor - session.statementMinor;

  int get statementLinesTotalMinor =>
      session.openingMinor + lines.fold(0, (s, l) => s + l.amountMinor);

  /// Ticked keys whose current amount differs or that no longer exist.
  Set<String> get changedKeys {
    final current = {for (final t in transactions) t.key: t.amountMinor};
    return {
      for (final e in ticked.entries)
        if (current[e.key] != e.value) e.key,
    };
  }

  double money(int minor) => MoneyUtils.fromMinorUnits(minor, decimalDigits);
}

/// S3-04: bank / wallet reconciliation against a statement. Stores only
/// reconciliation data (sessions, statement lines, ticked items); never
/// writes the journal. All operations require `accounts.reconcile`;
/// start / finalize / reopen / import are audited.
class BankReconciliationService {
  BankReconciliationService._();

  static const String statusOpen = 'open';
  static const String statusFinalized = 'finalized';

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static DateTime _dayOf(DateTime d) => DateTime(d.year, d.month, d.day);

  static String _kind(EntrySource s) => switch (s) {
    EntrySource.invoicePayment || EntrySource.purchasePayment => 'payment',
    _ => s.name,
  };

  /// Groups the account's lines into book transactions (pure; tested).
  /// Lines of one source on one day net together, so an append-only
  /// reversal on the original date cancels its entry (nothing to tick).
  static List<BookTransaction> bookTransactions(
    List<JournalEntry> entries,
    String accountCode, {
    required int decimalDigits,
    DateTime? through,
    Map<int, int> manualRoots = const {},
  }) {
    final limit = through == null ? null : _dayOf(through);
    final sums = <String, int>{};
    final first = <String, JournalEntry>{};
    for (final e in entries) {
      final day = _dayOf(e.date);
      if (limit != null && day.isAfter(limit)) continue;
      for (final l in e.lines) {
        if (l.account.code != accountCode) continue;
        var id = e.documentId ?? e.sourceId ?? 0;
        // S3-R2: a manual reversal (own row id, original date) nets with
        // the entry it reverses.
        if (e.source == EntrySource.manual) id = manualRoots[id] ?? id;
        final key = '${_kind(e.source)}:$id:${_day(day)}';
        sums[key] =
            (sums[key] ?? 0) +
            MoneyUtils.toMinorUnits(l.debit, decimalDigits) -
            MoneyUtils.toMinorUnits(l.credit, decimalDigits);
        first.putIfAbsent(key, () => e);
      }
    }
    final out = <BookTransaction>[
      for (final e in sums.entries)
        if (e.value != 0)
          BookTransaction(
            key: e.key,
            date: _dayOf(first[e.key]!.date),
            amountMinor: e.value,
            source: first[e.key]!.source,
            documentId: first[e.key]!.documentId ?? first[e.key]!.sourceId,
            label: first[e.key]!.reference,
          ),
    ]..sort((a, b) => a.date.compareTo(b.date));
    return out;
  }

  /// Accounts that can be reconciled: active cash/bank/wallet assets.
  static List<ChartAccount> eligibleAccounts() {
    final rows = Accounts.chartRows;
    if (rows.isEmpty) {
      return [
        for (final a in [Accounts.cash, Accounts.bank])
          ChartAccount(
            code: a.code,
            nameAr: a.code,
            nameEn: a.code,
            type: a.type,
            isSystem: true,
          ),
      ];
    }
    return rows.where(PaymentAccountService.isEligible).toList();
  }

  /// Minor-unit digits of the base currency (statement amounts).
  static Future<int> decimalDigits() async =>
      _digits(await DatabaseHelper.instance.database);

  static Future<int> _digits(DatabaseExecutor db) async {
    final b = await db.query('businesses', limit: 1);
    final code = b.isEmpty ? 'SDG' : (b.first['currency_code'] as String?);
    return Currency.decimalDigitsForCode(code ?? 'SDG');
  }

  static Future<ReconciliationSession> _session(
    DatabaseExecutor db,
    int id,
  ) async {
    final rows = await db.query(
      'reconciliation_sessions',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw const ReconciliationException(ReconciliationException.notFound);
    }
    return ReconciliationSession.fromRow(rows.first);
  }

  static Future<ReconciliationSession> _openSession(
    DatabaseExecutor db,
    int id,
  ) async {
    final s = await _session(db, id);
    if (!s.isOpen) {
      throw const ReconciliationException(ReconciliationException.notOpen);
    }
    return s;
  }

  static Future<Map<String, Object?>?> _latestFinalized(
    DatabaseExecutor db,
    String accountCode,
  ) async {
    final rows = await db.query(
      'reconciliation_sessions',
      where: 'account_code = ? AND status = ?',
      whereArgs: [accountCode, statusFinalized],
      orderBy: 'statement_date DESC, id DESC',
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  static int _minor(double v, int digits) =>
      MoneyUtils.toMinorUnits(MoneyUtils.requireValid(v, 'amount'), digits);

  /// Sessions of [accountCode], newest first.
  static Future<List<ReconciliationSession>> sessions(
    String accountCode,
  ) async {
    AccessGuard.require(PermissionRegistry.accountsReconcile);
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'reconciliation_sessions',
      where: 'account_code = ?',
      whereArgs: [accountCode],
      orderBy: 'statement_date DESC, id DESC',
    );
    return rows.map(ReconciliationSession.fromRow).toList();
  }

  /// Opens a session for [accountCode] at [statementDate]. The opening
  /// balance is the previous finalized statement balance; only the first
  /// session of an account takes [openingBalance].
  static Future<int> startSession({
    required String accountCode,
    required DateTime statementDate,
    required double statementBalance,
    double openingBalance = 0,
  }) async {
    AccessGuard.require(PermissionRegistry.accountsReconcile);
    if (!MoneyUtils.isValidAmount(statementBalance) ||
        !MoneyUtils.isValidAmount(openingBalance)) {
      throw const ReconciliationException(
        ReconciliationException.invalidAmount,
      );
    }
    final db = await DatabaseHelper.instance.database;
    await ChartOfAccountsService.load(executor: db);
    if (!eligibleAccounts().any((a) => a.code == accountCode)) {
      throw const ReconciliationException(
        ReconciliationException.invalidAccount,
      );
    }
    return db.transaction((txn) async {
      final digits = await _digits(txn);
      final open = await txn.query(
        'reconciliation_sessions',
        where: 'account_code = ? AND status = ?',
        whereArgs: [accountCode, statusOpen],
        limit: 1,
      );
      if (open.isNotEmpty) {
        throw const ReconciliationException(ReconciliationException.openExists);
      }
      final prev = await _latestFinalized(txn, accountCode);
      final day = _day(statementDate);
      if (prev != null && day.compareTo(prev['statement_date'] as String) < 0) {
        throw const ReconciliationException(
          ReconciliationException.invalidDate,
        );
      }
      final opening = prev != null
          ? (prev['statement_balance_minor'] as num).toInt()
          : _minor(openingBalance, digits);
      final statement = _minor(statementBalance, digits);
      final id = await txn.insert('reconciliation_sessions', {
        'account_code': accountCode,
        'statement_date': day,
        'opening_balance_minor': opening,
        'statement_balance_minor': statement,
        'status': statusOpen,
        'created_at': DateTime.now().toIso8601String(),
        'created_by': AccessContext.currentUserId,
      });
      await AuditService.instance.logEvent(
        txn,
        'reconciliation_started',
        entityType: 'reconciliation',
        entityId: id,
        details:
            'account=$accountCode statement_date=$day '
            'opening_minor=$opening statement_minor=$statement',
      );
      return id;
    });
  }

  /// Loads the session with the account's book transactions (journal when
  /// reports read the journal, derived ledger otherwise).
  static Future<ReconciliationView> load(int sessionId) async {
    AccessGuard.require(PermissionRegistry.accountsReconcile);
    final db = await DatabaseHelper.instance.database;
    final s = await _session(db, sessionId);
    final digits = await _digits(db);
    final book = await LedgerService.load();
    final roots = <int, int>{
      for (final r in await db.rawQuery(
        'SELECT id, reverses_manual_id FROM manual_journal_entries '
        'WHERE reverses_manual_id IS NOT NULL',
      ))
        (r['id'] as num).toInt(): (r['reverses_manual_id'] as num).toInt(),
    };
    final current = bookTransactions(
      book.entries,
      s.accountCode,
      decimalDigits: digits,
      through: s.statementDate,
      manualRoots: roots,
    );
    final bookMinor = current.fold(0, (sum, t) => sum + t.amountMinor);
    final items = await db.query(
      'reconciliation_items',
      where: 'account_code = ?',
      whereArgs: [s.accountCode],
    );
    final otherKeys = <String>{};
    final ticked = <String, int>{};
    // S3-R2: amounts cleared by other sessions per base key (a changed
    // item is re-offered as `base~<current amount>` for the difference).
    final clearedByBase = <String, int>{};
    for (final r in items) {
      final key = r['item_key'] as String;
      if ((r['session_id'] as num).toInt() == sessionId) {
        ticked[key] = (r['amount_minor'] as num).toInt();
      } else {
        otherKeys.add(key);
        final base = key.split('~').first;
        clearedByBase[base] =
            (clearedByBase[base] ?? 0) + (r['amount_minor'] as num).toInt();
      }
    }
    final all = <BookTransaction>[];
    final seen = <String>{};
    for (final t in current) {
      seen.add(t.key);
      final cleared = clearedByBase[t.key];
      if (cleared == null || cleared == t.amountMinor) {
        all.add(t);
        continue;
      }
      // Edited after it was reconciled: offer the difference.
      all.add(
        BookTransaction(
          key: '${t.key}~${t.amountMinor}',
          date: t.date,
          amountMinor: t.amountMinor - cleared,
          source: t.source,
          documentId: t.documentId,
          label: t.label,
        ),
      );
    }
    for (final e in clearedByBase.entries) {
      // Reconciled, then cancelled / removed: offer the reversal.
      if (seen.contains(e.key) || e.value == 0) continue;
      final parts = e.key.split(':');
      final date = parts.length == 3 ? DateTime.tryParse(parts[2]) : null;
      if (date == null || date.isAfter(s.statementDate)) continue;
      final kind = parts.first;
      all.add(
        BookTransaction(
          key: '${e.key}~0',
          date: date,
          amountMinor: -e.value,
          source: EntrySource.values.firstWhere(
            (v) => v.name == kind,
            orElse: () => EntrySource.invoicePayment,
          ),
          documentId: int.tryParse(parts[1]),
          label: e.key,
        ),
      );
    }
    final lineRows = await db.query(
      'reconciliation_statement_lines',
      where: 'session_id = ?',
      whereArgs: [sessionId],
      orderBy: 'line_date, id',
    );
    final docRefs = await _documentLabels(db, all);
    return ReconciliationView(
      session: s,
      decimalDigits: digits,
      transactions: [
        for (final t in all)
          if (!otherKeys.contains(t.key))
            BookTransaction(
              key: t.key,
              date: t.date,
              amountMinor: t.amountMinor,
              source: t.source,
              documentId: t.documentId,
              label: docRefs[t.key] ?? t.label,
            ),
      ],
      ticked: ticked,
      lines: [
        for (final r in lineRows)
          StatementLine(
            (r['id'] as num).toInt(),
            DateTime.parse(r['line_date'] as String),
            (r['amount_minor'] as num).toInt(),
            r['reference'] as String?,
          ),
      ],
      bookMinor: bookMinor,
    );
  }

  /// Document number + reference (and payment references) per transaction.
  static Future<Map<String, String>> _documentLabels(
    DatabaseExecutor db,
    List<BookTransaction> txs,
  ) async {
    final ids = {
      for (final t in txs)
        if (t.documentId != null && t.source != EntrySource.depositApplication)
          t.documentId!,
    };
    if (ids.isEmpty) return const {};
    final docs = <int, Map<String, Object?>>{};
    final pays = <int, List<Map<String, Object?>>>{};
    final list = ids.toList();
    for (var i = 0; i < list.length; i += 500) {
      final chunk = list.sublist(
        i,
        i + 500 > list.length ? list.length : i + 500,
      );
      final q = List.filled(chunk.length, '?').join(',');
      for (final r in await db.rawQuery(
        'SELECT id, document_number, reference FROM documents '
        'WHERE id IN ($q)',
        chunk,
      )) {
        docs[(r['id'] as num).toInt()] = r;
      }
      for (final r in await db.rawQuery(
        'SELECT document_id, date, reference FROM document_payments '
        "WHERE document_id IN ($q) AND reference IS NOT NULL "
        "AND reference != ''",
        chunk,
      )) {
        pays.putIfAbsent((r['document_id'] as num).toInt(), () => []).add(r);
      }
    }
    final out = <String, String>{};
    for (final t in txs) {
      final d = t.documentId == null ? null : docs[t.documentId];
      if (d == null) continue;
      final parts = <String>[d['document_number'] as String? ?? ''];
      final ref = d['reference'] as String?;
      if (ref != null && ref.isNotEmpty) parts.add(ref);
      if (_kind(t.source) == 'payment') {
        for (final p in pays[t.documentId] ?? const []) {
          final pd = DateTime.tryParse(p['date'] as String? ?? '');
          if (pd != null && _dayOf(pd) == t.date) {
            parts.add(p['reference'] as String);
          }
        }
      }
      out[t.key] = parts.where((p) => p.isNotEmpty).join(' · ');
    }
    return out;
  }

  static Future<int> addStatementLine(
    int sessionId, {
    required DateTime date,
    required double amount,
    String? reference,
  }) async {
    AccessGuard.require(PermissionRegistry.accountsReconcile);
    final db = await DatabaseHelper.instance.database;
    return db.transaction((txn) async {
      await _openSession(txn, sessionId);
      if (!MoneyUtils.isValidAmount(amount)) {
        throw const ReconciliationException(
          ReconciliationException.invalidAmount,
        );
      }
      final digits = await _digits(txn);
      final ref = reference?.trim();
      return txn.insert('reconciliation_statement_lines', {
        'session_id': sessionId,
        'line_date': _day(date),
        'amount_minor': _minor(amount, digits),
        'reference': (ref == null || ref.isEmpty) ? null : ref,
        'created_at': DateTime.now().toIso8601String(),
      });
    });
  }

  static Future<void> deleteStatementLine(int sessionId, int lineId) async {
    AccessGuard.require(PermissionRegistry.accountsReconcile);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      await _openSession(txn, sessionId);
      await txn.delete(
        'reconciliation_statement_lines',
        where: 'id = ? AND session_id = ?',
        whereArgs: [lineId, sessionId],
      );
    });
  }

  static DateTime? _parseDate(String s) {
    final t = s.trim();
    final iso = DateTime.tryParse(t);
    if (iso != null) return iso;
    final m = RegExp(r'^(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})$').firstMatch(t);
    if (m == null) return null;
    final d = int.parse(m.group(1)!);
    final mo = int.parse(m.group(2)!);
    final y = int.parse(m.group(3)!);
    if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
    return DateTime(y, mo, d);
  }

  /// Imports statement lines from CSV text (date, amount, reference; a
  /// header or invalid row is skipped). Returns (imported, skipped).
  static Future<(int, int)> importStatementCsv(
    int sessionId,
    String csvText,
  ) async {
    AccessGuard.require(PermissionRegistry.accountsReconcile);
    final rows = CsvService.parseCsv(csvText);
    final db = await DatabaseHelper.instance.database;
    return db.transaction((txn) async {
      await _openSession(txn, sessionId);
      final digits = await _digits(txn);
      var imported = 0;
      var skipped = 0;
      for (final r in rows) {
        if (r.every((c) => c.trim().isEmpty)) continue;
        final date = r.isNotEmpty ? _parseDate(r[0]) : null;
        final amount = r.length > 1
            ? double.tryParse(r[1].trim().replaceAll(',', ''))
            : null;
        if (date == null ||
            amount == null ||
            !MoneyUtils.isValidAmount(amount)) {
          skipped++;
          continue;
        }
        final ref = r.length > 2
            ? CsvService.unescapeFormulaPrefix(r[2].trim())
            : '';
        await txn.insert('reconciliation_statement_lines', {
          'session_id': sessionId,
          'line_date': _day(date),
          'amount_minor': MoneyUtils.toMinorUnits(amount, digits),
          'reference': ref.isEmpty ? null : ref,
          'created_at': DateTime.now().toIso8601String(),
        });
        imported++;
      }
      await AuditService.instance.logEvent(
        txn,
        'reconciliation_statement_imported',
        entityType: 'reconciliation',
        entityId: sessionId,
        details: 'imported=$imported skipped=$skipped',
      );
      return (imported, skipped);
    });
  }

  /// Ticks / unticks [tx] as cleared in this (open) session. An item
  /// cleared by another session cannot be ticked again (unique index).
  static Future<void> setReconciled(
    int sessionId,
    BookTransaction tx, {
    required bool reconciled,
  }) async {
    AccessGuard.require(PermissionRegistry.accountsReconcile);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final s = await _openSession(txn, sessionId);
      if (!reconciled) {
        await txn.delete(
          'reconciliation_items',
          where: 'session_id = ? AND item_key = ?',
          whereArgs: [sessionId, tx.key],
        );
        return;
      }
      if (tx.date.isAfter(s.statementDate)) {
        throw const ReconciliationException(
          ReconciliationException.invalidDate,
        );
      }
      final existing = await txn.query(
        'reconciliation_items',
        where: 'account_code = ? AND item_key = ?',
        whereArgs: [s.accountCode, tx.key],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        if ((existing.first['session_id'] as num).toInt() != sessionId) {
          throw const ReconciliationException(
            ReconciliationException.itemsChanged,
          );
        }
        await txn.update(
          'reconciliation_items',
          {'amount_minor': tx.amountMinor},
          where: 'id = ?',
          whereArgs: [existing.first['id']],
        );
        return;
      }
      await txn.insert('reconciliation_items', {
        'session_id': sessionId,
        'account_code': s.accountCode,
        'item_key': tx.key,
        'item_date': _day(tx.date),
        'amount_minor': tx.amountMinor,
        'created_at': DateTime.now().toIso8601String(),
        'created_by': AccessContext.currentUserId,
      });
    });
  }

  /// Finalizes an open session: every ticked item must still exist with
  /// the ticked amount and the statement must equal the cleared balance
  /// exactly (minor units). Figures are frozen; audited.
  static Future<void> finalize(int sessionId) async {
    AccessGuard.require(PermissionRegistry.accountsReconcile);
    final view = await load(sessionId);
    if (!view.session.isOpen) {
      throw const ReconciliationException(ReconciliationException.notOpen);
    }
    if (view.changedKeys.isNotEmpty) {
      throw const ReconciliationException(ReconciliationException.itemsChanged);
    }
    if (view.differenceMinor != 0) {
      throw const ReconciliationException(ReconciliationException.notBalanced);
    }
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final s = await _openSession(txn, sessionId);
      // Ticks changed between load and here -> recompute from the table.
      final sum =
          (await txn.rawQuery(
                'SELECT COALESCE(SUM(amount_minor), 0) AS s '
                'FROM reconciliation_items WHERE session_id = ?',
                [sessionId],
              )).first['s']
              as num;
      final cleared = s.openingMinor + sum.toInt();
      if (cleared != s.statementMinor) {
        throw const ReconciliationException(
          ReconciliationException.notBalanced,
        );
      }
      await txn.update(
        'reconciliation_sessions',
        {
          'status': statusFinalized,
          'book_balance_minor': view.bookMinor,
          'cleared_balance_minor': cleared,
          'difference_minor': view.bookVsStatementMinor,
          'finalized_at': DateTime.now().toIso8601String(),
          'finalized_by': AccessContext.currentUserId,
        },
        where: 'id = ?',
        whereArgs: [sessionId],
      );
      await AuditService.instance.logEvent(
        txn,
        'reconciliation_finalized',
        entityType: 'reconciliation',
        entityId: sessionId,
        details:
            'account=${s.accountCode} statement_date=${_day(s.statementDate)} '
            'statement_minor=${s.statementMinor} cleared_minor=$cleared '
            'book_minor=${view.bookMinor} items=${view.ticked.length}',
      );
    });
  }

  /// Reopens the latest finalized session of its account (no other open
  /// session). Its ticked items stay; figures are recomputed at the next
  /// finalize. Audited.
  static Future<void> reopen(int sessionId) async {
    AccessGuard.require(PermissionRegistry.accountsReconcile);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final s = await _session(txn, sessionId);
      if (s.isOpen) {
        throw const ReconciliationException(ReconciliationException.notLatest);
      }
      final latest = await _latestFinalized(txn, s.accountCode);
      final newer = await txn.query(
        'reconciliation_sessions',
        where: 'account_code = ? AND id != ? AND (status = ? OR id > ?)',
        whereArgs: [s.accountCode, sessionId, statusOpen, sessionId],
        limit: 1,
      );
      if (latest == null ||
          (latest['id'] as num).toInt() != sessionId ||
          newer.isNotEmpty) {
        throw const ReconciliationException(ReconciliationException.notLatest);
      }
      await txn.update(
        'reconciliation_sessions',
        {
          'status': statusOpen,
          'book_balance_minor': null,
          'cleared_balance_minor': null,
          'difference_minor': null,
          'finalized_at': null,
          'finalized_by': null,
        },
        where: 'id = ?',
        whereArgs: [sessionId],
      );
      await AuditService.instance.logEvent(
        txn,
        'reconciliation_reopened',
        entityType: 'reconciliation',
        entityId: sessionId,
        details:
            'account=${s.accountCode} statement_date=${_day(s.statementDate)} '
            'was_book_minor=${s.bookMinor} was_cleared_minor=${s.clearedMinor}',
      );
    });
  }
}
