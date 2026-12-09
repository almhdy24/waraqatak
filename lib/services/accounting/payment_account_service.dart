import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../../database/database_helper.dart';
import '../access/access_context.dart';
import '../access/access_guard.dart';
import '../access/audit_service.dart';
import '../access/permission_registry.dart';
import 'ledger.dart';

/// S3-03: account per payment method.
///
/// Each method (cash, Bankak, Fawry, bank…) can post to its own asset
/// account. A change is effective-dated by wall-clock time: documents
/// recorded (`documents.recorded_at`) at or after the change use the new
/// account, every older document keeps the account it was posted with -
/// in the live posting, in the derived ledger, the backfill and the repair
/// tool alike, so persisted and derived books keep zero drift. Closed
/// periods are untouched (no existing entry is rewritten). Documents
/// without `recorded_at` (before v49) always use the legacy rule.
class PaymentAccountService {
  PaymentAccountService._();

  static const String _history = 'payment_method_account_history';

  static Future<bool> _hasHistory(DatabaseExecutor db) async =>
      (await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
        [_history],
      )).isNotEmpty;

  static Future<Account> _account(DatabaseExecutor db, String code) async {
    final sys = Accounts.all.where((a) => a.code == code).firstOrNull;
    if (sys != null) return sys;
    final rows = await db.query(
      'accounts',
      where: 'code = ?',
      whereArgs: [code],
      limit: 1,
    );
    final row = rows.isEmpty ? null : ChartAccount.fromRow(rows.first);
    if (row == null) throw StateError('Unknown account $code');
    return row.account;
  }

  /// S3-R1 (P1-1): [_account] that never throws: an unknown code (account
  /// removed by older data) falls back to the method's legacy account with
  /// a logged warning, so reports and posting keep working.
  static Future<Account> _accountOrLegacy(
    DatabaseExecutor db,
    String code,
    String? method,
  ) async {
    try {
      return await _account(db, code);
    } on StateError catch (e) {
      debugPrint(
        '[Waraqatak] payment method $method mapped to unknown account '
        '$code ($e); using the legacy account',
      );
      return Accounts.forPaymentMethod(method);
    }
  }

  /// Whole mapping history (for the derived ledger), ordered by
  /// effective time then id.
  static Future<PaymentAccountMap> loadMap(DatabaseExecutor db) async {
    if (!await _hasHistory(db)) return const PaymentAccountMap.empty();
    final rows = await db.query(_history, orderBy: 'effective_at ASC, id ASC');
    if (rows.isEmpty) return const PaymentAccountMap.empty();
    final cache = <String, Account>{};
    final out = <PaymentAccountChange>[];
    for (final r in rows) {
      final code = r['account_code'] as String;
      final method = r['method_key'] as String;
      final acct = cache['$method|$code'] ??= await _accountOrLegacy(
        db,
        code,
        method,
      );
      out.add(
        PaymentAccountChange(
          r['method_key'] as String,
          acct,
          r['effective_at'] as String,
        ),
      );
    }
    return PaymentAccountMap(out);
  }

  /// `recorded_at` per document id (non-null only).
  static Future<Map<int, String>> loadRecordedAt(DatabaseExecutor db) async {
    final cols = await db.rawQuery('PRAGMA table_info(documents)');
    if (!cols.any((c) => c['name'] == 'recorded_at')) return const {};
    final rows = await db.rawQuery(
      'SELECT id, recorded_at FROM documents WHERE recorded_at IS NOT NULL',
    );
    return {
      for (final r in rows)
        (r['id'] as num).toInt(): r['recorded_at'] as String,
    };
  }

  /// Money account for [method] on the stored document [documentId] (its
  /// `recorded_at`); null = legacy rule. Same rule as [loadMap] +
  /// [PaymentAccountMap.resolve].
  static Future<Account?> resolveForDocument(
    DatabaseExecutor db,
    String? method,
    int? documentId,
  ) async {
    if (method == null || documentId == null) return null;
    if (!await _hasHistory(db)) return null;
    final at = await db.rawQuery(
      'SELECT recorded_at FROM documents WHERE id = ?',
      [documentId],
    );
    final stamp = at.isEmpty ? null : at.first['recorded_at'] as String?;
    if (stamp == null) return null;
    final rows = await db.rawQuery(
      'SELECT account_code FROM $_history '
      'WHERE method_key = ? AND effective_at <= ? '
      'ORDER BY effective_at DESC, id DESC LIMIT 1',
      [method, stamp],
    );
    if (rows.isEmpty) return null;
    return _accountOrLegacy(db, rows.first['account_code'] as String, method);
  }

  /// Accounts a method may post to: active asset accounts except the
  /// receivable / inventory / input-VAT control accounts.
  static bool isEligible(ChartAccount a) =>
      a.type == AccountType.asset &&
      a.isActive &&
      a.code != Accounts.receivables.code &&
      a.code != Accounts.inventory.code &&
      a.code != Accounts.vatInput.code;

  /// Maps [methodKey] to [accountCode] from now on (future documents only).
  /// Requires `accounts.manage`; audited. No-op when unchanged.
  static Future<void> setAccount(String methodKey, String accountCode) async {
    AccessGuard.require(PermissionRegistry.accountsManage);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      await DatabaseHelper.ensurePaymentMethodAccounts(txn);
      final pm = await txn.query(
        'payment_methods',
        where: 'key = ?',
        whereArgs: [methodKey],
        limit: 1,
      );
      if (pm.isEmpty) {
        throw const ChartOfAccountsException(ChartOfAccountsException.notFound);
      }
      final rows = await txn.query(
        'accounts',
        where: 'code = ?',
        whereArgs: [accountCode],
        limit: 1,
      );
      final acct = rows.isEmpty ? null : ChartAccount.fromRow(rows.first);
      if (acct == null) {
        throw const ChartOfAccountsException(ChartOfAccountsException.notFound);
      }
      if (!isEligible(acct)) {
        throw const ChartOfAccountsException(
          ChartOfAccountsException.notMoneyAccount,
        );
      }
      final current =
          pm.first['account_code'] as String? ??
          Accounts.defaultCodeForMethod(methodKey);
      if (current == accountCode) return;
      final now =
          (await txn.rawQuery(
                'SELECT ${DatabaseHelper.recordedAtNowSql} AS t',
              )).first['t']
              as String;
      await txn.insert(_history, {
        'method_key': methodKey,
        'account_code': accountCode,
        'effective_at': now,
        'changed_by': AccessContext.currentUserId,
      });
      await txn.update(
        'payment_methods',
        {'account_code': accountCode},
        where: 'key = ?',
        whereArgs: [methodKey],
      );
      await AuditService.instance.logEvent(
        txn,
        'payment_method_account_changed',
        entityType: 'payment_method',
        entityId: (pm.first['id'] as num?)?.toInt(),
        details:
            'method=$methodKey from=$current to=$accountCode '
            'effective_at=$now',
      );
    });
  }
}
