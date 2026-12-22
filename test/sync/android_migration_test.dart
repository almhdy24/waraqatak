// The v67 sync migration on Android, through the real open path
// (`DatabaseHelper.database`): every user gets it with the update, even with
// sync never turned on. Upgrade paths from the oldest historical schema we
// keep (v24), a middle one (v28) and v66; the pre-migration file copy and
// its cleanup; interruption; idempotency; trigger overhead on writes.
// Timings are printed and written to build/sync-reports/.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/sync/sync_migration_safety.dart';
import 'package:warqatek/sync/sync_schema.dart';

import 'support/fixture.dart';
import 'support/sync_harness.dart' show initSyncTests;

final h = DatabaseHelper.instance;
const dbName = 'warqatek_free.db';

void report(String name, String text) {
  final d = Directory('build/sync-reports')..createSync(recursive: true);
  File(p.join(d.path, name)).writeAsStringSync('$text\n', mode: FileMode.append);
  // ignore: avoid_print
  print('[report] $text');
}

/// Loads a historical schema dump (test/database/fixtures) into [path].
Future<void> installHistorical(String path, int version) async {
  final db = await databaseFactoryFfi.openDatabase(path, options: OpenDatabaseOptions(singleInstance: false));
  try {
    final sql = File('test/database/fixtures/v0$version.sql').readAsStringSync();
    for (final s in sql.substring(sql.indexOf('\n') + 1).split(';\n')) {
      if (s.trim().isNotEmpty) await db.execute(s);
    }
    await db.execute("INSERT INTO contacts(id,name) VALUES(71,'قديم')");
    await db.execute(
      "INSERT INTO products(id,name,barcode,stock_quantity,average_cost) VALUES(72,'legacy','OLD-72',3,4)",
    );
    await db.execute(
      "INSERT INTO documents(id,type,document_number,date,total,paid,remaining) "
      "VALUES(73,'invoice','INV-00073','2025-02-01',100,40,60)",
    );
    expect(await db.getVersion(), version);
  } finally {
    await db.close();
  }
}

