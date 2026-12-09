// S2-13: append-only price/cost history written by triggers in the same
// transaction as the change (any writer), with source/reason context from
// product edits, bulk pricing (reason) and undo; permission-filtered reads;
// backup round trip.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/backup_service.dart';
import 'package:warqatek/services/bulk_pricing_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/price_history_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;
  late Business business;
  late int pid;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s213');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_13');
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
    business = (await helper.getFirstBusiness())!;
    pid = await ProductService.createProduct(
      name: 'p',
      salePrice: 100,
      purchasePrice: 60,
    );
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<List<Map<String, Object?>>> history() =>
      db.query('price_history', orderBy: 'id');

  test('v47 migration on an old DB: idempotent, triggers only for existing '
      'columns, append-only (delete only in restore context)', () async {
    final dir = Directory.systemTemp.createTempSync('s2_13_mig');
    final old = await databaseFactoryFfi.openDatabase('${dir.path}/o.db');
    await old.execute(
      'CREATE TABLE products (id INTEGER PRIMARY KEY, sale_price REAL, '
      'purchase_price REAL, average_cost REAL)',
    );
    await old.insert('products', {'id': 1, 'sale_price': 10.0});
    for (var i = 0; i < 2; i++) {
      await helper.upgradeTablesForTest(old, 46, 47);
    }
    await old.update('products', {'sale_price': 12.0, 'average_cost': 5.0});
    await old.update('products', {'sale_price': 12.0}); // unchanged: no row
    final rows = {
      for (final r in await old.query('price_history')) r['field']: r,
    };
    // S2-R6: average cost is logged only with an explicit writer context.
    expect(rows.keys.toSet(), {'sale_price'});
    expect(rows['sale_price']!['old_value'], 10.0);
    expect(rows['sale_price']!['new_value'], 12.0);
    await expectLater(
      old.update('price_history', {'new_value': 1.0}),
      throwsA(isA<DatabaseException>()),
    );
    await expectLater(
      old.delete('price_history'),
      throwsA(isA<DatabaseException>()),
    );
    await old.transaction(
      (txn) => PriceHistoryService.withContext(
        txn,
        source: PriceHistorySources.restore,
        body: () => txn.delete('price_history'),
      ),
    );
    expect(await old.query('price_history'), isEmpty);
    expect(await old.query('price_history_context'), isEmpty);
    await old.close();
    dir.deleteSync(recursive: true);
  });

  test('product edit, purchase average cost, rollback leaves no row', () async {
    final p = (await helper.getProductById(pid))!;
    await ProductService.updateProduct(p.copyWith(salePrice: 120));
    var h = await history();
    expect(h, hasLength(1));
    expect(h.single['field'], 'sale_price');
    expect(h.single['source'], PriceHistorySources.productEdit);
    expect(h.single['user_id'], isNotNull);
    expect(await db.query('price_history_context'), isEmpty);

    // S2-R6: average cost changed automatically by a purchase through
    // StockLedger is no longer recorded (table growth).
    await DocumentService.createDocument(
      type: 'purchase',
      business: business,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 10,
          price: 50,
          productId: pid,
          taxable: false,
        ),
      ],
      date: DateTime.now(),
    );
    h = await history();
    final avg = h.where((r) => r['field'] == 'average_cost').toList();
    expect(avg, isEmpty);

    // Same transaction: a rolled-back change leaves no history row.
    final before = (await history()).length;
    await expectLater(
      db.transaction((txn) async {
        await txn.update(
          'products',
          {'sale_price': 999.0},
          where: 'id = ?',
          whereArgs: [pid],
        );
        throw StateError('boom');
      }),
      throwsStateError,
    );
    expect(await history(), hasLength(before));
  });

  test(
    'bulk pricing logs reason; undo logged; reads filtered by permission',
    () async {
      final p = (await helper.getProductById(pid))!;
      final items = BulkPricingService.instance.preview(
        products: [p],
        opType: BulkPriceOpType.percentageIncrease,
        opValue: 10,
        target: BulkPriceTarget.both,
      );
      await BulkPricingService.instance.applyBatch(
        items: items,
        opType: BulkPriceOpType.percentageIncrease,
        opValue: 10,
        target: BulkPriceTarget.both,
        reason: '  inflation  ',
      );
      final h = await history();
      expect(h.map((r) => r['field']).toSet(), {
        'sale_price',
        'purchase_price',
      });
      expect(
        h.every((r) => r['source'] == PriceHistorySources.bulkPricing),
        isTrue,
      );
      expect(h.every((r) => r['reason'] == 'inflation'), isTrue);
      final audit = await db.query(
        'audit_log',
        where: 'action = ?',
        whereArgs: ['bulk_pricing'],
      );
      expect(audit.single['details'] as String, contains('reason="inflation"'));

      // Nested contexts restore the outer one.
      await db.transaction(
        (txn) => PriceHistoryService.withContext(
          txn,
          source: PriceHistorySources.bulkPricingUndo,
          body: () async {
            await PriceHistoryService.withContext(
              txn,
              source: PriceHistorySources.productEdit,
              body: () async {},
            );
            await txn.update(
              'products',
              {'sale_price': 100.0},
              where: 'id = ?',
              whereArgs: [pid],
            );
          },
        ),
      );
      expect(
        (await history()).last['source'],
        PriceHistorySources.bulkPricingUndo,
      );

      expect(await PriceHistoryService.getHistory(pid), hasLength(3));
      SessionManager.instance.setSessionForTesting(
        AppUser(
          id: 'u',
          workspaceId: AccessDao.defaultWorkspaceId,
          username: 'u',
          displayName: 'u',
          roleId: 'r',
          isOwner: false,
          isActive: true,
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 1),
        ),
        permissions: {PermissionRegistry.productsView},
      );
      final visible = await PriceHistoryService.getHistory(pid);
      expect(visible.map((e) => e.field).toSet(), {'sale_price'});
    },
  );

  test('backup round trip keeps the history', () async {
    final p = (await helper.getProductById(pid))!;
    await ProductService.updateProduct(p.copyWith(salePrice: 130));
    final json =
        jsonDecode(await BackupService.buildBackupJsonForTest())
            as Map<String, dynamic>;
    await ProductService.updateProduct(p.copyWith(salePrice: 140));
    expect(await history(), hasLength(2));
    expect(await BackupService.restoreFromJsonMap(json), isTrue);
    final h = await history();
    expect(h, hasLength(1));
    expect(h.single['new_value'], 130.0);
    expect(await db.query('price_history_context'), isEmpty);
  });
}
