// S1-03 (F-07): every period-lock change is audit-logged atomically.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DatabaseHelper.instance;
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await db.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s1_03');
    await databaseFactory.setDatabasesPath(tempDir.path);
  });

  tearDown(() async {
    await db.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<List<Map<String, Object?>>> events() async {
    final raw = await db.database;
    return raw.query(
      'audit_log',
      where: 'action = ?',
      whereArgs: ['period_lock_changed'],
      orderBy: 'id',
    );
  }

  test('set, move backwards and clear are each audited with old/new', () async {
    await db.setBooksClosedThrough(DateTime(2026, 3, 31));
    await db.setBooksClosedThrough(DateTime(2026, 1, 31));
    await db.setBooksClosedThrough(null);
    final ev = await events();
    expect(ev.length, 3);
    final d = [for (final e in ev) jsonDecode(e['details'] as String)];
    expect(d[0], {'old': null, 'new': '2026-03-31'});
    expect(d[1], {'old': '2026-03-31', 'new': '2026-01-31'});
    expect(d[2], {'old': '2026-01-31', 'new': null});
  });

  test('audit row rolls back together with the setting', () async {
    final raw = await db.database;
    try {
      await raw.transaction((txn) async {
        await db.setBooksClosedThrough(DateTime(2026, 5, 31), txn: txn);
        throw StateError('abort');
      });
    } catch (_) {}
    expect(await db.getBooksClosedThrough(), isNull);
    expect(await events(), isEmpty);
  });
}
