import 'package:sqflite/sqflite.dart';

import '../../database/database_helper.dart';
import '../../models/currency.dart';
import '../../utils/money_utils.dart';
import '../access/access_guard.dart';
import '../access/audit_service.dart';
import '../access/permission_registry.dart';
import 'chart_of_accounts_service.dart';
import 'journal_draft.dart';
import 'ledger.dart';
import 'ledger_service.dart';
import 'manual_journal_service.dart';

/// S3-09: year-end closing errors (localized via ErrorUtils).
class YearEndException implements Exception {
  static const String nothingToClose = 'nothing_to_close';
  static const String notAfterLastClosing = 'not_after_last_closing';
  static const String notLatest = 'not_latest';
  static const String alreadyReversed = 'already_reversed';
  static const String notFound = 'not_found';

  final String code;
  const YearEndException(this.code);

  @override
  String toString() => 'YearEndException($code)';
}

/// One account line of a closing (balance being closed, minor units:
/// positive = debit balance).
class YearEndLine {
  final String accountCode;
  final int balanceMinor;
  const YearEndLine(this.accountCode, this.balanceMinor);
}

class YearEndPreview {
  final DateTime yearEnd;
  final List<YearEndLine> lines;

  /// Net profit of the unclosed period (credit to 3400 when positive).
  final int netProfitMinor;
  final int decimalDigits;
  const YearEndPreview({
    required this.yearEnd,
    required this.lines,
    required this.netProfitMinor,
    required this.decimalDigits,
  });
}

class YearEndClosingRecord {
  final int id;
  final DateTime yearEnd;
  final int netProfitMinor;
  final int? reversedById;
  const YearEndClosingRecord({
    required this.id,
    required this.yearEnd,
    required this.netProfitMinor,
    required this.reversedById,
  });
}

/// S3-09: year-end closing.
///
/// Closing = one append-only manual-style entry (`manual_journal_entries`
/// kind 'closing', journal `source_type 'closing'`, `JE-CLS-<id>`) dated at
/// the fiscal year end that brings every revenue/expense account (system and
/// user accounts, by type) to zero against 3400 retained earnings. Because
/// it is a manual-entry row, the derived ledger/backfill re-create it, so
/// parity holds. The income statement ignores closing entries (the closed
/// year still shows its profit); later periods start at zero P&L and the
/// balance sheet carries the result in 3400.
///
/// Balances are read from the reports' book ([LedgerService.load]) up to
/// the end of the year-end day, so what is closed is what the user sees.
/// Correction = reversal of the latest active closing (same date, refused
/// once the period is locked). Always locks the books through the year end
/// in the same transaction (S3-R3). `accounting.year_end` +
/// `accounting.period_lock`, audited.
class YearEndService {
  YearEndService._();

  static Future<int> _digits(DatabaseExecutor db) async {
    final b = await db.query('businesses', limit: 1);
    final code = b.isEmpty ? 'SDG' : (b.first['currency_code'] as String?);
    return Currency.decimalDigitsForCode(code ?? 'SDG');
  }

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  /// Dry run: what a closing at [yearEnd] would post.
  static Future<YearEndPreview> preview(DateTime yearEnd) async {
    AccessGuard.require(PermissionRegistry.accountingYearEnd);
    final db = await DatabaseHelper.instance.database;
    await ChartOfAccountsService.load(executor: db);
    final digits = await _digits(db);
    final book = await LedgerService.load();
    final day = _day(yearEnd);
    final end = day.add(const Duration(days: 1));
    final sums = <String, int>{};
    for (final e in book.entries) {
      if (!e.date.isBefore(end)) continue;
      for (final l in e.lines) {
        final t = l.account.type;
        if (t != AccountType.revenue && t != AccountType.expense) continue;
        sums[l.account.code] =
            (sums[l.account.code] ?? 0) +
            MoneyUtils.toMinorUnits(l.debit, digits) -
            MoneyUtils.toMinorUnits(l.credit, digits);
      }
    }
    final lines = [
      for (final e in sums.entries)
        if (e.value != 0) YearEndLine(e.key, e.value),
    ]..sort((a, b) => a.accountCode.compareTo(b.accountCode));
    final net = -lines.fold(0, (s, l) => s + l.balanceMinor);
    return YearEndPreview(
      yearEnd: day,
      lines: lines,
      netProfitMinor: net,
      decimalDigits: digits,
    );
  }

  static Future<List<Map<String, Object?>>> _active(DatabaseExecutor db) =>
      db.rawQuery(
        '''
        SELECT e.* FROM manual_journal_entries e
        WHERE e.kind = ? AND e.reverses_manual_id IS NULL
          AND NOT EXISTS (SELECT 1 FROM manual_journal_entries r
                          WHERE r.reverses_manual_id = e.id)
        ORDER BY e.entry_date DESC, e.id DESC
        ''',
        [ManualJournalService.closingKind],
      );

