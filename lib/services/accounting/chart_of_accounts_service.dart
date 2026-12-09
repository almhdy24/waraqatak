import 'package:sqflite/sqflite.dart';

import '../../database/database_helper.dart';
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
}
