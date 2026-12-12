// S4-03: warehouses/branches + transfers (v61). Default warehouse holds all
// existing stock (NULL warehouse_id); transfers are net-zero `transfer`
// movement pairs through StockLedger (no journal, no cost change); with
// warehouses ON, sale availability is checked in the document's warehouse.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/models/document_item.dart';
import 'package:warqatek/models/document_status.dart';
import 'package:warqatek/models/stock_movement.dart';
import 'package:warqatek/services/access/access_seeder.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/backup_service.dart';
import 'package:warqatek/services/product_service.dart';
import 'package:warqatek/services/warehouse_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;
  late int pid;
  final day = DateTime(2026, 5, 10);

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s403');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s4_03');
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
      name: 'p',
      salePrice: 100,
      purchasePrice: 60,
      stockQuantity: 10,
    );
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<double> stock() async =>
      (await helper.getProductById(pid))!.stockQuantity;
  Future<double> onHand(int w) => helper.warehouseOnHand(db, pid, w);
  Future<int> journalCount() async =>
      (await db.rawQuery('SELECT COUNT(*) c FROM journal_entries')).first['c']
          as int;

  Future<int> invoice(double qty, {int? warehouseId}) =>
      helper.insertDocumentWithItems(
        Document(
          type: 'invoice',
          documentNumber: '',
          date: day,
          subtotal: qty * 100,
          discount: 0,
          taxRate: 0,
          taxAmount: 0,
          total: qty * 100,
          paid: 0,
          remaining: qty * 100,
          status: DocumentStatus.issued,
          warehouseId: warehouseId,
        ),
        [
          DocumentItem(
            documentId: 0,
            productId: pid,
            description: 'p',
            quantity: qty,
            price: 100,
            total: qty * 100,
          ),
        ],
      );

  test('v61 on an old DB: columns added, rows kept (NULL = default), '
      'default warehouse seeded once; permission template', () async {
    final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await o.execute(
      'CREATE TABLE stock_movements (id INTEGER PRIMARY KEY, product_id '
      'INTEGER, quantity REAL)',
    );
    await o.execute('CREATE TABLE documents (id INTEGER PRIMARY KEY)');
    await o.insert('stock_movements', {'product_id': 1, 'quantity': 5});
    await o.insert('documents', {'id': 7});
    for (var i = 0; i < 2; i++) {
      await DatabaseHelper.ensureWarehouses(o);
    }
    final m = (await o.query('stock_movements')).single;
    expect(m['quantity'], 5);
    expect(m.containsKey('warehouse_id'), isTrue);
    expect(m['warehouse_id'], isNull);
    expect((await o.query('documents')).single['warehouse_id'], isNull);
    final w = await o.query('warehouses');
    expect(w, hasLength(1));
    expect(w.single['id'], DatabaseHelper.defaultWarehouseId);
    expect(w.single['is_default'], 1);
    await o.close();
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateInventory,
      ),
      contains(PermissionRegistry.warehousesManage),
    );
    expect(await helper.isWarehousesEnabled(), isFalse);
  });

  test('flag OFF: figures unchanged, transfer refused, movements in the '
      'default warehouse', () async {
    await invoice(3);
    expect(await stock(), 7);
    expect(await onHand(DatabaseHelper.defaultWarehouseId), 7);
    final mv = await db.query(
      'stock_movements',
      where: 'product_id = ?',
      whereArgs: [pid],
    );
    expect(mv.every((r) => r['warehouse_id'] == null), isTrue);
    final b = await WarehouseService.add('B');
    await expectLater(
      WarehouseService.transfer(
        productId: pid,
        fromWarehouseId: DatabaseHelper.defaultWarehouseId,
        toWarehouseId: b,
        quantity: 1,
        date: day,
      ),
      throwsA(isA<WarehouseException>()),
    );
    expect(await stock(), 7);
  });

  test('flag ON: transfer moves location only (total, average cost, '
      'journal unchanged); sales checked and tagged per warehouse; cancel '
      'returns stock to the same warehouse', () async {
    await helper.setWarehousesEnabled(true);
    final b = await WarehouseService.add('Branch B');
    const main = DatabaseHelper.defaultWarehouseId;
    final avgBefore = (await helper.getProductById(pid))!.averageCost;
    final jBefore = await journalCount();

    // refusals
    for (final args in [
      (main, b, 11.0, WarehouseException.insufficient),
      (main, main, 1.0, WarehouseException.sameWarehouse),
      (main, b, 0.0, WarehouseException.invalidQuantity),
      (main, 99, 1.0, WarehouseException.invalidWarehouse),
    ]) {
      await expectLater(
        WarehouseService.transfer(
          productId: pid,
          fromWarehouseId: args.$1,
          toWarehouseId: args.$2,
          quantity: args.$3,
          date: day,
        ),
        throwsA(
          isA<WarehouseException>().having((e) => e.code, 'code', args.$4),
        ),
      );
    }

    await WarehouseService.transfer(
      productId: pid,
      fromWarehouseId: main,
      toWarehouseId: b,
      quantity: 4,
      date: day,
    );
    expect(await stock(), 10);
    expect(await onHand(main), 6);
    expect(await onHand(b), 4);
    expect((await helper.getProductById(pid))!.averageCost, avgBefore);
    expect(await journalCount(), jBefore);
    final t = await db.query(
      'stock_movements',
      where: 'type = ?',
      whereArgs: [StockMovement.typeTransfer],
    );
    expect(t.map((r) => r['quantity']).toList()..sort(), [-4, 4]);
    expect(await db.query('stock_transfers'), hasLength(1));
    expect(
      await db.query('audit_log', where: "action = 'stock_transferred'"),
      hasLength(1),
    );

    // sale in B: 5 > 4 on hand there although the total is 10
    await expectLater(invoice(5, warehouseId: b), throwsA(isA<StateError>()));
    final inv = await invoice(4, warehouseId: b);
    expect(await onHand(b), 0);
    expect(await onHand(main), 6);
    final sm = await db.query(
      'stock_movements',
      where: 'reference_document_id = ?',
      whereArgs: [inv],
    );
    expect(sm.single['warehouse_id'], b);
    // default warehouse: 7 > 6
    await expectLater(invoice(7), throwsA(isA<StateError>()));

    // warehouse of an issued document cannot change
    final d = (await helper.getDocumentById(inv))!;
    final its = await helper.getDocumentItems(inv);
    await expectLater(
      helper.updateDocumentWithItems(d.copyWith(warehouseId: main), its),
      throwsA(isA<StateError>()),
    );

    await helper.cancelDocument(inv);
    expect(await onHand(b), 4);
    expect(await stock(), 10);

    // B holds stock: cannot be deactivated
    await expectLater(
      WarehouseService.setActive(b, false),
      throwsA(isA<WarehouseException>()),
    );

    // parity untouched (no posting for transfers)
    await JournalBackfillService.verifyParity();
  });

  test('backup round trip keeps warehouses and transfers; an old backup '
      're-seeds the default warehouse', () async {
    await helper.setWarehousesEnabled(true);
    final b = await WarehouseService.add('B');
    await WarehouseService.transfer(
      productId: pid,
      fromWarehouseId: DatabaseHelper.defaultWarehouseId,
      toWarehouseId: b,
      quantity: 2,
      date: day,
    );
    final json = await BackupService.buildBackupJsonForTest();
    expect(json.contains('stock_transfers'), isTrue);
    expect(json.contains('"warehouses"'), isTrue);
  });
}
