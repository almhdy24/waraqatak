import 'package:sqflite/sqflite.dart';

import '../../database/database_helper.dart';
import '../access/access_guard.dart';
import '../access/audit_service.dart';
import '../access/permission_registry.dart';
import 'ledger.dart';

/// S3-01: table-driven chart of accounts (`accounts`).
///
/// System accounts keep their immutable codes and constant types
/// ([Accounts]); the table adds names, user accounts, parent and
/// active flag. Reports call [load] before reading the books so that
/// user accounts resolve to their own code/type/name.
class ChartOfAccountsService {
  ChartOfAccountsService._();

  /// Reads the `accounts` table into [Accounts.setChart]. Never throws for a
  /// missing table (old/test databases): the constant list stays the
  /// fallback.
  static Future<List<ChartAccount>> load({DatabaseExecutor? executor}) async {
    final db = executor ?? await DatabaseHelper.instance.database;
    final t = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='accounts'",
    );
    if (t.isEmpty) return const [];
    final rows = await db.query('accounts', orderBy: 'code');
    final out = rows
        .map(ChartAccount.fromRow)
        .whereType<ChartAccount>()
        .toList();
    Accounts.setChart(out);
    return out;
  }

  /// S3-02: code range of user accounts per type (4 digits, first digit =
  /// account class; expenses 5xxx-6xxx). System codes inside a range are
  /// refused as duplicates. The type of an account never changes (system
  /// accounts are immutable; a user account's type is bound to its code).
  static (int, int) codeRange(AccountType type) => switch (type) {
    AccountType.asset => (1000, 1999),
    AccountType.liability => (2000, 2999),
    AccountType.equity => (3000, 3999),
    AccountType.revenue => (4000, 4999),
    AccountType.expense => (5000, 6999),
  };

  static Future<Map<String, Object?>> _row(
    DatabaseExecutor db,
    String code,
  ) async {
    final rows = await db.query(
      'accounts',
      where: 'code = ?',
      whereArgs: [code],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw const ChartOfAccountsException(ChartOfAccountsException.notFound);
    }
    return rows.first;
  }

  static Future<Map<String, Object?>> _userRow(
    DatabaseExecutor db,
    String code,
  ) async {
    final r = await _row(db, code);
    if (((r['is_system'] as num?) ?? 1).toInt() == 1 ||
        Accounts.all.any((a) => a.code == code)) {
      throw const ChartOfAccountsException(
        ChartOfAccountsException.systemAccount,
      );
    }
    return r;
  }

  /// Whether any journal line (live, reversal, backfill) uses [code].
  static Future<bool> hasJournalLines(DatabaseExecutor db, String code) async =>
      (await db.rawQuery(
        'SELECT 1 FROM journal_lines WHERE account_code = ? LIMIT 1',
        [code],
      )).isNotEmpty;

  static (String, String) _names(String nameAr, String nameEn) {
    final ar = nameAr.trim();
    final en = nameEn.trim();
    if (ar.isEmpty && en.isEmpty) {
      throw const ChartOfAccountsException(
        ChartOfAccountsException.nameRequired,
      );
    }
    return (ar.isEmpty ? en : ar, en.isEmpty ? ar : en);
  }

  /// Adds a user account (`is_system = 0`, active). Requires
  /// `accounts.manage`; audited; writes no journal line.
  static Future<void> addAccount({
    required String code,
    required String nameAr,
    required String nameEn,
    required AccountType type,
    String? parent,
  }) async {
    AccessGuard.require(PermissionRegistry.accountsManage);
    final c = code.trim();
    if (!RegExp(r'^[0-9]{4}$').hasMatch(c)) {
      throw const ChartOfAccountsException(
        ChartOfAccountsException.invalidCode,
      );
    }
    final (lo, hi) = codeRange(type);
    final n = int.parse(c);
    if (n < lo || n > hi) {
      throw const ChartOfAccountsException(
        ChartOfAccountsException.codeOutOfRange,
      );
    }
    final (ar, en) = _names(nameAr, nameEn);
    final p = (parent?.trim().isEmpty ?? true) ? null : parent!.trim();
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final dup = await txn.query(
        'accounts',
        where: 'code = ?',
        whereArgs: [c],
        limit: 1,
      );
      if (dup.isNotEmpty || Accounts.all.any((a) => a.code == c)) {
        throw const ChartOfAccountsException(
          ChartOfAccountsException.duplicateCode,
        );
      }
      if (p != null) {
        final pr = await txn.query(
          'accounts',
          where: 'code = ?',
          whereArgs: [p],
          limit: 1,
        );
        if (p == c || pr.isEmpty || pr.first['type'] != type.name) {
          throw const ChartOfAccountsException(
            ChartOfAccountsException.invalidParent,
          );
        }
      }
      await txn.insert('accounts', {
        'code': c,
        'name_ar': ar,
        'name_en': en,
        'type': type.name,
        'normal_side': type == AccountType.asset || type == AccountType.expense
            ? 'debit'
            : 'credit',
        'is_system': 0,
        'is_active': 1,
        'parent': p,
      });
      await AuditService.instance.logEvent(
        txn,
        'account_created',
        entityType: 'account',
        details:
            'code=$c type=${type.name} name_ar="$ar" name_en="$en"'
            '${p == null ? '' : ' parent=$p'}',
      );
    });
    await load();
  }

  /// Renames a user account (system names are fixed). Audited.
  static Future<void> renameAccount(
    String code, {
    required String nameAr,
    required String nameEn,
  }) async {
    AccessGuard.require(PermissionRegistry.accountsManage);
    final (ar, en) = _names(nameAr, nameEn);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final old = await _userRow(txn, code);
      await txn.update(
        'accounts',
        {'name_ar': ar, 'name_en': en},
        where: 'code = ?',
        whereArgs: [code],
      );
      await AuditService.instance.logEvent(
        txn,
        'account_renamed',
        entityType: 'account',
        details:
            'code=$code from="${old['name_ar']}"/"${old['name_en']}" '
            'to="$ar"/"$en"',
      );
    });
    await load();
  }

  /// Deactivates/reactivates a user account: hidden from pickers, history
  /// and balances unchanged. Refused while a payment method posts to it.
  /// Audited.
  static Future<void> setAccountActive(
    String code, {
    required bool active,
  }) async {
    AccessGuard.require(PermissionRegistry.accountsManage);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      await _userRow(txn, code);
      if (!active && await isMappedToPaymentMethod(txn, code)) {
        throw const ChartOfAccountsException(ChartOfAccountsException.inUse);
      }
      await txn.update(
        'accounts',
        {'is_active': active ? 1 : 0},
        where: 'code = ?',
        whereArgs: [code],
      );
      await AuditService.instance.logEvent(
        txn,
        'account_active_changed',
        entityType: 'account',
        details: 'code=$code active=$active',
      );
    });
    await load();
  }

  /// Deletes a user account that was never used: no journal line, no child
  /// account, no payment-method mapping. Otherwise only deactivation is
  /// allowed. Audited.
  static Future<void> deleteAccount(String code) async {
    AccessGuard.require(PermissionRegistry.accountsManage);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final r = await _userRow(txn, code);
      if (await hasJournalLines(txn, code)) {
        throw const ChartOfAccountsException(
          ChartOfAccountsException.hasJournalLines,
        );
      }
      final children = await txn.query(
        'accounts',
        where: 'parent = ?',
        whereArgs: [code],
        limit: 1,
      );
      if (children.isNotEmpty ||
          await isMappedToPaymentMethod(txn, code, includeHistory: true)) {
        throw const ChartOfAccountsException(ChartOfAccountsException.inUse);
      }
      await txn.delete('accounts', where: 'code = ?', whereArgs: [code]);
      await AuditService.instance.logEvent(
        txn,
        'account_deleted',
        entityType: 'account',
        details:
            'code=$code name_ar="${r['name_ar']}" name_en="${r['name_en']}"',
      );
    });
    await load();
  }

  /// Whether a payment method maps to [code] (S3-03; false before the
  /// column exists).
  static Future<bool> isMappedToPaymentMethod(
    DatabaseExecutor db,
    String code, {
    bool includeHistory = false,
  }) async {
    final cols = await db.rawQuery('PRAGMA table_info(payment_methods)');
    if (!cols.any((c) => c['name'] == 'account_code')) return false;
    if ((await db.rawQuery(
      'SELECT 1 FROM payment_methods WHERE account_code = ? LIMIT 1',
      [code],
    )).isNotEmpty) {
      return true;
    }
    // S3-R1 (P1-1): an account in the mapping history still resolves the
    // money account of documents recorded while it was mapped, so it can
    // never be deleted (deactivating is harmless: resolution ignores it).
    if (!includeHistory) return false;
    final hist = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' "
      "AND name='payment_method_account_history'",
    );
    return hist.isNotEmpty &&
        (await db.rawQuery(
          'SELECT 1 FROM payment_method_account_history '
          'WHERE account_code = ? LIMIT 1',
          [code],
        )).isNotEmpty;
  }
}
