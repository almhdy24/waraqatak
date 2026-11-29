// S1-07: additive v35 marker column + idempotent backfill on an old DB.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test(
    'v34 journal_entries gains settlement_kind; rows are stamped; re-run is a no-op',
    () async {
      final dir = Directory.systemTemp.createTempSync('s1_07_mig');
      final db = await databaseFactoryFfi.openDatabase(
        '${dir.path}/old.db',
        options: OpenDatabaseOptions(version: 1),
      );
      await db.execute(
        '''CREATE TABLE journal_entries (
      id INTEGER PRIMARY KEY AUTOINCREMENT, entry_no TEXT NOT NULL UNIQUE,
      effective_date TEXT NOT NULL, posted_at TEXT NOT NULL,
      source_type TEXT NOT NULL, source_id INTEGER, revision INTEGER NOT NULL DEFAULT 1,
      memo TEXT, reverses_entry_id INTEGER, origin TEXT NOT NULL DEFAULT 'live')''',
      );
      Future<int> ins(
        String no,
        String type,
        String? memo, {
        String origin = 'live',
        int? rev,
      }) => db.insert('journal_entries', {
        'entry_no': no,
        'effective_date': 'd',
        'posted_at': 'd',
        'source_type': type,
        'source_id': 1,
        'memo': memo,
        'origin': origin,
        'reverses_entry_id': rev,
      });
      final up = await ins('a', 'payment', 'Settlement for Invoice X');
      await ins('b', 'payment', 'INV-1', origin: 'legacy_backfill');
      final st = await ins('c', 'payment', 'Payment on invoice Y');
      await ins('d', 'payment', 'Reversal of entry a', rev: up);
      await ins('e', 'invoice', 'Invoice X');
      final stRev = await ins('f', 'payment', 'Reversal of entry c', rev: st);

      await DatabaseHelper.ensureSettlementKindMarker(db);
      await DatabaseHelper.ensureSettlementKindMarker(db); // idempotent

      final rows = {
        for (final r in await db.query('journal_entries'))
          r['entry_no'] as String: r['settlement_kind'],
      };
      expect(rows, {
        'a': 'upfront',
        'b': 'upfront',
        'c': 'standalone',
        'd': 'upfront',
        'e': null,
        'f': 'standalone',
      });
      expect(stRev, isPositive);
      await db.close();
      dir.deleteSync(recursive: true);
    },
  );

  test('no-op when journal_entries does not exist', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await DatabaseHelper.ensureSettlementKindMarker(db);
    await db.close();
  });
}
