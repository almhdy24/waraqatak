// Start-up upgrade UX and safety (ANDROID_SYNC_NOTES.md "Start-up upgrade"):
// the Arabic progress screen while an upgrade is pending and never
// otherwise, a slow upgrade stays visibly alive, a killed upgrade resumes
// at the next start, low free space skips the safety copy without blocking,
// a failed upgrade leaves the file untouched and shows retry/share instead
// of crashing, and the safety copy never reaches Android backups.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/localization/sync_strings.dart';
import 'package:warqatek/startup/startup_migration.dart';
import 'package:warqatek/sync/sync_diag_events.dart';
import 'package:warqatek/sync/sync_migration_safety.dart';

import 'support/fixture.dart';
import 'support/sync_harness.dart' show initSyncTests;

final h = DatabaseHelper.instance;
final l = AppLocalizations('ar');
const dbName = 'warqatek_free.db';
const small = FixtureSize(invoices: 150, contacts: 20, products: 30, purchases: 10, adjustments: 10, priceChanges: 20);

Future<void> fileAtVersion(String path, int v) async {
  final db = await databaseFactoryFfi.openDatabase(path, options: OpenDatabaseOptions(singleInstance: false));
  await db.execute('CREATE TABLE IF NOT EXISTS t(x)');
  await db.setVersion(v);
  await db.close();
}

Future<int> userVersion(String path) async {
  final db = await databaseFactoryFfi.openDatabase(path, options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
  try {
    return (await db.rawQuery('PRAGMA user_version')).first.values.first as int;
  } finally {
    await db.close();
  }
}

Future<Map<String, String>> fingerprintOf(String path) async {
  final db = await databaseFactoryFfi.openDatabase(path, options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
  try {
    return await contentFingerprint(db);
  } finally {
    await db.close();
  }
}

/// A v66 file shaped like a real shop. Returns its content fingerprint.
Future<Map<String, String>> v66(String path) async {
  final f = await buildV66Fixture(path, size: small);
  await DatabaseHelper.runPostOpenMigrations(f);
  final before = await contentFingerprint(f);
  await f.close();
  return before;
}

/// The app's real open path on [dir].
Future<Object?> openLikeTheApp(Directory dir) async {
  await h.closeDatabase();
  await databaseFactory.setDatabasesPath(dir.path);
  return h.database;
}

/// The upgrade transaction is aborted after the sync steps ran (an
/// interruption or a failure inside onUpgrade).
Future<void> abortedUpgrade(String path, Object error) async {
  await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: DatabaseHelper.dbVersion,
      singleInstance: false,
      onConfigure: (d) => d.execute('PRAGMA foreign_keys = ON'),
      onUpgrade: (d, o, n) async {
        await h.upgradeTablesForTest(d, o, n);
        throw error;
      },
    ),
  );
}

