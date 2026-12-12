// S2-15: net-of-returns dashboard / period / VAT totals behind the
// (S3-11 copy of the S2-15 setup) `returns_in_reports_enabled` (deferred from D-S2-R2).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s215');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_15');
    await databaseFactory.setDatabasesPath(tempDir.path);
    db = await helper.database;
  });

  tearDown(() async {
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('documents list pages: every filter in SQL, stable order, no row '
      'lost or repeated across pages', () async {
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
    expect(db.isOpen, isTrue);
    final business = (await helper.getFirstBusiness())!;
    final pid = await ProductService.createProduct(
      name: 'p',
      salePrice: 10,
      purchasePrice: 5,
      stockQuantity: 100,
    );
    final cust = (await helper.getContactById(
      await helper.insertContact(const Contact(name: 'Zed', type: 'customer')),
    ))!;
    for (var i = 0; i < 110; i++) {
      await DocumentService.createDocument(
        type: 'payment_receipt',
        business: business,
        items: const [],
        paid: 1,
        paymentMethod: 'cash',
        date: DateTime(2026, 1, 1 + (i % 28)),
      );
    }
    for (var i = 0; i < 3; i++) {
      await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        contact: cust,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: 1,
            price: 10,
            productId: pid,
          ),
        ],
        paid: i == 0 ? 10 : 0,
        date: DateTime(2026, 2, 1),
      );
    }
    final ids = <int>{};
    var pages = 0;
    for (var offset = 0; ; offset += 50) {
      final page = await helper.getDocumentsPage(limit: 50, offset: offset);
      pages++;
      ids.addAll(page.map((d) => d.id!));
      if (page.length < 50) break;
    }
    expect(pages, 3);
    expect(ids.length, 113);
    final all = await helper.getAllDocuments();
    expect(ids, all.map((d) => d.id).toSet());

    final unpaid = await helper.getDocumentsPage(onlyUnpaid: true);
    expect(unpaid.map((d) => d.type).toSet(), {'invoice'});
    expect(unpaid, hasLength(2));
    final byName = await helper.getDocumentsPage(query: 'Zed');
    expect(byName, hasLength(3));
    final jan2 = await helper.getDocumentsPage(
      type: 'payment_receipt',
      from: DateTime(2026, 1, 2),
      to: DateTime(2026, 1, 2),
    );
    // i % 28 == 1 for i = 1, 29, 57, 85.
    expect(jan2, hasLength(4));
    expect(jan2.every((d) => d.date.day == 2), isTrue);
  });
}
