// v36: additive document_items.provisional_unit_cost, idempotent.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test('old document_items gains the column once; data preserved', () async {
    final dir = Directory.systemTemp.createTempSync('s1_09_mig');
    final db = await databaseFactoryFfi.openDatabase(
      '${dir.path}/old.db',
      options: OpenDatabaseOptions(version: 1),
    );
    await db.execute('''CREATE TABLE document_items (
      id INTEGER PRIMARY KEY AUTOINCREMENT, document_id INTEGER NOT NULL,
      description TEXT NOT NULL, quantity REAL NOT NULL, price REAL NOT NULL,
      total REAL NOT NULL, unit_cost REAL, total_cost REAL)''');
    await db.insert('document_items', {
      'document_id': 1, 'description': 'x', 'quantity': 2.0, 'price': 5.0,
      'total': 10.0, 'unit_cost': 3.0, 'total_cost': 6.0});
    await DatabaseHelper.ensureProvisionalUnitCostColumn(db);
    await DatabaseHelper.ensureProvisionalUnitCostColumn(db);
    final row = (await db.query('document_items')).single;
    expect(row.containsKey('provisional_unit_cost'), isTrue);
    expect(row['provisional_unit_cost'], isNull);
    expect(row['unit_cost'], 3.0);
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('no-op when the table does not exist', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await DatabaseHelper.ensureProvisionalUnitCostColumn(db);
    await db.close();
  });
}
