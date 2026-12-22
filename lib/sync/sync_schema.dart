import 'package:sqflite/sqflite.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';

/// The additive sync migration (contract 2.3), run as dbVersion 67.
///
/// The statements come from the vendored package ([SyncMigration]), which
/// also renders `conformance/migration_v1.sql`; the conformance test checks
/// both are identical. Nothing here changes app behaviour while sync is off:
/// the triggers only write `sync_dirty`, a table no app code reads.
abstract final class SyncSchema {
  static const int dbVersion = 67;
  static const SyncMigration migration = SyncMigration(waraqatakSchemaV1);

  /// Separator between the parts of a multi-column natural key (contract
  /// 2.1 names the key but not how parts join; see ANDROID_SYNC_NOTES.md).
  static const String keySeparator = '\u0000';

  static Future<bool> _hasTable(DatabaseExecutor db, String table) async =>
      (await db.rawQuery(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?",
        [table],
      )).isNotEmpty;

  static Future<bool> _hasColumn(
    DatabaseExecutor db,
    String table,
    String column,
  ) async => (await db.rawQuery(
    'PRAGMA table_info($table)',
  )).any((c) => c['name'] == column);

  /// `price_history` refuses every UPDATE (append-only trigger, S2-13).
  /// Giving a row its `sync_id` is not a change of history, so the trigger
  /// is lifted for exactly that statement and recreated with its original
  /// text in the same transaction.
  static Future<T> withHistoryIdsWritable<T>(
    DatabaseExecutor db,
    Future<T> Function() f,
  ) async {
    final rows = await db.rawQuery(
      "SELECT sql FROM sqlite_master WHERE type='trigger' "
      "AND name='trg_price_history_no_update'",
    );
    final sql = rows.isEmpty ? null : rows.first['sql'] as String?;
    if (sql != null) await db.execute('DROP TRIGGER trg_price_history_no_update');
    try {
      return await f();
    } finally {
      if (sql != null) await db.execute(sql);
    }
  }

  /// Whether the migration already ran on [db].
  static Future<bool> isInstalled(DatabaseExecutor db) =>
      _hasTable(db, 'sync_context');

  /// Runs the full migration. Idempotent: every statement is guarded.
  static Future<void> migrate(DatabaseExecutor db) async {
    for (final s in migration.bookkeepingTables) {
      await db.execute(s);
    }
    for (final s in migration.addColumns) {
      // `ALTER TABLE <t> ADD COLUMN sync_id TEXT`, only when missing.
      final table = s.split(' ')[2];
      if (await _hasColumn(db, table, 'sync_id')) continue;
      await db.execute(s);
    }
    for (final s in migration.syncIdIndexes) {
      await db.execute(s);
    }
    await backfill(db);
    for (final s in migration.triggers) {
      await db.execute(s);
    }
    await _cashShiftIndex(db);
    for (final s in migration.postOpenStatements) {
      await db.execute(s);
    }
  }

