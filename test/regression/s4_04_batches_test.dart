// S4-04: batch/lot labels with expiry (v62). Labels never write stock or
// cost; remaining per batch is derived FEFO from on-hand stock.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/batch_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;
  late int pid;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s404');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s4_04');
    await databaseFactory.setDatabasesPath(tempDir.path);
    db = await helper.database;
    await helper.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '0912345678',
        address: 'a',
        taxRate: 0,
        currencyCode: 'SDG',
      ),
    );
    pid = await ProductService.createProduct(
      name: 'milk',
      salePrice: 10,
      purchasePrice: 6,
      stockQuantity: 12,
    );
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  StockBatch b(int id, double q, DateTime? e) => StockBatch(
    id: id,
    productId: 1,
    batchNo: 'B$id',
    expiryDate: e,
    quantity: q,
    receivedDate: DateTime(2026),
  );

  test('pure FEFO split: earliest expiry consumed first, unlabelled first, '
      'no expiry kept longest', () {
    final s = BatchService.split(12, [
      b(1, 5, DateTime(2026, 3, 1)),
      b(2, 5, DateTime(2026, 1, 1)),
      b(3, 4, null),
    ]);
    final rem = {for (final x in s.balances) x.batch.id: x.remaining};
    expect(rem, {2: 3, 1: 5, 3: 4});
    expect(s.unbatched, 0);
    final s2 = BatchService.split(20, [b(1, 5, DateTime(2026, 3, 1))]);
    expect(s2.balances.single.remaining, 5);
    expect(s2.unbatched, 15);
    expect(
      BatchService.split(-3, [b(1, 5, null)]).balances.single.remaining,
      0,
    );
  });

  test('v62 table idempotent on an old DB', () async {
    final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await DatabaseHelper.ensureStockBatches(o);
    await DatabaseHelper.ensureStockBatches(o);
    expect(await o.query('stock_batches'), isEmpty);
    await o.close();
  });

  test('add: no stock/cost/journal change; expiring list; void; '
      'validation; audit', () async {
    final before = await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [pid],
    );
    final mv = (await db.query('stock_movements')).length;
    final je = (await db.query('journal_entries')).length;
    await BatchService.add(
      productId: pid,
      batchNo: 'L1',
      quantity: 6,
      expiryDate: DateTime(2026, 1, 10),
    );
    final late = await BatchService.add(
      productId: pid,
      batchNo: 'L2',
      quantity: 8,
      expiryDate: DateTime(2027, 1, 10),
    );
    expect(
      await db.query('products', where: 'id = ?', whereArgs: [pid]),
      before,
    );
    expect((await db.query('stock_movements')).length, mv);
    expect((await db.query('journal_entries')).length, je);

    final split = await BatchService.forProduct(pid);
    expect(
      {for (final x in split.balances) x.batch.batchNo: x.remaining},
      {'L1': 4, 'L2': 8},
    );
    final soon = await BatchService.expiring(
      withinDays: 30,
      asOf: DateTime(2026, 1, 1),
    );
    expect(soon.map((x) => x.batch.batchNo), ['L1']);
    expect(soon.single.remaining, 4);

    await BatchService.voidBatch(late);
    expect((await BatchService.forProduct(pid)).balances.single.remaining, 6);
    await expectLater(
      BatchService.voidBatch(late),
      throwsA(isA<BatchException>()),
    );
    await expectLater(
      BatchService.add(productId: pid, batchNo: ' ', quantity: 1),
      throwsA(isA<BatchException>()),
    );
    await expectLater(
      BatchService.add(productId: pid, batchNo: 'x', quantity: 0),
      throwsA(isA<BatchException>()),
    );
    expect(
      await db.query('audit_log', where: "action LIKE 'batch_%'"),
      hasLength(3),
    );
  });
}
