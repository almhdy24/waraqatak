// S4-06: variants (products with a parent) and bundle definitions (v63).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/product.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/product_service.dart';
import 'package:warqatek/services/variant_bundle_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s406');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s4_06');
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
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('v63 on an old products table: columns added, rows kept', () async {
    final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await o.execute(
      'CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT)',
    );
    await o.insert('products', {'name': 'a'});
    for (var i = 0; i < 2; i++) {
      await DatabaseHelper.ensureVariantsBundles(o);
    }
    final r = (await o.query('products')).single;
    expect(r['name'], 'a');
    expect(r['parent_product_id'], isNull);
    expect(await o.query('product_bundle_items'), isEmpty);
    await o.close();
  });

  test('variants: own product, grouped, one level; bundles: validated, '
      'availability from component stock, no stock change', () async {
    final shirt = await ProductService.createProduct(
      name: 'Shirt',
      salePrice: 50,
      purchasePrice: 30,
    );
    final red = await VariantBundleService.createVariant(
      parentId: shirt,
      label: 'Red L',
      salePrice: 55,
    );
    final v = await VariantBundleService.variantsOf(shirt);
    expect(v.single.id, red);
    expect(v.single.name, 'Shirt - Red L');
    expect(v.single.salePrice, 55);
    await expectLater(
      VariantBundleService.createVariant(parentId: red, label: 'x'),
      throwsA(isA<VariantBundleException>()),
    );

    final a = await ProductService.createProduct(name: 'A', stockQuantity: 7);
    final b = await ProductService.createProduct(name: 'B', stockQuantity: 9);
    final svc = await ProductService.createProduct(
      name: 'S',
      type: Product.typeService,
    );
    final kit = await ProductService.createProduct(name: 'Kit');
    expect(await VariantBundleService.availableBundles(kit), isNull);
    await VariantBundleService.setComponents(kit, {a: 2, b: 3});
    expect(await VariantBundleService.availableBundles(kit), 3);
    for (final bad in [
      {kit: 1.0},
      {svc: 1.0},
      {a: 0.0},
    ]) {
      await expectLater(
        VariantBundleService.setComponents(kit, bad),
        throwsA(isA<VariantBundleException>()),
      );
    }
    final other = await ProductService.createProduct(name: 'K2');
    await expectLater(
      VariantBundleService.setComponents(other, {kit: 1}),
      throwsA(isA<VariantBundleException>()),
    );
    expect(await VariantBundleService.components(kit), {a: 2, b: 3});
    expect((await helper.getProductById(a))!.stockQuantity, 7);
    expect(
      await db.query('audit_log', where: "action = 'bundle_components_set'"),
      hasLength(1),
    );
  });
}