  /// Contract 2.3 (Prompt 2): two devices may each hold one open shift for
  /// the same user. With one device the rule is unchanged.
  static Future<void> _cashShiftIndex(DatabaseExecutor db) async {
    final rows = await db.rawQuery(
      "SELECT sql FROM sqlite_master WHERE type='index' "
      "AND name='idx_cash_shifts_one_open'",
    );
    final sql = rows.isEmpty ? '' : (rows.first['sql'] as String? ?? '');
    if (sql.contains('origin_device_id')) return;
    await db.execute('DROP INDEX IF EXISTS idx_cash_shifts_one_open');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_cash_shifts_one_open '
      'ON cash_shifts(opened_by, origin_device_id) WHERE closed_at IS NULL',
    );
  }

  /// On every open, after the app's own post-open steps.
  static Future<void> postOpen(DatabaseExecutor db) async {
    if (!await isInstalled(db)) return;
    for (final s in migration.postOpenStatements) {
      await db.execute(s);
    }
    // Android: `WHERE sync_id IS NULL` scans every synced table, which a
    // large shop would pay at every start. Only linked devices need it here;
    // founding runs the same backfill once, and the codec gives any row
    // still without an id one when it is first sealed (ANDROID_SYNC_NOTES).
    final linked = await db.rawQuery("SELECT 1 FROM sync_state WHERE key = 'group' LIMIT 1");
    if (linked.isEmpty) return;
    // Rows restored from a backup older than sync have no id yet (2.6).
    // Assigning one is bookkeeping, not a change: no dirty mark.
    await db.execute('UPDATE sync_context SET applying = 1 WHERE id = 1');
    try {
      await backfill(db);
    } finally {
      await db.execute('UPDATE sync_context SET applying = 0 WHERE id = 1');
    }
  }

  /// Natural ids for seeded rows, then random ids, then natural ids whose
  /// key contains a foreign key (they need the referenced row's id first).
  static Future<void> backfill(DatabaseExecutor db) async {
    Future<void> natural(String table, String where, String Function(Map<String, Object?>) key,
        {String columns = '*'}) async {
      if (!await _hasTable(db, table)) return;
      final rows = await db.rawQuery(
        'SELECT $columns FROM $table WHERE sync_id IS NULL AND $where ORDER BY id',
      );
      for (final r in rows) {
        // A duplicate natural key (never expected) keeps the first row on
        // the natural id and gives the others a random one.
        var id = SyncIds.natural(table, key(r));
        final taken = await db.rawQuery(
          'SELECT 1 FROM $table WHERE sync_id = ?',
          [id],
        );
        if (taken.isNotEmpty) id = SyncIds.random();
        await db.rawUpdate('UPDATE $table SET sync_id = ? WHERE id = ?', [
          id,
          r['id'],
        ]);
      }
    }

    // The single business row; any other row (never expected) is random.
    if (await _hasTable(db, 'businesses')) {
      final taken = await db.rawQuery(
        'SELECT 1 FROM businesses WHERE sync_id = ?',
        [SyncIds.natural('businesses', WellKnownRows.businessKey)],
      );
      if (taken.isEmpty) {
        await db.rawUpdate(
          'UPDATE businesses SET sync_id = ? WHERE id = '
          '(SELECT MIN(id) FROM businesses WHERE sync_id IS NULL)',
          [SyncIds.natural('businesses', WellKnownRows.businessKey)],
        );
      }
      await db.execute(
        'UPDATE businesses SET sync_id = lower(hex(randomblob(16))) '
        'WHERE sync_id IS NULL',
      );
    }
    await natural('payment_methods', 'key IS NOT NULL', (r) => '${r['key']}');
    await natural(
      'expense_categories',
      'code IS NOT NULL',
      (r) => '${r['code']}',
    );
    await natural('warehouses', 'id = 1', (_) => WellKnownRows.mainWarehouseKey);
    await natural(
      'budget_lines',
      '1 = 1',
      (r) => [r['year'], r['account_code'], r['month']].join(keySeparator),
    );
    for (final s in migration.randomBackfill) {
      final table = s.split(' ')[1];
      if (!await _hasTable(db, table)) continue;
      if (table == 'price_history') {
        final missing = await db.rawQuery(
          'SELECT 1 FROM price_history WHERE sync_id IS NULL LIMIT 1',
        );
        if (missing.isEmpty) continue;
        await withHistoryIdsWritable(db, () => db.execute(s));
      } else {
        await db.execute(s);
      }
    }
    await natural(
      'product_bundle_items',
      '1 = 1',
      (r) => [r['bundle_sync'], r['component_sync']].join(keySeparator),
      columns:
          'id, (SELECT sync_id FROM products WHERE id = bundle_product_id) AS bundle_sync, '
          '(SELECT sync_id FROM products WHERE id = component_product_id) AS component_sync',
    );
    await natural(
      'business_seal_configs',
      '1 = 1',
      (r) => [r['business_sync'], r['seal_type']].join(keySeparator),
      columns:
          'id, seal_type, (SELECT sync_id FROM businesses WHERE id = business_id) AS business_sync',
    );
  }
}
