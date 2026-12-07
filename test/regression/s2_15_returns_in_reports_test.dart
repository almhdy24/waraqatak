// S2-15: net-of-returns dashboard / period / VAT totals behind the
// default-OFF flag `returns_in_reports_enabled` (deferred from D-S2-R2).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/business_reporting_service.dart';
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

  test('default OFF keeps gross figures; ON nets sales/purchase returns in '
      'dashboard, period summary and VAT; toggle audited', () async {
    await helper.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '0912345678',
        address: 'a',
        taxRate: 10,
        taxesEnabled: true,
        pricesIncludeTax: false,
        currencyCode: 'SDG',
      ),
    );
    final business = (await helper.getFirstBusiness())!;
    final pid = await ProductService.createProduct(
      name: 'p',
      salePrice: 100,
      purchasePrice: 50,
      stockQuantity: 20,
    );
    final cust = (await helper.getContactById(
      await helper.insertContact(const Contact(name: 'c', type: 'customer')),
    ))!;
    final sup = (await helper.getContactById(
      await helper.insertContact(const Contact(name: 's', type: 'supplier')),
    ))!;
    final now = DateTime.now();
    Future<int> make(String type, Contact c, double price) =>
        DocumentService.createDocument(
          type: type,
          business: business,
          contact: c,
          items: [
            DocumentItemInput(
              description: 'p',
              quantity: 5,
              price: price,
              productId: pid,
              taxable: true,
            ),
          ],
          date: now,
        );
    final inv = await make('invoice', cust, 100); // 500 + 50 VAT
    final pur = await make('purchase', sup, 50); // 250 + 25 VAT
    Future<int> itemOf(int doc) async =>
        (await db.query(
              'document_items',
              where: 'document_id = ?',
              whereArgs: [doc],
            )).first['id']
            as int;
    await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: inv,
      lines: [ReturnLineInput(originalItemId: await itemOf(inv), quantity: 1)],
      date: now,
    ); // 110
    await DocumentService.createReturn(
      type: DocumentTypes.purchaseReturn,
      originalDocumentId: pur,
      lines: [ReturnLineInput(originalItemId: await itemOf(pur), quantity: 2)],
      date: now,
    ); // 110

    final from = DateTime(now.year, now.month, now.day);
    final to = from.add(const Duration(days: 1));
    Future<List<double>> figures() async {
      final today = await helper.getTodaySummary();
      final period = await helper.getPeriodSummary(from: from, to: to);
      final vat = await BusinessReportingService.instance
          .getTaxDiscountSummary(from: from, to: to);
      return [
        today['sales']!,
        (period['sales'] as num).toDouble(),
        (period['purchases'] as num).toDouble(),
        vat.salesTaxCollected,
        vat.purchaseTaxPaid,
        vat.salesSubtotal,
      ];
    }

    expect(await helper.isReturnsInReportsEnabled(), isFalse);
    expect(await figures(), [550, 550, 275, 50, 25, 500]);

    await helper.setReturnsInReports(true);
    expect(await figures(), [440, 440, 165, 40, 15, 400]);
    expect(
      await db.query(
        'audit_log',
        where: 'action = ?',
        whereArgs: ['returns_in_reports_changed'],
      ),
      hasLength(1),
    );
    await helper.setReturnsInReports(false);
    expect(await figures(), [550, 550, 275, 50, 25, 500]);
  });
}
