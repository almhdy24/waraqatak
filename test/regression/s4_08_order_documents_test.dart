// S4-08: non-posting order documents (v65) converted to DRAFT invoices /
// purchases through the normal document path, snapshots preserved.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/document_status.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/order_document_service.dart';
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
    AuditService.instance.setTestingDeviceId('test-device-s408');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s4_08');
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

  Future<int> count(String t) async =>
      (await db.rawQuery('SELECT COUNT(*) c FROM $t')).first['c'] as int;

  test('v65 tables idempotent on an old DB', () async {
    final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await DatabaseHelper.ensureOrderDocuments(o);
    await DatabaseHelper.ensureOrderDocuments(o);
    expect(await o.query('order_documents'), isEmpty);
    await o.close();
  });

  test('SO -> DN -> draft invoice: no stock/journal until issued; '
      'snapshots kept; converted once; PO -> draft purchase', () async {
    final docs0 = await count('documents');
    final mv0 = await count('stock_movements');
    final je0 = await count('journal_entries');
    final so = await OrderDocumentService.create(
      kind: OrderKinds.salesOrder,
      items: [
        DocumentItemInput(
          description: 'p box',
          quantity: 2,
          price: 180,
          productId: pid,
          pricingCategory: 'wholesale',
          saleUnit: 'box',
          unitConversionFactor: 3,
          baseQuantity: 6,
        ),
      ],
    );
    expect((await OrderDocumentService.get(so))!.number, 'SO-0001');
    final dn = await OrderDocumentService.toFulfilment(so);
    expect((await OrderDocumentService.get(so))!.status, 'converted');
    expect(await count('documents'), docs0);
    expect(await count('stock_movements'), mv0);
    expect(await count('journal_entries'), je0);

    final inv = await OrderDocumentService.convert(dn);
    final d = (await helper.getDocumentById(inv))!;
    expect(d.type, 'invoice');
    expect(d.status, DocumentStatus.draft);
    final it = (await helper.getDocumentItems(inv)).single;
    expect(it.saleUnit, 'box');
    expect(it.unitConversionFactor, 3);
    expect(it.baseQuantity, 6);
    expect(it.pricingCategory, 'wholesale');
    expect(await count('stock_movements'), mv0);
    expect((await OrderDocumentService.get(dn))!.convertedDocumentId, inv);
    await expectLater(
      OrderDocumentService.convert(dn),
      throwsA(isA<OrderDocumentException>()),
    );

    final po = await OrderDocumentService.create(
      kind: OrderKinds.purchaseOrder,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 5,
          price: 60,
          productId: pid,
        ),
      ],
    );
    final pur = await OrderDocumentService.convert(po);
    expect((await helper.getDocumentById(pur))!.type, 'purchase');
    await expectLater(
      OrderDocumentService.create(kind: 'x', items: const []),
      throwsA(isA<OrderDocumentException>()),
    );
    await expectLater(
      OrderDocumentService.create(kind: OrderKinds.salesOrder, items: const []),
      throwsA(isA<OrderDocumentException>()),
    );
    final c = await OrderDocumentService.create(
      kind: OrderKinds.salesOrder,
      items: [DocumentItemInput(description: 'z', quantity: 1, price: 1)],
    );
    await OrderDocumentService.cancel(c);
    await expectLater(
      OrderDocumentService.convert(c),
      throwsA(isA<OrderDocumentException>()),
    );
  });

  test('S4-R: the list shows only kinds the user may view', () async {
    final line = [DocumentItemInput(description: 'p', quantity: 1, price: 60)];
    await OrderDocumentService.create(
      kind: OrderKinds.salesOrder,
      items: line,
    );
    await OrderDocumentService.create(
      kind: OrderKinds.purchaseOrder,
      items: line,
    );
    expect(await OrderDocumentService.list(), hasLength(2));
    AppUser user() => AppUser(
      id: 'u',
      workspaceId: AccessDao.defaultWorkspaceId,
      username: 'u',
      displayName: 'u',
      roleId: 'r',
      isOwner: false,
      isActive: true,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    SessionManager.instance.setSessionForTesting(
      user(),
      permissions: {PermissionRegistry.salesView},
    );
    final sales = await OrderDocumentService.list();
    expect(sales.map((o) => o.kind), [OrderKinds.salesOrder]);
    expect(
      await OrderDocumentService.list(kind: OrderKinds.purchaseOrder),
      isEmpty,
    );
    SessionManager.instance.setSessionForTesting(user(), permissions: {});
    expect(await OrderDocumentService.list(), isEmpty);
  });
}
