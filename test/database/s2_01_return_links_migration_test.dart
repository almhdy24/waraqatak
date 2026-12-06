// S2-01 / v39: additive return link columns + return permissions, idempotent.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test('old tables gain the link columns once; data preserved', () async {
    final dir = Directory.systemTemp.createTempSync('s2_01_mig');
    final db = await databaseFactoryFfi.openDatabase(
      '${dir.path}/old.db',
      options: OpenDatabaseOptions(version: 1),
    );
    await db.execute('''CREATE TABLE documents (
      id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL,
      document_number TEXT NOT NULL, date TEXT NOT NULL, total REAL)''');
    await db.execute('''CREATE TABLE document_items (
      id INTEGER PRIMARY KEY AUTOINCREMENT, document_id INTEGER NOT NULL,
      description TEXT NOT NULL, quantity REAL NOT NULL, price REAL NOT NULL,
      total REAL NOT NULL)''');
    await db.execute('''CREATE TABLE role_permissions (
      role_id TEXT NOT NULL, permission_key TEXT NOT NULL,
      PRIMARY KEY (role_id, permission_key))''');
    await db.insert('documents', {
      'type': 'invoice',
      'document_number': 'INV-00001',
      'date': '2026-01-01',
      'total': 10.0,
    });
    await db.insert('document_items', {
      'document_id': 1,
      'description': 'x',
      'quantity': 2.0,
      'price': 5.0,
      'total': 10.0,
    });
    await db.insert('role_permissions', {
      'role_id': 'acc',
      'permission_key': 'sales.cancel',
    });
    await db.insert('role_permissions', {
      'role_id': 'inv',
      'permission_key': 'purchases.create',
    });

    for (var i = 0; i < 2; i++) {
      await DatabaseHelper.ensureReturnLinkColumns(db);
      await DatabaseHelper.ensureReturnPermissions(db);
    }

    final doc = (await db.query('documents')).single;
    expect(doc.containsKey('original_document_id'), isTrue);
    expect(doc['original_document_id'], isNull);
    expect(doc['total'], 10.0);
    final item = (await db.query('document_items')).single;
    expect(item.containsKey('original_item_id'), isTrue);
    expect(item['quantity'], 2.0);
    final idx = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='index' AND name='idx_documents_original'",
    );
    expect(idx, hasLength(1));

    final perms = await db.query(
      'role_permissions',
      orderBy: 'role_id, permission_key',
    );
    expect(
      perms.map((r) => '${r['role_id']}:${r['permission_key']}').toList(),
      ['acc:sales.cancel', 'acc:sales.return', 'inv:purchases.create'],
      reason: 'granted only where the matching cancel permission exists',
    );
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('no-op when the tables do not exist', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await DatabaseHelper.ensureReturnLinkColumns(db);
    await DatabaseHelper.ensureReturnPermissions(db);
    await db.close();
  });
}