  /// Posts the closing at [yearEnd]. Returns the closing id.
  ///
  /// S3-R3 (P1-1): the books are ALWAYS locked through [yearEnd] in the
  /// same transaction ([lockBooks] kept for callers, ignored), so nothing
  /// can be posted into a closed year afterwards (documents, payments,
  /// manual entries, asset catch-up all honour the period lock). Reversing
  /// the closing needs the period reopened first (audited lock change).
  static Future<int> close(DateTime yearEnd, {bool lockBooks = true}) async {
    AccessGuard.require(PermissionRegistry.accountingYearEnd);
    AccessGuard.require(PermissionRegistry.accountingPeriodLock);
    final p = await preview(yearEnd);
    if (p.lines.isEmpty) {
      throw const YearEndException(YearEndException.nothingToClose);
    }
    final db = await DatabaseHelper.instance.database;
    return db.transaction((txn) async {
      await DatabaseHelper.instance.assertPeriodOpen(p.yearEnd, txn: txn);
      final active = await _active(txn);
      if (active.isNotEmpty) {
        final last = DateTime.parse(active.first['entry_date'] as String);
        if (!p.yearEnd.isAfter(last)) {
          throw const YearEndException(YearEndException.notAfterLastClosing);
        }
      }
      final drafts = <JournalLineDraft>[
        for (final l in p.lines)
          JournalLineDraft(
            accountCode: l.accountCode,
            debitMinor: l.balanceMinor < 0 ? -l.balanceMinor : 0,
            creditMinor: l.balanceMinor > 0 ? l.balanceMinor : 0,
          ),
        if (p.netProfitMinor != 0)
          JournalLineDraft(
            accountCode: Accounts.retainedEarnings.code,
            debitMinor: p.netProfitMinor < 0 ? -p.netProfitMinor : 0,
            creditMinor: p.netProfitMinor > 0 ? p.netProfitMinor : 0,
          ),
      ];
      final id = await ManualJournalService.writeInTxn(
        txn,
        date: p.yearEnd,
        memo:
            'Year-end closing ${p.yearEnd.toIso8601String().substring(0, 10)}',
        lines: drafts,
        kind: ManualJournalService.closingKind,
      );
      await AuditService.instance.logEvent(
        txn,
        'year_end_closed',
        entityType: 'year_end_closing',
        entityId: id,
        details:
            'year_end=${p.yearEnd.toIso8601String().substring(0, 10)} '
            'net_profit_minor=${p.netProfitMinor} accounts=${p.lines.length} '
            'lock_books=true',
      );
      await DatabaseHelper.instance.setBooksClosedThrough(p.yearEnd, txn: txn);
      return id;
    });
  }

  /// Reverses the latest active closing [id] (flipped entry, same date).
  static Future<int> reverse(int id) async {
    AccessGuard.require(PermissionRegistry.accountingYearEnd);
    final db = await DatabaseHelper.instance.database;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'manual_journal_entries',
        where: 'id = ? AND kind = ?',
        whereArgs: [id, ManualJournalService.closingKind],
        limit: 1,
      );
      if (rows.isEmpty || rows.first['reverses_manual_id'] != null) {
        throw const YearEndException(YearEndException.notFound);
      }
      final active = await _active(txn);
      if (!active.any((r) => r['id'] == id)) {
        throw const YearEndException(YearEndException.alreadyReversed);
      }
      if (active.first['id'] != id) {
        throw const YearEndException(YearEndException.notLatest);
      }
      final date = DateTime.parse(rows.first['entry_date'] as String);
      await DatabaseHelper.instance.assertPeriodOpen(date, txn: txn);
      final lines = [
        for (final r in await txn.query(
          'manual_journal_lines',
          where: 'manual_entry_id = ?',
          whereArgs: [id],
          orderBy: 'id',
        ))
          JournalLineDraft(
            accountCode: r['account_code'] as String,
            debitMinor: (r['credit_minor'] as num).toInt(),
            creditMinor: (r['debit_minor'] as num).toInt(),
          ),
      ];
      final newId = await ManualJournalService.writeInTxn(
        txn,
        date: date,
        memo: rows.first['memo'] as String, // list labels reversals
        lines: lines,
        kind: ManualJournalService.closingKind,
        reversesManualId: id,
        reversesJournalId: await ManualJournalService.journalEntryIdOf(txn, id),
      );
      await AuditService.instance.logEvent(
        txn,
        'year_end_reversed',
        entityType: 'year_end_closing',
        entityId: newId,
        details:
            'reverses=$id year_end=${date.toIso8601String().substring(0, 10)}',
      );
      return newId;
    });
  }

  /// Closings (not their reversals), newest first.
  static Future<List<YearEndClosingRecord>> list() async {
    AccessGuard.require(PermissionRegistry.accountingYearEnd);
    final db = await DatabaseHelper.instance.database;
    final rows = await db.rawQuery(
      '''
      SELECT e.id, e.entry_date,
        (SELECT r.id FROM manual_journal_entries r
         WHERE r.reverses_manual_id = e.id) AS reversed_by,
        (SELECT COALESCE(SUM(l.credit_minor - l.debit_minor), 0)
         FROM manual_journal_lines l
         WHERE l.manual_entry_id = e.id AND l.account_code = ?) AS net
      FROM manual_journal_entries e
      WHERE e.kind = ? AND e.reverses_manual_id IS NULL
      ORDER BY e.entry_date DESC, e.id DESC
      ''',
      [Accounts.retainedEarnings.code, ManualJournalService.closingKind],
    );
    return [
      for (final r in rows)
        YearEndClosingRecord(
          id: (r['id'] as num).toInt(),
          yearEnd: DateTime.parse(r['entry_date'] as String),
          netProfitMinor: (r['net'] as num).toInt(),
          reversedById: (r['reversed_by'] as num?)?.toInt(),
        ),
    ];
  }
}
