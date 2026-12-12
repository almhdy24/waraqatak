import 'package:sqflite/sqflite.dart';

import '../../database/database_helper.dart';
import '../../models/currency.dart';
import '../../utils/money_utils.dart';
import '../access/access_context.dart';
import '../access/access_guard.dart';
import '../access/audit_service.dart';
import '../access/permission_registry.dart';
import 'chart_of_accounts_service.dart';
import 'journal_draft.dart';
import 'journal_writer.dart';
import 'ledger.dart';

/// S3-06: manual journal errors (localized via ErrorUtils).
class ManualJournalException implements Exception {
  static const String memoRequired = 'memo_required';
  static const String tooFewLines = 'too_few_lines';
  static const String invalidLine = 'invalid_line';
  static const String unbalanced = 'unbalanced';
  static const String invalidAccount = 'invalid_account';
  static const String controlAccount = 'control_account';
  static const String alreadyReversed = 'already_reversed';
  static const String isReversal = 'is_reversal';
  static const String notFound = 'not_found';
  static const String assetEntry = 'asset_entry'; // S3-12

  final String code;
  const ManualJournalException(this.code);

  @override
  String toString() => 'ManualJournalException($code)';
}

/// One line typed by the user (amounts in the base currency).
class ManualLineInput {
  final String accountCode;
  final double debit;
  final double credit;
  final int? contactId;
  const ManualLineInput(
    this.accountCode, {
    this.debit = 0,
    this.credit = 0,
    this.contactId,
  });
}

/// A stored manual entry (list screen).
class ManualJournalRecord {
  final int id;
  final DateTime date;
  final String memo;
  final int? reversesId;
  final int? reversedById;
  final List<JournalLineDraft> lines;
  const ManualJournalRecord({
    required this.id,
    required this.date,
    required this.memo,
    required this.reversesId,
    required this.reversedById,
    required this.lines,
  });
  int get totalMinor => lines.fold(0, (s, l) => s + l.debitMinor);
}

/// S3-06: manual journal entries (`source_type 'manual'`). Requires
/// `journal.manual` (owner / accountant template), audited, period lock
/// honoured, balanced in minor units (JournalWriter), append-only: a
/// correction is a reversing entry at the original date.
///
/// Source of truth = `manual_journal_entries/lines`; the derived ledger
/// ([loadEntries]) and the backfill rebuild the same journal entry from
/// them, so parity stays exact and a journal rebuild never loses them.
class ManualJournalService {
  ManualJournalService._();

  /// Subledger control accounts: balances must match documents (customer /
  /// supplier balances, stock value, unapplied deposits), so they are posted
  /// from documents only.
  static const Set<String> controlAccounts = {
    '1130', // receivables
    '1140', // inventory
    '2110', // payables
    '2130', // customer deposits
  };

  static Future<int> _digits(DatabaseExecutor db) async {
    final b = await db.query('businesses', limit: 1);
    final code = b.isEmpty ? 'SDG' : (b.first['currency_code'] as String?);
    return Currency.decimalDigitsForCode(code ?? 'SDG');
  }

  static String _day(DateTime d) =>
      DateTime(d.year, d.month, d.day).toIso8601String();

