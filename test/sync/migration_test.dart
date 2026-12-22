// dbVersion 67 (contract 2.3) on a generated, real-shaped database: safe,
// additive, idempotent, and without behaviour change while sync is off.
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/sync/sync_schema.dart';

import 'support/fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late Database db;
  late Map<String, String> before;
  late Duration took;
  const migration = SyncMigration(waraqatakSchemaV1);

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    dir = Directory.systemTemp.createTempSync('sync-migration-');
    db = await buildV66Fixture(p.join(dir.path, 'fixture.db'));
    // An existing install has already run the v66 post-open steps.
    await DatabaseHelper.runPostOpenMigrations(db);
    before = await contentFingerprint(db);
    final sw = Stopwatch()..start();
    await db.transaction((t) => DatabaseHelper.instance.upgradeTablesForTest(t, 66, 67));
    await DatabaseHelper.runPostOpenMigrations(db);
    took = sw.elapsed;
    // ignore: avoid_print
    print('v67 migration on the fixture took ${took.inMilliseconds} ms');
  });

  tearDownAll(() async {
    await db.close();
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // temp dir
    }
  });

  test('fixture is real-shaped', () async {
    final counts = {
      for (final t in ['documents', 'document_items', 'document_payments', 'stock_movements', 'price_history', 'products'])
        t: ((await db.rawQuery('SELECT COUNT(*) AS c FROM $t')).first['c'] as num).toInt(),
    };
    expect(counts['documents']!, greaterThan(2500));
    expect(counts['document_items']!, greaterThan(3000));
    expect(counts['document_payments']!, greaterThan(1000));
    expect(counts['stock_movements']!, greaterThan(4000));
    expect(counts['price_history']!, 600);
  });

  test('additive: no business row or value changed', () async {
    expect(await contentFingerprint(db), before);
    expect(took, lessThan(const Duration(minutes: 2)));
  });

  test('every bookkeeping table, column, index and trigger exists', () async {
    final names = {
      for (final r in await db.rawQuery("SELECT name FROM sqlite_master")) r['name'] as String,
    };
    for (final t in const [
      'sync_state', 'sync_context', 'sync_dirty', 'sync_rows', 'sync_unique',
      'sync_ops', 'sync_batches', 'sync_peers', 'sync_conflicts', 'sync_log',
    ]) {
      expect(names, contains(t));
    }
    for (final s in migration.syncIdIndexes) {
      expect(names, contains(s.split(' ')[6]));
    }
    final triggers = names.where((n) => n.startsWith('trg_sync_')).length;
    expect(triggers, migration.triggers.length);
    final idx = (await db.rawQuery(
      "SELECT sql FROM sqlite_master WHERE name = 'idx_cash_shifts_one_open'",
    )).single['sql'] as String;
    expect(idx, contains('opened_by, origin_device_id'));
  });

  test('backfill: natural ids for seeded rows, random ids elsewhere', () async {
    final cash = (await db.rawQuery("SELECT sync_id FROM payment_methods WHERE key = 'cash'")).single['sync_id'];
    expect(cash, SyncIds.natural('payment_methods', 'cash'));
    expect(cash, 'b2716a1e78b50b995172a55a0c7dd114');
    final main = (await db.rawQuery('SELECT sync_id FROM warehouses WHERE id = 1')).single['sync_id'];
    expect(main, SyncIds.natural('warehouses', WellKnownRows.mainWarehouseKey));
    final biz = (await db.rawQuery('SELECT sync_id FROM businesses')).single['sync_id'];
    expect(biz, SyncIds.natural('businesses', WellKnownRows.businessKey));
    for (final spec in waraqatakSchemaV1.tables.where((t) => t.hasSyncIdColumn)) {
      final missing = (await db.rawQuery(
        'SELECT COUNT(*) AS c FROM ${spec.table} WHERE sync_id IS NULL'
        '${spec.filter == null ? '' : ' AND ${spec.filter}'}',
      )).first['c'];
      expect(missing, 0, reason: spec.table);
    }
    // Document movements are derived per device: never given an id.
    final linked = (await db.rawQuery(
      'SELECT COUNT(*) AS c FROM stock_movements WHERE reference_document_id IS NOT NULL AND sync_id IS NOT NULL',
    )).first['c'];
    expect(linked, 0);
  });

  test('triggers mark writes, skip sync applies and unlisted rows', () async {
    await db.delete('sync_dirty');
    await db.update('products', {'name': 'Renamed'}, where: 'id = 2');
    await db.insert('stock_movements', {'product_id': 2, 'type': 'sale', 'quantity': -1, 'date': '2026-01-01', 'reference_document_id': 3});
    await db.insert('app_settings', {'key': 'printer_width', 'value': '80'});
    await db.insert('app_settings', {'key': 'require_open_shift', 'value': 'true'}, conflictAlgorithm: ConflictAlgorithm.replace);
    await db.update('document_items', {'description': 'Edited'}, where: 'document_id = 5');
    final marks = {
      for (final r in await db.rawQuery('SELECT tbl, pk FROM sync_dirty')) '${r['tbl']}:${r['pk']}',
    };
    expect(marks, containsAll(['products:2', 'app_settings:require_open_shift', 'documents:5']));
    expect(marks.where((m) => m.startsWith('stock_movements:')), isEmpty);
    expect(marks, isNot(contains('app_settings:printer_width')));
    await db.delete('sync_dirty');
    await db.execute('UPDATE sync_context SET applying = 1 WHERE id = 1');
    await db.update('products', {'name': 'Applied'}, where: 'id = 3');
    await db.execute('UPDATE sync_context SET applying = 0 WHERE id = 1');
    expect(await db.rawQuery('SELECT * FROM sync_dirty'), isEmpty);
  });

  test('a crash never leaves the apply flag set', () async {
    await db.execute('UPDATE sync_context SET applying = 1 WHERE id = 1');
    await SyncSchema.postOpen(db);
    expect((await db.rawQuery('SELECT applying FROM sync_context')).single['applying'], 0);
  });

  test('idempotent re-run keeps every id', () async {
    final ids = await db.rawQuery('SELECT id, sync_id FROM documents ORDER BY id');
    await db.transaction(SyncSchema.migrate);
    expect(await db.rawQuery('SELECT id, sync_id FROM documents ORDER BY id'), ids);
  });

  test('old backup rows without ids get one on the next open, unmarked', () async {
    await db.execute('UPDATE sync_context SET applying = 1 WHERE id = 1');
    await db.execute('UPDATE contacts SET sync_id = NULL WHERE id <= 10');
    await db.execute('UPDATE sync_context SET applying = 0 WHERE id = 1');
    await db.delete('sync_dirty');
    // Android: not linked, so no full-table scan at start (founding runs
    // the backfill once; ANDROID_SYNC_NOTES.md).
    await SyncSchema.postOpen(db);
    expect((await db.rawQuery('SELECT COUNT(*) AS c FROM contacts WHERE sync_id IS NULL')).first['c'], 10);
    // Linked: filled at open, unmarked, like Windows.
    await db.insert('sync_state', {'key': 'group', 'value': 'a' * 32});
    await SyncSchema.postOpen(db);
    expect((await db.rawQuery('SELECT COUNT(*) AS c FROM contacts WHERE sync_id IS NULL')).first['c'], 0);
    expect(await db.rawQuery('SELECT * FROM sync_dirty'), isEmpty);
    await db.delete('sync_state', where: "key = 'group'");
  });

  test('two devices may each hold one open shift; one device only one', () async {
    await db.insert('cash_shifts', {'opened_by': 'owner', 'opened_at': '2026-01-01', 'origin_device_id': 'phone-1'});
    await expectLater(
      db.insert('cash_shifts', {'opened_by': 'owner', 'opened_at': '2026-01-02', 'origin_device_id': 'phone-1'}),
      throwsA(isA<DatabaseException>()),
    );
  });

  test('fresh install creates the same sync objects as the upgrade', () async {
    final fresh = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 67,
        onConfigure: (d) => d.execute('PRAGMA foreign_keys = ON'),
        onCreate: (d, v) => DatabaseHelper.instance.createTablesForTest(d, v),
      ),
    );
    addTearDown(fresh.close);
    Future<Map<String, Object?>> objects(Database d) async => {
      for (final r in await d.rawQuery(
        "SELECT name, sql FROM sqlite_master WHERE name LIKE '%sync%' OR name = 'idx_cash_shifts_one_open'",
      ))
        r['name'] as String: r['sql'],
    };
    final a = await objects(fresh);
    final b = await objects(db);
    expect(a.keys.toSet(), b.keys.toSet());
    for (final k in a.keys) {
      expect(a[k], b[k], reason: k);
    }
  });

  test('sync off: numbering keeps the pre-sync form', () async {
    expect(DatabaseHelper.documentSeries, isNull);
    final next = await db.transaction((t) => DatabaseHelper.instance.getNextDocumentNumber(t, 'invoice'));
    expect(next, matches(RegExp(r'^INV-\d{5}$')));
    DatabaseHelper.documentSeries = 'KM';
    try {
      final s = await db.transaction((t) => DatabaseHelper.instance.getNextDocumentNumber(t, 'invoice'));
      expect(s, matches(RegExp(r'^INV-KM-\d{5}$')));
    } finally {
      DatabaseHelper.documentSeries = null;
    }
  });
}