Future<int> userVersion(String path) async {
  final db = await databaseFactoryFfi.openDatabase(path, options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
  try {
    return (await db.rawQuery('PRAGMA user_version')).first.values.first as int;
  } finally {
    await db.close();
  }
}

/// Opens [dir]/warqatek_free.db exactly like the app does.
Future<Database> openLikeTheApp(Directory dir) async {
  await h.closeDatabase();
  await databaseFactory.setDatabasesPath(dir.path);
  return h.database;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initSyncTests);

  tearDown(() async {
    await h.closeDatabase();
  });

  for (final version in [24, 28]) {
    test('upgrade v$version -> 67 through the app open path keeps every row', () async {
      final dir = Directory.systemTemp.createTempSync('mig-v$version-');
      final path = p.join(dir.path, dbName);
      await installHistorical(path, version);
      final sw = Stopwatch()..start();
      final db = await openLikeTheApp(dir);
      report('migration_timings.txt', 'v$version -> 67 (small historical fixture): ${sw.elapsedMilliseconds} ms');
      expect(await db.getVersion(), 67);
      expect((await db.rawQuery('PRAGMA integrity_check')).single.values.single, 'ok');
      expect((await db.rawQuery('SELECT name FROM contacts WHERE id=71')).single['name'], 'قديم');
      final prod = (await db.rawQuery('SELECT barcode, stock_quantity, average_cost FROM products WHERE id=72')).single;
      expect(prod.values.toList(), ['OLD-72', 3, 4]);
      final doc = (await db.rawQuery('SELECT document_number, total FROM documents WHERE id=73')).single;
      expect(doc.values.toList(), ['INV-00073', 100]);
      expect(await SyncSchema.isInstalled(db), isTrue);
      // The plain copy of the old file exists and is the old version.
      final copy = SyncMigrationSafety.copyPath(path);
      expect(File(copy).existsSync(), isTrue);
      expect(await userVersion(copy), version);
      expect(File(SyncMigrationSafety.okPath(path)).existsSync(), isTrue);
      // Nothing was marked as a change by the migration itself.
      expect(await db.rawQuery('SELECT * FROM sync_dirty'), isEmpty);
    }, timeout: const Timeout(Duration(minutes: 5)));
  }

  test('upgrade v66 -> 67 on a real-shaped fixture: content unchanged, copy kept 14 days', () async {
    final dir = Directory.systemTemp.createTempSync('mig-v66-');
    final path = p.join(dir.path, dbName);
    final f = await buildV66Fixture(path);
    await DatabaseHelper.runPostOpenMigrations(f);
    final before = await contentFingerprint(f);
    await f.close();
    final sw = Stopwatch()..start();
    final db = await openLikeTheApp(dir);
    report('migration_timings.txt', 'v66 -> 67 (2,500 invoices): ${sw.elapsedMilliseconds} ms');
    expect(await db.getVersion(), 67);
    expect(await contentFingerprint(db), before);
    final copy = SyncMigrationSafety.copyPath(path);
    expect(await userVersion(copy), 66);
    // Kept during the grace period, deleted after it.
    final now = DateTime.now();
    await SyncMigrationSafety.afterOpen(path, now: now.add(const Duration(days: 13)));
    expect(File(copy).existsSync(), isTrue);
    await SyncMigrationSafety.afterOpen(path, now: now.add(const Duration(days: 15)));
    expect(File(copy).existsSync(), isFalse);
    expect(File(SyncMigrationSafety.okPath(path)).existsSync(), isFalse);
    // A later start does not copy again (already v67).
    await h.closeDatabase();
    await openLikeTheApp(dir);
    expect(File(copy).existsSync(), isFalse);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('fresh install: no copy, same sync objects', () async {
    final dir = Directory.systemTemp.createTempSync('mig-fresh-');
    final db = await openLikeTheApp(dir);
    expect(await db.getVersion(), 67);
    expect(await SyncSchema.isInstalled(db), isTrue);
    expect(File(SyncMigrationSafety.copyPath(p.join(dir.path, dbName))).existsSync(), isFalse);
  });

  test('an interrupted upgrade rolls back completely and succeeds next start', () async {
    final dir = Directory.systemTemp.createTempSync('mig-crash-');
    final path = p.join(dir.path, dbName);
    final f = await buildV66Fixture(path, size: const FixtureSize(invoices: 300, contacts: 30, products: 40));
    await DatabaseHelper.runPostOpenMigrations(f);
    final before = await contentFingerprint(f);
    await f.close();
    // The app is killed in the middle of onUpgrade (sqflite runs it in one
    // transaction): simulated by failing right after the sync steps.
    await expectLater(
      databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 67,
          singleInstance: false,
          onConfigure: (d) => d.execute('PRAGMA foreign_keys = ON'),
          onUpgrade: (d, o, n) async {
            await h.upgradeTablesForTest(d, o, n);
            throw StateError('killed');
          },
        ),
      ),
      throwsA(anything),
    );
    expect(await userVersion(path), 66);
    final raw = await databaseFactoryFfi.openDatabase(path, options: OpenDatabaseOptions(singleInstance: false));
    expect(await SyncSchema.isInstalled(raw), isFalse);
    expect((await raw.rawQuery("SELECT COUNT(*) AS n FROM pragma_table_info('documents') WHERE name = 'sync_id'")).first['n'], 0);
    await raw.close();
    final db = await openLikeTheApp(dir);
    expect(await db.getVersion(), 67);
    expect(await contentFingerprint(db), before);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('idempotent: running the migration again changes nothing', () async {
    final dir = Directory.systemTemp.createTempSync('mig-again-');
    final path = p.join(dir.path, dbName);
    final f = await buildV66Fixture(path, size: const FixtureSize(invoices: 200, contacts: 20, products: 30));
    await f.close();
    final db = await openLikeTheApp(dir);
    final ids = await db.rawQuery('SELECT id, sync_id FROM documents ORDER BY id');
    final triggers = await db.rawQuery("SELECT name, sql FROM sqlite_master WHERE type='trigger' ORDER BY name");
    await db.transaction((t) => SyncSchema.migrate(t));
    await db.transaction((t) => SyncSchema.migrate(t));
    expect(await db.rawQuery('SELECT id, sync_id FROM documents ORDER BY id'), ids);
    expect(await db.rawQuery("SELECT name, sql FROM sqlite_master WHERE type='trigger' ORDER BY name"), triggers);
    expect(await db.rawQuery('SELECT * FROM sync_dirty'), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('trigger overhead on normal writes (sync off) is small', () async {
    Future<int> workload(Database db) async {
      final sw = Stopwatch()..start();
      for (var round = 0; round < 10; round++) {
        await db.transaction((t) async {
          for (var i = 0; i < 300; i++) {
            final pid = await t.insert('products', {'name': 'P$round-$i', 'sale_price': 1.5 * i});
            await t.update('products', {'sale_price': 2.5 * i}, where: 'id = ?', whereArgs: [pid]);
            await t.insert('contacts', {'name': 'C$round-$i'});
          }
        });
      }
      return sw.elapsedMicroseconds;
    }

    final dir = Directory.systemTemp.createTempSync('mig-trig-');
    final f = await buildV66Fixture(p.join(dir.path, dbName), size: const FixtureSize(invoices: 500));
    await f.close();
    final withTriggers = await openLikeTheApp(dir);
    // Warm-up, then measure with the sync triggers installed.
    await workload(withTriggers);
    final on = await workload(withTriggers);
    await withTriggers.delete('sync_dirty');
    // Same database without the sync triggers.
    final names = [
      for (final r in await withTriggers.rawQuery("SELECT name FROM sqlite_master WHERE type='trigger' AND name LIKE 'trg_sync_%'"))
        r['name'] as String,
    ];
    for (final n in names) {
      await withTriggers.execute('DROP TRIGGER $n');
    }
    await workload(withTriggers);
    final off = await workload(withTriggers);
    final ratio = on / off;
    report(
      'trigger_overhead.txt',
      '3000 product inserts + 3000 updates + 3000 contact inserts: '
          'with sync triggers ${(on / 1000).round()} ms, without ${(off / 1000).round()} ms, '
          'ratio ${ratio.toStringAsFixed(2)} (${(on / 9000).toStringAsFixed(1)} us per write vs ${(off / 9000).toStringAsFixed(1)} us)',
    );
    // One small INSERT OR REPLACE per write; generous bound for noisy CI.
    expect(ratio, lessThan(3.0));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('the migration is exactly the contract SQL', () {
    final rendered = const SyncMigration(waraqatakSchemaV1).render();
    expect(File('test/sync/conformance/migration_v1.sql').readAsStringSync(), rendered);
  });
}