Future<List<String>> eventCodes() async => [for (final e in await DiagEvents.all()) '${e['code']}'];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initSyncTests);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SyncMigrationSafety.progress.value = const UpgradeProgress(UpgradeStage.idle);
  });

  tearDown(() async {
    await h.closeDatabase();
    StartupMigration.openDatabase = () => DatabaseHelper.instance.database;
    StartupMigration.runner = runApp;
    SyncMigrationSafety.freeBytes = (_) async => null;
  });

  test('the Arabic title is the agreed wording', () {
    expect(l.upgradeTitle, 'جاري تحديث بياناتك… لا تغلق التطبيق');
  });

  testWidgets('pending upgrade: progress screen at once, alive while slow, gone when done', (tester) async {
    final dir = Directory.systemTemp.createTempSync('start-pending-');
    final path = p.join(dir.path, dbName);
    await tester.runAsync(() => fileAtVersion(path, 66));
    Widget? shown;
    var runs = 0;
    final gate = Completer<Object?>();
    var opens = 0;
    StartupMigration.databasePath = () async => path;
    StartupMigration.runner = (w) {
      runs++;
      shown = w;
    };
    StartupMigration.openDatabase = () {
      opens++;
      return gate.future;
    };
    late Future<void> done;
    await tester.runAsync(() async {
      done = StartupMigration.ensureDatabase(language: 'ar');
      for (var i = 0; i < 100 && shown == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    // Shown before the (slow) open finished.
    expect(shown, isNotNull);
    expect(opens, 1);
    await tester.pumpWidget(shown!);
    expect(find.text(l.upgradeTitle), findsOneWidget);
    expect(tester.widget<PopScope>(find.byType(PopScope)).canPop, isFalse);

    // Copy stage: real, determinate progress.
    SyncMigrationSafety.progress.value = const UpgradeProgress(UpgradeStage.copying, 0.5);
    await tester.pump();
    expect(tester.widget<LinearProgressIndicator>(find.byKey(const ValueKey('upgrade_progress'))).value, 0.5);
    expect(find.text(l.upgradeCopying(50)), findsOneWidget);

    // Upgrade stage: animated bar and a seconds counter that keeps moving.
    SyncMigrationSafety.progress.value = const UpgradeProgress(UpgradeStage.upgrading);
    await tester.pump(const Duration(seconds: 3));
    expect(tester.widget<LinearProgressIndicator>(find.byKey(const ValueKey('upgrade_progress'))).value, isNull);
    expect(find.text(l.upgradeWorking(3)), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text(l.upgradeWorking(5)), findsOneWidget);

    gate.complete(null);
    await tester.runAsync(() => done);
    expect(runs, 1);
    expect(SyncMigrationSafety.progress.value.stage, UpgradeStage.done);
    expect(await tester.runAsync(eventCodes), contains('db_upgrade_done'));
    await tester.pumpWidget(const SizedBox());
  });

  test('no upgrade pending (current file or fresh install): no extra screen', () async {
    final dir = Directory.systemTemp.createTempSync('start-none-');
    final path = p.join(dir.path, dbName);
    var runs = 0;
    var opens = 0;
    StartupMigration.databasePath = () async => path;
    StartupMigration.runner = (_) => runs++;
    StartupMigration.openDatabase = () async {
      opens++;
      return null;
    };
    // Fresh install: no file yet.
    await StartupMigration.ensureDatabase(language: 'ar');
    // Already on the current version.
    await fileAtVersion(path, DatabaseHelper.dbVersion);
    await StartupMigration.ensureDatabase(language: 'ar');
    expect(runs, 0);
    expect(opens, 2);
    expect(await eventCodes(), isNot(contains('db_upgrade_done')));
  });

  test('killed during the upgrade: file unchanged, next start shows the screen again and finishes', () async {
    final dir = Directory.systemTemp.createTempSync('start-killed-');
    final path = p.join(dir.path, dbName);
    final before = await v66(path);
    var runs = 0;
    StartupMigration.databasePath = () async => path;
    StartupMigration.runner = (_) => runs++;

    // Start 1: the process dies inside the upgrade transaction (it never
    // commits) while the screen is up. The open never returns.
    final attempted = Completer<void>();
    StartupMigration.openDatabase = () async {
      try {
        await abortedUpgrade(path, StateError('process killed'));
      } on Object {
        // the process is gone
      }
      attempted.complete();
      return Completer<Object?>().future;
    };
    unawaited(StartupMigration.ensureDatabase(language: 'ar'));
    await attempted.future;
    expect(runs, 1);
    expect(await userVersion(path), 66);
    expect(await fingerprintOf(path), before);

    // Start 2: still pending, so the screen shows again; the real open path
    // runs the upgrade to the end.
    StartupMigration.openDatabase = () => openLikeTheApp(dir);
    await StartupMigration.ensureDatabase(language: 'ar');
    expect(runs, 2);
    expect(await userVersion(path), DatabaseHelper.dbVersion);
    await h.closeDatabase();
    expect(await fingerprintOf(path), before);
    expect(await userVersion(SyncMigrationSafety.copyPath(path)), 66);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('unreadable version (hot journal after a kill, damaged header) counts as pending', () async {
    final dir = Directory.systemTemp.createTempSync('start-unreadable-');
    final path = p.join(dir.path, dbName);
    expect(await SyncMigrationSafety.upgradePending(path), isFalse);
    File(path).writeAsBytesSync(List<int>.generate(8192, (i) => (i * 31) & 0xff));
    expect(await SyncMigrationSafety.upgradePending(path), isTrue);
    await fileAtVersion(p.join(dir.path, 'ok.db'), DatabaseHelper.dbVersion);
    expect(await SyncMigrationSafety.upgradePending(p.join(dir.path, 'ok.db')), isFalse);
    await fileAtVersion(p.join(dir.path, 'old.db'), 66);
    expect(await SyncMigrationSafety.upgradePending(p.join(dir.path, 'old.db')), isTrue);
  });

  test('low free space: no safety copy, upgrade still runs, event recorded', () async {
    final dir = Directory.systemTemp.createTempSync('start-lowspace-');
    final path = p.join(dir.path, dbName);
    final before = await v66(path);
    final size = File(path).lengthSync();
    // Less than the file plus the margin.
    SyncMigrationSafety.freeBytes = (_) async => size + SyncMigrationSafety.margin(size) - 1;
    StartupMigration.databasePath = () async => path;
    StartupMigration.runner = (_) {};
    StartupMigration.openDatabase = () => openLikeTheApp(dir);
    await StartupMigration.ensureDatabase(language: 'ar');
    expect(await userVersion(path), DatabaseHelper.dbVersion);
    expect(File(SyncMigrationSafety.copyPath(path)).existsSync(), isFalse);
    expect(File('${SyncMigrationSafety.copyPath(path)}.tmp').existsSync(), isFalse);
    await h.closeDatabase();
    expect(await fingerprintOf(path), before);
    final events = await DiagEvents.all();
    final skip = events.singleWhere((e) => e['code'] == 'premigration_copy_skipped_low_space');
    expect(skip['db_mib'], size >> 20);
    expect(skip['free_mib'], isA<int>());
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('enough free space: the copy is taken (margin respected)', () async {
    final dir = Directory.systemTemp.createTempSync('start-space-');
    final path = p.join(dir.path, dbName);
    await v66(path);
    final size = File(path).lengthSync();
    SyncMigrationSafety.freeBytes = (_) async => size + SyncMigrationSafety.margin(size);
    expect(await SyncMigrationSafety.beforeOpen(path), isTrue);
    expect(await userVersion(SyncMigrationSafety.copyPath(path)), 66);
    expect(SyncMigrationSafety.margin(1000), 64 << 20);
    expect(SyncMigrationSafety.margin(400 << 20), 200 << 20);
  });

  testWidgets('failure: file untouched, plain Arabic failure screen, retry works, no crash loop', (tester) async {
    final dir = Directory.systemTemp.createTempSync('start-fail-');
    final path = p.join(dir.path, dbName);
    final before = (await tester.runAsync(() => v66(path)))!;
    Widget? shown;
    var runs = 0;
    var attempt = 0;
    StartupMigration.databasePath = () async => path;
    StartupMigration.runner = (w) {
      runs++;
      shown = w;
    };
    StartupMigration.openDatabase = () async {
      attempt++;
      if (attempt <= 2) {
        await abortedUpgrade(path, StateError('disk I/O error'));
        return null;
      }
      return openLikeTheApp(dir);
    };
    var finished = false;
    late Future<void> done;
    Future<void> settle() => tester.runAsync(() async {
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    });
    await tester.runAsync(() async {
      done = StartupMigration.ensureDatabase(language: 'ar').then((_) => finished = true);
    });
    await settle();
    await tester.pumpWidget(shown!);
    await settle();
    await tester.pump();
    expect(find.byKey(const ValueKey('upgrade_failed')), findsOneWidget);
    expect(find.text(l.upgradeFailedTitle), findsOneWidget);
    expect(find.text(l.upgradeFailedNote), findsOneWidget);
    expect(find.byKey(const ValueKey('upgrade_share')), findsOneWidget);
    expect(finished, isFalse);
    // Rolled back: version and every row as before.
    expect(await tester.runAsync(() => userVersion(path)), 66);
    expect(await tester.runAsync(() => fingerprintOf(path)), before);

    // Retry fails again: same screen, no new app, no loop.
    await tester.tap(find.byKey(const ValueKey('upgrade_retry')));
    await settle();
    await tester.pump();
    expect(attempt, 2);
    expect(find.byKey(const ValueKey('upgrade_failed')), findsOneWidget);

    // Retry succeeds.
    await tester.tap(find.byKey(const ValueKey('upgrade_retry')));
    await tester.runAsync(() => done);
    expect(finished, isTrue);
    expect(attempt, 3);
    expect(runs, 1);
    expect(await tester.runAsync(() => userVersion(path)), DatabaseHelper.dbVersion);
    final codes = (await tester.runAsync(eventCodes))!;
    expect(codes.where((c) => c == 'db_open_failed').length, 2);
    expect(codes, contains('db_error_stateerror'));
    await tester.runAsync(h.closeDatabase);
    expect(await tester.runAsync(() => fingerprintOf(path)), before);
    await tester.pumpWidget(const SizedBox());
  });

  test('failure before any upgrade (not pending): failure screen instead of a crash', () async {
    final dir = Directory.systemTemp.createTempSync('start-fail-current-');
    final path = p.join(dir.path, dbName);
    final widgets = <Widget>[];
    StartupMigration.databasePath = () async => path;
    StartupMigration.runner = widgets.add;
    var attempt = 0;
    StartupMigration.openDatabase = () async {
      if (++attempt == 1) throw const FileSystemException('locked');
      return null;
    };
    final done = StartupMigration.ensureDatabase(language: 'ar');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(widgets, hasLength(1));
    final state = (widgets.single as StartupMigrationApp).state;
    expect(state.phase, StartupPhase.failed);
    state.retry();
    await done;
    expect(state.phase, StartupPhase.done);
    expect(widgets, hasLength(1));
  });

  test('copies never pile up: other versions removed, current one kept for 14 days', () async {
    final dir = Directory.systemTemp.createTempSync('start-cleanup-');
    final path = p.join(dir.path, dbName);
    await fileAtVersion(path, DatabaseHelper.dbVersion);
    for (final old in ['$path.pre-v60', '$path.pre-v60.ok', '$path.pre-v61-journal', '$path.pre-v62.tmp']) {
      File(old).writeAsStringSync('old');
    }
    final copy = SyncMigrationSafety.copyPath(path);
    File(copy).writeAsStringSync('copy');
    File('$copy.tmp').writeAsStringSync('half');
    final now = DateTime.utc(2026, 12, 1);
    await SyncMigrationSafety.afterOpen(path, now: now);
    final left = dir.listSync().map((e) => p.basename(e.path)).toSet();
    expect(left, {dbName, p.basename(copy), '${p.basename(copy)}.ok', '${p.basename(copy)}.tmp'});
    await SyncMigrationSafety.afterOpen(path, now: now.add(const Duration(days: 15)));
    expect(dir.listSync().map((e) => p.basename(e.path)).toSet(), {dbName});
  });

  test('the safety copy and its sidecars are excluded from Android backup and device transfer', () {
    final names = [
      for (final ext in ['', '.ok', '.tmp', '-journal', '-wal', '-shm'])
        '${p.basename(SyncMigrationSafety.copyPath(dbName))}$ext',
    ];
    expect(StartupMigration.fileName, dbName);
    final backup = File('android/app/src/main/res/xml/backup_rules.xml').readAsStringSync();
    final extraction = File('android/app/src/main/res/xml/data_extraction_rules.xml').readAsStringSync();
    for (final n in names) {
      final rule = '<exclude domain="database" path="$n"/>';
      expect(backup, contains(rule));
      expect(RegExp(RegExp.escape(rule)).allMatches(extraction).length, 2, reason: n);
    }
    expect(extraction.indexOf('<cloud-backup>'), lessThan(extraction.indexOf('<device-transfer>')));
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    // Cloud backup is off; on Android 12+ device transfer still runs, so
    // the device-transfer exclusions above are what keeps the copy local.
    expect(manifest, contains('android:allowBackup="false"'));
    expect(manifest, contains('android:fullBackupContent="@xml/backup_rules"'));
    expect(manifest, contains('android:dataExtractionRules="@xml/data_extraction_rules"'));
  });
}
