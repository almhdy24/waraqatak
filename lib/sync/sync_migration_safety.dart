import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import 'sync_schema.dart';

/// A plain copy of the database file taken before the v67 sync migration
/// runs for the first time (every user gets the migration on update, even
/// with sync never turned on).
///
/// * Taken only when the file exists and its `user_version` is below 67,
///   before `openDatabase` starts the upgrade transaction. sqflite runs
///   `onUpgrade` in one transaction, so an interrupted upgrade rolls back
///   and is retried at the next start; the copy is the second net.
/// * A copy that already exists is kept (it is the older, untouched one).
/// * After the upgraded database opened successfully, the copy is kept for
///   [grace] and then deleted. Failure to copy never blocks startup.
abstract final class SyncMigrationSafety {
  static const Duration grace = Duration(days: 14);

  static String copyPath(String dbPath) => '$dbPath.pre-v${SyncSchema.dbVersion}';
  static String okPath(String dbPath) => '${copyPath(dbPath)}.ok';

  /// Before the database is opened for normal use.
  static Future<bool> beforeOpen(String dbPath, {DatabaseFactory? factory}) async {
    try {
      final file = File(dbPath);
      if (!await file.exists()) return false; // fresh install: nothing to keep
      final f = factory ?? databaseFactory;
      final ro = await f.openDatabase(dbPath, options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
      int version;
      try {
        version = (await ro.rawQuery('PRAGMA user_version')).first.values.first as int;
      } finally {
        await ro.close();
      }
      if (version <= 0 || version >= SyncSchema.dbVersion) return false;
      final copy = File(copyPath(dbPath));
      if (await copy.exists()) return false;
      await _copyTogether(dbPath, copy.path);
      return true;
    } catch (e) {
      debugPrint('[sync] pre-migration copy skipped: ${e.runtimeType}');
      return false;
    }
  }

  /// The main file and any journal/WAL sidecars, so the copy is consistent.
  static Future<void> _copyTogether(String from, String to) async {
    final tmp = '$to.tmp';
    await File(from).copy(tmp);
    for (final ext in const ['-journal', '-wal', '-shm']) {
      final side = File('$from$ext');
      if (await side.exists()) await side.copy('$to$ext');
    }
    await File(tmp).rename(to);
  }

  /// After the database opened (upgrade committed). Starts the grace
  /// period, and deletes the copy once it is over.
  static Future<void> afterOpen(String dbPath, {DateTime? now}) async {
    try {
      final copy = File(copyPath(dbPath));
      if (!await copy.exists()) return;
      final ok = File(okPath(dbPath));
      final t = (now ?? DateTime.now()).toUtc();
      if (!await ok.exists()) {
        await ok.writeAsString(t.toIso8601String(), flush: true);
        return;
      }
      final since = DateTime.tryParse((await ok.readAsString()).trim());
      if (since != null && t.difference(since) < grace) return;
      for (final p in [copy.path, '${copy.path}-journal', '${copy.path}-wal', '${copy.path}-shm', ok.path]) {
        final f = File(p);
        if (await f.exists()) await f.delete();
      }
    } catch (e) {
      debugPrint('[sync] pre-migration copy cleanup skipped: ${e.runtimeType}');
    }
  }
}