  static Future<bool> _hasTables(DatabaseExecutor db) async =>
      (await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' "
        "AND name='manual_journal_entries'",
      )).isNotEmpty;

  /// Manual entries as ledger entries (derived ledger / backfill input).
  /// Never throws for a database without the tables.
  static Future<List<JournalEntry>> loadEntries(
    DatabaseExecutor db, {
    required int decimalDigits,
  }) async {
    if (!await _hasTables(db)) return const [];
    final rows = await db.rawQuery('''
      SELECT e.id, e.entry_date, e.memo, e.kind, l.account_code, l.debit_minor,
             l.credit_minor, l.contact_id
      FROM manual_journal_entries e
      JOIN manual_journal_lines l ON l.manual_entry_id = e.id
      ORDER BY e.id, l.id
    ''');
    final byId = <int, (DateTime, String, List<JournalLine>)>{};
    final closing = <int>{}; // S3-09
    for (final r in rows) {
      final id = (r['id'] as num).toInt();
      if (r['kind'] == closingKind) closing.add(id);
      final e = byId.putIfAbsent(
        id,
        () => (
          DateTime.parse(r['entry_date'] as String),
          r['memo'] as String? ?? '',
          <JournalLine>[],
        ),
      );
      final code = r['account_code'] as String;
      e.$3.add(
        JournalLine(
          Accounts.tryByCode(code) ?? Account(code, _typeOf(code)),
          debit: MoneyUtils.fromMinorUnits(
            (r['debit_minor'] as num).toInt(),
            decimalDigits,
          ),
          credit: MoneyUtils.fromMinorUnits(
            (r['credit_minor'] as num).toInt(),
            decimalDigits,
          ),
          contactId: (r['contact_id'] as num?)?.toInt(),
        ),
      );
    }
    return [
      for (final e in byId.entries)
        JournalEntry(
          date: e.value.$1,
          source: closing.contains(e.key)
              ? EntrySource.yearEndClosing
              : EntrySource.manual,
          sourceId: e.key,
          reference: e.value.$2,
          lines: e.value.$3,
        ),
    ];
  }

  static AccountType _typeOf(String code) {
    final c = int.tryParse(code) ?? 6000;
    if (c < 2000) return AccountType.asset;
    if (c < 3000) return AccountType.liability;
    if (c < 4000) return AccountType.equity;
    if (c < 5000) return AccountType.revenue;
    return AccountType.expense;
  }

  /// Validates and converts typed lines to minor units (pure; tested).
  static List<JournalLineDraft> buildLines(
    List<ManualLineInput> lines,
    int digits,
  ) {
    if (lines.length < 2) {
      throw const ManualJournalException(ManualJournalException.tooFewLines);
    }
    final out = <JournalLineDraft>[];
    for (final l in lines) {
      if (!MoneyUtils.isValidAmount(l.debit) ||
          !MoneyUtils.isValidAmount(l.credit) ||
          l.debit < 0 ||
          l.credit < 0) {
        throw const ManualJournalException(ManualJournalException.invalidLine);
      }
      final dr = MoneyUtils.toMinorUnits(l.debit, digits);
      final cr = MoneyUtils.toMinorUnits(l.credit, digits);
      if ((dr > 0) == (cr > 0)) {
        throw const ManualJournalException(ManualJournalException.invalidLine);
      }
      out.add(
        JournalLineDraft(
          accountCode: l.accountCode.trim(),
          debitMinor: dr,
          creditMinor: cr,
          contactId: l.contactId,
        ),
      );
    }
    final dr = out.fold(0, (s, l) => s + l.debitMinor);
    final cr = out.fold(0, (s, l) => s + l.creditMinor);
    if (dr != cr) {
      throw const ManualJournalException(ManualJournalException.unbalanced);
    }
    return out;
  }

  static Future<void> _assertOpenPeriod(
    DatabaseExecutor txn,
    DateTime date,
  ) async {
    final lock = await DatabaseHelper.instance.getBooksClosedThrough(txn: txn);
    if (lock == null) return;
    final day = DateTime(date.year, date.month, date.day);
    if (!day.isAfter(DateTime(lock.year, lock.month, lock.day))) {
      throw PeriodClosedException(date: date, lockDate: lock);
    }
  }

  /// S3-08: writes a validated, balanced entry (row + journal) inside the
  /// caller's transaction; [kind] marks system-generated entries
  /// ('opening'). Callers enforce their own permission and period lock.
  static Future<int> writeInTxn(
    Transaction txn, {
    required DateTime date,
    required String memo,
    required List<JournalLineDraft> lines,
    String? kind,
    int? reversesManualId,
    int? reversesJournalId,
  }) => _write(
    txn,
    date: date,
    memo: memo,
    lines: lines,
    kind: kind,
    reversesManualId: reversesManualId,
    reversesJournalId: reversesJournalId,
  );

  /// S3-R2: the current journal entry of manual row [manualId], found by its
  /// stable source key (`source_type` manual/closing + `source_id`), not by
  /// the stored `journal_entry_id` (a journal rebuild re-creates ids).
  /// Null when the journal does not hold it (not backfilled yet).
  static Future<int?> journalEntryIdOf(
    DatabaseExecutor db,
    int manualId,
  ) async {
    final r = await db.rawQuery(
      "SELECT id FROM journal_entries WHERE source_type IN ('manual', "
      "'closing') AND source_id = ? AND reverses_entry_id IS NULL "
      'ORDER BY id LIMIT 1',
      [manualId],
    );
    return (r.firstOrNull?['id'] as num?)?.toInt();
  }

  /// S3-09: kind of year-end closing entries (journal `source_type
  /// 'closing'`); reversed only through the year-end service.
  static const String closingKind = 'closing';

  static Future<int> _write(
    Transaction txn, {
    required DateTime date,
    required String memo,
    required List<JournalLineDraft> lines,
    int? reversesManualId,
    int? reversesJournalId,
    String? kind,
  }) async {
    final id = await txn.insert('manual_journal_entries', {
      'entry_date': _day(date),
      'memo': memo,
      if (kind != null) 'kind': kind,
      'reverses_manual_id': reversesManualId,
      'created_at': DateTime.now().toIso8601String(),
      'created_by': AccessContext.currentUserId,
    });
    for (final l in lines) {
      await txn.insert('manual_journal_lines', {
        'manual_entry_id': id,
        'account_code': l.accountCode,
        'debit_minor': l.debitMinor,
        'credit_minor': l.creditMinor,
        'contact_id': l.contactId,
      });
    }
    final journalId = await JournalWriter.write(
      txn,
      JournalEntryDraft(
        entryNo: kind == closingKind ? 'JE-CLS-$id' : 'JE-MAN-$id',
        effectiveDate: DateTime.parse(_day(date)),
        postedAt: DateTime.now(),
        sourceType: kind == closingKind ? 'closing' : 'manual',
        sourceId: id,
        memo: memo,
        reversesEntryId: reversesJournalId,
        lines: lines,
      ),
    );
    await txn.update(
      'manual_journal_entries',
      {'journal_entry_id': journalId},
      where: 'id = ?',
      whereArgs: [id],
    );
    return id;
  }

  /// Posts a manual entry. Returns its id.
  static Future<int> post({
    required DateTime date,
    required String memo,
    required List<ManualLineInput> lines,
  }) async {
    AccessGuard.require(PermissionRegistry.journalManual);
    final m = memo.trim();
    if (m.isEmpty) {
      throw const ManualJournalException(ManualJournalException.memoRequired);
    }
    final db = await DatabaseHelper.instance.database;
    await ChartOfAccountsService.load(executor: db);
    return db.transaction((txn) async {
      final drafts = buildLines(lines, await _digits(txn));
      for (final l in drafts) {
        if (controlAccounts.contains(l.accountCode)) {
          throw const ManualJournalException(
            ManualJournalException.controlAccount,
          );
        }
        final r = await txn.query(
          'accounts',
          where: 'code = ?',
          whereArgs: [l.accountCode],
          limit: 1,
        );
        final a = r.isEmpty ? null : ChartAccount.fromRow(r.first);
        if (a == null || !a.isActive) {
          throw const ManualJournalException(
            ManualJournalException.invalidAccount,
          );
        }
      }
      await _assertOpenPeriod(txn, date);
      final id = await _write(txn, date: date, memo: m, lines: drafts);
      final total = drafts.fold(0, (s, l) => s + l.debitMinor);
      await AuditService.instance.logEvent(
        txn,
        'manual_journal_posted',
        entityType: 'manual_journal',
        entityId: id,
        details:
            'date=${_day(date).substring(0, 10)} total_minor=$total '
            'lines=${drafts.map((l) => '${l.accountCode}:${l.debitMinor}/${l.creditMinor}').join(',')} '
            'memo="$m"',
      );
      return id;
    });
  }

  /// Reverses manual entry [id] with a flipped entry dated at the original
  /// date (refused when that date is in a closed period). Returns the new id.
  static Future<int> reverse(int id, {String? memo}) async {
    AccessGuard.require(PermissionRegistry.journalManual);
    final db = await DatabaseHelper.instance.database;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'manual_journal_entries',
        columns: ['kind'],
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw const ManualJournalException(ManualJournalException.notFound);
      }
      final kind = rows.first['kind'] as String?;
      if (kind == closingKind) {
        // S3-09: year-end closings are reversed by the year-end service.
        throw const ManualJournalException(ManualJournalException.notFound);
      }
      if (kind != null && kind.startsWith(assetKindPrefix)) {
        // S3-12: fixed-asset entries are corrected from the asset register
        // only (the register rows must follow the journal).
        throw const ManualJournalException(ManualJournalException.assetEntry);
      }
      return reverseInTxn(txn, id, memo: memo);
    });
  }

  /// S3-12: prefix of the `kind` of entries owned by the asset register.
  static const String assetKindPrefix = 'asset_';

  /// Reverses manual entry [id] inside the caller's transaction (flipped
  /// lines at the original date, period lock honoured, audited). Callers
  /// enforce their own permission. Returns the new entry id.
  static Future<int> reverseInTxn(
    Transaction txn,
    int id, {
    String? memo,
    String? kind,
  }) async {
    {
      final rows = await txn.query(
        'manual_journal_entries',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw const ManualJournalException(ManualJournalException.notFound);
      }
      final orig = rows.first;
      if (orig['reverses_manual_id'] != null) {
        throw const ManualJournalException(ManualJournalException.isReversal);
      }
      final done = await txn.query(
        'manual_journal_entries',
        where: 'reverses_manual_id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (done.isNotEmpty) {
        throw const ManualJournalException(
          ManualJournalException.alreadyReversed,
        );
      }
      final date = DateTime.parse(orig['entry_date'] as String);
      await _assertOpenPeriod(txn, date);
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
            contactId: (r['contact_id'] as num?)?.toInt(),
          ),
      ];
      final m = (memo?.trim().isNotEmpty ?? false)
          ? memo!.trim()
          : orig['memo'] as String; // S3-R2: the list labels reversals
      final newId = await _write(
        txn,
        date: date,
        memo: m,
        lines: lines,
        reversesManualId: id,
        reversesJournalId: await journalEntryIdOf(txn, id),
        kind: kind,
      );
      await AuditService.instance.logEvent(
        txn,
        'manual_journal_reversed',
        entityType: 'manual_journal',
        entityId: newId,
        details: 'reverses=$id date=${_day(date).substring(0, 10)}',
      );
      return newId;
    }
  }

  /// Stored entries, newest first.
  static Future<List<ManualJournalRecord>> list() async {
    AccessGuard.require(PermissionRegistry.journalManual);
    final db = await DatabaseHelper.instance.database;
    final heads = await db.query(
      'manual_journal_entries',
      where: "kind IS NULL OR kind != 'closing'", // S3-09: own screen
      orderBy: 'entry_date DESC, id DESC',
    );
    final lines = await db.query('manual_journal_lines', orderBy: 'id');
    final byEntry = <int, List<JournalLineDraft>>{};
    for (final r in lines) {
      byEntry
          .putIfAbsent((r['manual_entry_id'] as num).toInt(), () => [])
          .add(
            JournalLineDraft(
              accountCode: r['account_code'] as String,
              debitMinor: (r['debit_minor'] as num).toInt(),
              creditMinor: (r['credit_minor'] as num).toInt(),
              contactId: (r['contact_id'] as num?)?.toInt(),
            ),
          );
    }
    final reversedBy = {
      for (final h in heads)
        if (h['reverses_manual_id'] != null)
          (h['reverses_manual_id'] as num).toInt(): (h['id'] as num).toInt(),
    };
    return [
      for (final h in heads)
        ManualJournalRecord(
          id: (h['id'] as num).toInt(),
          date: DateTime.parse(h['entry_date'] as String),
          memo: h['memo'] as String? ?? '',
          reversesId: (h['reverses_manual_id'] as num?)?.toInt(),
          reversedById: reversedBy[(h['id'] as num).toInt()],
          lines: byEntry[(h['id'] as num).toInt()] ?? const [],
        ),
    ];
  }

  static Future<int> decimalDigits() async =>
      _digits(await DatabaseHelper.instance.database);
}
