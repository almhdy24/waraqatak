import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'sync_diag_events.dart';
import 'sync_schema.dart';

/// Where the one-time upgrade is (start-up progress screen).
enum UpgradeStage { idle, copying, upgrading, done, failed }

@immutable
class UpgradeProgress {
  const UpgradeProgress(this.stage, [this.fraction]);
  final UpgradeStage stage;

  /// 0..1 while copying; null while upgrading (no per-row progress inside
  /// the single upgrade transaction).
  final double? fraction;
}

/// A plain copy of the database file taken before the v67 sync migration
/// runs for the first time (every user gets the migration on update, even
/// with sync never turned on).
///
/// * Taken only when the file exists and its `user_version` is below 67,
///   before `openDatabase` starts the upgrade transaction. sqflite runs
///   `onUpgrade` in one transaction, so an interrupted upgrade rolls back
///   and is retried at the next start; the copy is the second net.
/// * Skipped (never blocking start-up) when free space is below the file
///   size plus [margin]: the upgrade itself still runs, atomically.
/// * A copy that already exists is kept (it is the older, untouched one).
/// * Kept for [grace] after the upgraded database opened, then deleted.
///   Copies of any other version (`*.pre-v<N>`) are deleted too, so copies
///   never pile up across releases.
/// * It lives in the app's private databases folder: not in the app's
///   backup list (backups are `.waraq` files elsewhere) and excluded from
///   Android backup and device transfer (`res/xml/*backup*rules.xml`).
abstract final class SyncMigrationSafety {
  static const Duration grace = Duration(days: 14);
  static const String _suffix = '.pre-v';

  /// Progress for the start-up screen.
  static final ValueNotifier<UpgradeProgress> progress = ValueNotifier(const UpgradeProgress(UpgradeStage.idle));

  /// Free bytes on the volume holding a path; null when unknown. Tests
  /// replace it.
  static Future<int?> Function(String path) freeBytes = _platformFreeBytes;

  static const MethodChannel _ch = MethodChannel('com.elmahdi.waraqatak/sync_net');

  static Future<int?> _platformFreeBytes(String path) async {
    try {
      return await _ch.invokeMethod<int>('freeBytes', {'path': p.dirname(path)});
    } on Object {
      return null;
    }
  }

  /// Extra room asked for beyond the file size: the upgrade journal and the
  /// added columns need space too.
  static int margin(int size) => size ~/ 2 > 64 << 20 ? size ~/ 2 : 64 << 20;

  static String copyPath(String dbPath) => '$dbPath$_suffix${SyncSchema.dbVersion}';
  static String okPath(String dbPath) => '${copyPath(dbPath)}.ok';

  /// The `user_version` of the file, or null when there is no file.
  static Future<int?> fileVersion(String dbPath, {DatabaseFactory? factory}) async {
    if (!await File(dbPath).exists()) return null;
    final ro = await (factory ?? databaseFactory).openDatabase(
      dbPath,
      options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
    );
    try {
      return (await ro.rawQuery('PRAGMA user_version')).first.values.first as int;
    } finally {
      await ro.close();
    }
  }

  /// True when opening [dbPath] will run the upgrade to the current version.
  ///
  /// A file whose version cannot be read counts as pending: after a kill in
  /// the middle of the upgrade SQLite leaves a hot journal that a read-only
  /// connection cannot roll back, and that is exactly the start where the
  /// progress screen must show.
  static Future<bool> upgradePending(String dbPath, {int? target, DatabaseFactory? factory}) async {
    try {
      final v = await fileVersion(dbPath, factory: factory);
      return v != null && v > 0 && v < (target ?? SyncSchema.dbVersion);
    } on Object {
      try {
        return await File(dbPath).exists();
      } on Object {
        return false;
      }
    }
  }

