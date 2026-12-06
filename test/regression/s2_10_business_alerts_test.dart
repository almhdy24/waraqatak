// S2-10: local business alerts (no network): overdue receivables, low
// stock, credit limit exceeded, shift left open, previous month not
// closed; permission-aware, each toggleable (audited).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/business_alerts_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  final alerts = BusinessAlertsService.instance;
  late Directory tempDir;
  late Database db;
  late Business business;
  late int pid;
  late Contact cust;
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day, 10);

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s210');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_10');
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
      stockQuantity: 100,
    );
    cust = (await helper.getContactById(
      await helper.insertContact(const Contact(name: 'c', type: 'customer')),
    ))!;
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> invoice(DateTime date, {double paid = 0, int qty = 1}) =>
      DocumentService.createDocument(
        type: 'invoice',
        business: business,
        contact: cust,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: qty.toDouble(),
            price: 100,
            productId: pid,
            taxable: false,
          ),
        ],
        paid: paid,
        paymentMethod: paid > 0 ? 'cash' : null,
        date: date,
        strictStock: true,
      );

  Map<BusinessAlertType, int> byType(List<BusinessAlert> l) => {
    for (final a in l) a.type: a.count,
  };

  test('fresh install: no alerts', () async {
    expect(await alerts.compute(), isEmpty);
  });

  test('each alert counts the right records', () async {
    // Overdue: 40 days old unpaid; 10 days old and paid old ones are not.
    await invoice(today.subtract(const Duration(days: 40)));
    await invoice(today.subtract(const Duration(days: 10)));
    await invoice(today.subtract(const Duration(days: 50)), paid: 100);
    // Low stock: min 5, stock 3; another product above its minimum.
    await ProductService.createProduct(
      name: 'low',
      salePrice: 1,
      purchasePrice: 1,
      stockQuantity: 3,
      minStock: 5,
    );
    await ProductService.createProduct(
      name: 'ok',
      salePrice: 1,
      purchasePrice: 1,
      stockQuantity: 9,
      minStock: 5,
    );
    // Credit limit 150 < open 200 (warn mode allows the sale).
    await helper.setContactCreditLimit(cust.id!, 150);
    // Shift opened today: not "left open" today, but tomorrow it is.
    await helper.openCashShift(openingCash: 0);

    var m = byType(await alerts.compute(now: today));
    expect(m[BusinessAlertType.overdueReceivables], 1);
    expect(m[BusinessAlertType.lowStock], 1);
    expect(m[BusinessAlertType.creditLimitExceeded], 1);
    expect(m.containsKey(BusinessAlertType.shiftLeftOpen), isFalse);
    // Documents exist in earlier months and nothing is closed.
    expect(m[BusinessAlertType.booksNotClosed], 1);

    m = byType(await alerts.compute(now: today.add(const Duration(days: 1))));
    expect(m[BusinessAlertType.shiftLeftOpen], 1);

    // Overdue threshold setting.
    await alerts.setOverdueDays(5);
    m = byType(await alerts.compute(now: today));
    expect(m[BusinessAlertType.overdueReceivables], 2);

    // Closing the previous month clears the reminder.
    await helper.setBooksClosedThrough(DateTime(now.year, now.month, 0));
    m = byType(await alerts.compute(now: today));
    expect(m.containsKey(BusinessAlertType.booksNotClosed), isFalse);

    // Toggle off (audited).
    await alerts.setEnabled(BusinessAlertType.lowStock, false);
    m = byType(await alerts.compute(now: today));
    expect(m.containsKey(BusinessAlertType.lowStock), isFalse);
    expect(
      await db.query(
        'audit_log',
        where: 'action = ?',
        whereArgs: ['business_alert_toggled'],
      ),
      hasLength(1),
    );
  });

  test('permission-aware: only alerts whose data the user may see', () async {
    await invoice(today.subtract(const Duration(days: 40)));
    await ProductService.createProduct(
      name: 'low',
      salePrice: 1,
      purchasePrice: 1,
      stockQuantity: 0,
      minStock: 5,
    );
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
    final m = byType(await alerts.compute(now: today));
    expect(m.keys, [BusinessAlertType.lowStock]);
  });
}
