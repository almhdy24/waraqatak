// S1-12: v37 adds system account 5900 idempotently and never touches others.
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test('adds 5900 once, keeps existing accounts, no-op without table', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await DatabaseHelper.ensureRoundingDifferenceAccount(db); // no table: no-op
    await db.execute('''CREATE TABLE accounts (code TEXT PRIMARY KEY,
      name_ar TEXT NOT NULL, name_en TEXT NOT NULL, type TEXT NOT NULL,
      normal_side TEXT NOT NULL, is_system INTEGER NOT NULL DEFAULT 1)''');
    await db.insert('accounts', {
      'code': '1110', 'name_ar': 'ص', 'name_en': 'Cash', 'type': 'asset',
      'normal_side': 'debit', 'is_system': 1});
    await DatabaseHelper.ensureRoundingDifferenceAccount(db);
    await DatabaseHelper.ensureRoundingDifferenceAccount(db);
    final rows = await db.query('accounts', orderBy: 'code');
    expect(rows.map((r) => r['code']), ['1110', '5900']);
    expect(rows.last['type'], 'expense');
    expect(rows.last['normal_side'], 'debit');
    await db.close();
  });
}