  /// Before the database is opened for normal use. Returns whether a copy
  /// was made now.
  static Future<bool> beforeOpen(String dbPath, {DatabaseFactory? factory}) async {
    try {
      final version = await fileVersion(dbPath, factory: factory);
      if (version == null || version <= 0 || version >= SyncSchema.dbVersion) return false;
      final copy = File(copyPath(dbPath));
      if (await copy.exists()) {
        progress.value = const UpgradeProgress(UpgradeStage.upgrading);
        return false;
      }
      final size = await _totalSize(dbPath);
      final free = await freeBytes(dbPath);
      if (free != null && free < size + margin(size)) {
        // Not enough room: no copy. The upgrade is still one transaction.
        await DiagEvents.record('premigration_copy_skipped_low_space', numbers: {
          'db_mib': size >> 20,
          'free_mib': free >> 20,
        });
        progress.value = const UpgradeProgress(UpgradeStage.upgrading);
        return false;
      }
      progress.value = const UpgradeProgress(UpgradeStage.copying, 0);
      await _copyTogether(dbPath, copy.path, size);
      progress.value = const UpgradeProgress(UpgradeStage.upgrading);
      return true;
    } catch (e) {
      debugPrint('[sync] pre-migration copy skipped: ${e.runtimeType}');
      await DiagEvents.record('premigration_copy_failed');
      progress.value = const UpgradeProgress(UpgradeStage.upgrading);
      return false;
    }
  }

  static Future<int> _totalSize(String dbPath) async {
    var n = 0;
    for (final ext in const ['', '-journal', '-wal', '-shm']) {
      final f = File('$dbPath$ext');
      if (await f.exists()) n += await f.length();
    }
    return n;
  }

  /// The main file and any journal/WAL sidecars, in chunks with progress;
  /// written to `.tmp` and renamed, so a half copy is never taken for a
  /// finished one.
  static Future<void> _copyTogether(String from, String to, int total) async {
    var done = 0;
    Future<void> one(String src, String dst) async {
      final input = await File(src).open();
      final output = await File(dst).open(mode: FileMode.write);
      try {
        while (true) {
          final chunk = await input.read(1 << 20);
          if (chunk.isEmpty) break;
          await output.writeFrom(chunk);
          done += chunk.length;
          if (total > 0) {
            progress.value = UpgradeProgress(UpgradeStage.copying, (done / total).clamp(0.0, 1.0));
          }
        }
        await output.flush();
      } finally {
        await input.close();
        await output.close();
      }
    }

    final tmp = '$to.tmp';
    try {
      await one(from, tmp);
      for (final ext in const ['-journal', '-wal', '-shm']) {
        if (await File('$from$ext').exists()) await one('$from$ext', '$to$ext');
      }
      await File(tmp).rename(to);
    } catch (_) {
      for (final f in [tmp, '$to-journal', '$to-wal', '$to-shm']) {
        try {
          if (await File(f).exists()) await File(f).delete();
        } on Object {
          // best effort
        }
      }
      rethrow;
    }
  }

  /// After the database opened (upgrade committed). Starts the grace
  /// period, deletes the copy once it is over, and deletes copies left by
  /// any other version.
  static Future<void> afterOpen(String dbPath, {DateTime? now}) async {
    try {
      final t = (now ?? DateTime.now()).toUtc();
      final dir = Directory(p.dirname(dbPath));
      final base = '${p.basename(dbPath)}$_suffix';
      final current = p.basename(copyPath(dbPath));
      if (await dir.exists()) {
        await for (final e in dir.list()) {
          final name = p.basename(e.path);
          if (!name.startsWith(base)) continue;
          if (name == current || name.startsWith('$current.') || name.startsWith('$current-')) continue;
          await e.delete();
        }
      }
      final copy = File(copyPath(dbPath));
      final ok = File(okPath(dbPath));
      if (!await copy.exists()) {
        if (await ok.exists()) await ok.delete();
        return;
      }
      if (!await ok.exists()) {
        await ok.writeAsString(t.toIso8601String(), flush: true);
        return;
      }
      final since = DateTime.tryParse((await ok.readAsString()).trim());
      if (since != null && t.difference(since) < grace) return;
      for (final x in [copy.path, '${copy.path}-journal', '${copy.path}-wal', '${copy.path}-shm', '${copy.path}.tmp', ok.path]) {
        final f = File(x);
        if (await f.exists()) await f.delete();
      }
    } catch (e) {
      debugPrint('[sync] pre-migration copy cleanup skipped: ${e.runtimeType}');
    }
  }
}
