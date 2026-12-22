// Timing of the v67 migration on a large generated, anonymized shop
// (100,000 invoices plus purchases, lines, payments, movements and price
// history), through the app's real open path, and the cost the per-start
// sync steps add for unlinked and linked devices. Results are printed and
// written to build/sync-reports/migration_timings.txt (CI artifact).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/sync/sync_migration_safety.dart';
import 'package:warqatek/sync/sync_schema.dart';

import 'android_migration_test.dart' show openLikeTheApp, report;
import 'support/fixture.dart';
import 'support/sync_harness.dart' show initSyncTests;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initSyncTests);

  test('100,000 documents: v66 -> 67 through the app open path', () async {
    final dir = Directory.systemTemp.createTempSync('mig-large-');
    final path = p.join(dir.path, 'warqatek_free.db');
    final build = Stopwatch()..start();
    final f = await buildV66Fixture(
      path,
      size: const FixtureSize(
        contacts: 3000,
        products: 4000,
        invoices: 100000,
        purchases: 3000,
        adjustments: 5000,
        priceChanges: 5000,
      ),
    );
    await DatabaseHelper.runPostOpenMigrations(f);
    final docs = (await f.rawQuery('SELECT COUNT(*) AS n FROM documents')).first['n'] as int;
    final before = await contentFingerprint(f);
    await f.close();
    final bytes = File(path).lengthSync();
    report(
      'migration_timings.txt',
      'large fixture: $docs documents, ${(bytes / 1048576).toStringAsFixed(1)} MiB, built in ${build.elapsed.inSeconds} s',
    );
    expect(docs, greaterThanOrEqualTo(100000));

    final sw = Stopwatch()..start();
    final db = await openLikeTheApp(dir);
    final took = sw.elapsed;
    report('migration_timings.txt', 'v66 -> 67 on $docs documents (copy + upgrade + post-open): ${took.inMilliseconds} ms');
    expect(await db.getVersion(), 67);
    expect(await contentFingerprint(db), before);
    expect((await db.rawQuery("SELECT COUNT(*) AS n FROM documents WHERE sync_id IS NULL")).first['n'], 0);
    expect(File(SyncMigrationSafety.copyPath(path)).existsSync(), isTrue);
    expect(took, lessThan(const Duration(minutes: 5)));

    // Per-start cost of the sync steps after the update.
    final off = Stopwatch()..start();
    await SyncSchema.postOpen(db);
    final unlinked = off.elapsedMilliseconds;
    await db.insert('sync_state', {'key': 'group', 'value': 'a' * 32});
    final on = Stopwatch()..start();
    await SyncSchema.postOpen(db);
    final linked = on.elapsedMilliseconds;
    await db.delete('sync_state', where: "key = 'group'");
    report(
      'migration_timings.txt',
      'per-start sync step on $docs documents: unlinked $unlinked ms, linked $linked ms (backfill scan)',
    );
    expect(unlinked, lessThan(500));
  }, timeout: const Timeout(Duration(minutes: 25)));
}
