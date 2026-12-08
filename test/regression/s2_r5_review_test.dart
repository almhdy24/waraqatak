// S2-R5: review fixes for shifts / stocktake / alerts / Stage 2 permissions.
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
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/models/document_payment.dart';
import 'package:warqatek/models/document_status.dart';
import 'package:warqatek/models/stocktake.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/backup_service.dart';
import 'package:warqatek/services/business_alerts_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';
import 'package:warqatek/services/stocktake_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;
  late Business business;
  late int pid;
  final now = DateTime.now();
  final day = DateTime(now.year, now.month, now.day);

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s2r5');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    BusinessAlertsService.instance.invalidateCache();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_r5');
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

  AppUser user(String id) => AppUser(
    id: id,
    workspaceId: AccessDao.defaultWorkspaceId,
    username: id,
    displayName: id,
    roleId: 'r',
    isOwner: false,
    isActive: true,
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 1),
  );

  test(
    'shift counts money recorded during the shift even when back-dated',
    () async {
      final shift = await helper.openCashShift(openingCash: 100);
      await DocumentService.createDocument(
        type: 'expense_voucher',
        business: business,
        items: const [],
        paid: 30,
        date: day.subtract(const Duration(days: 10)), // back-dated
        paymentMethod: 'cash',
      );
      await DocumentService.createDocument(
        type: 'payment_receipt',
        business: business,
        items: const [],
        paid: 50,
        date: day.subtract(const Duration(days: 3)),
        paymentMethod: 'cash',
      );
      final t = await helper.computeCashShiftTotals(shift);
      expect(t.cashOut, 30);
      expect(t.cashIn, 50);
      expect(t.expectedCash, 120);
      final rows = await db.query('documents', columns: ['recorded_at']);
      expect(rows.every((r) => r['recorded_at'] != null), isTrue);
    },
  );

  test('restore clears current shifts and restore-time stamps', () async {
    final json =
        jsonDecode(await BackupService.buildBackupJsonForTest())
            as Map<String, dynamic>;
    (json['data'] as Map<String, dynamic>?)?.remove('cash_shifts');
    json.remove('cash_shifts');
    await helper.openCashShift(openingCash: 5);
    await DocumentService.createDocument(
      type: 'payment_receipt',
      business: business,
      items: const [],
      paid: 10,
      date: day,
      paymentMethod: 'cash',
    );
    expect(await BackupService.restoreFromJsonMap(json), isTrue);
    expect(await db.query('cash_shifts'), isEmpty);
    // Restored rows carry the backup's stamps (or none), never "now".
    final stamps = await db.query(
      'documents',
      where: 'recorded_at >= ?',
      whereArgs: [now.add(const Duration(seconds: 30)).toIso8601String()],
    );
    expect(stamps, isEmpty);
  });

  test('ensureStage2Permissions: least privilege, overrides copied', () async {
    final dir = Directory.systemTemp.createTempSync('s2_r5_mig');
    final old = await databaseFactoryFfi.openDatabase('${dir.path}/o.db');
    await old.execute(
      'CREATE TABLE role_permissions (role_id TEXT, permission_key TEXT, '
      'PRIMARY KEY (role_id, permission_key))',
    );
    await old.execute(
      'CREATE TABLE user_permission_overrides (user_id TEXT, '
      'permission_key TEXT, effect TEXT, PRIMARY KEY (user_id, permission_key))',
    );
    for (final k in [
      PermissionRegistry.salesDelete,
      PermissionRegistry.vouchersCreate,
      PermissionRegistry.salesRefund,
    ]) {
      await old.insert('role_permissions', {
        'role_id': 'r',
        'permission_key': k,
      });
    }
    await old.insert('user_permission_overrides', {
      'user_id': 'u',
      'permission_key': PermissionRegistry.salesCreate,
      'effect': 'grant',
    });
    await DatabaseHelper.ensureStage2Permissions(old);
    final keys = (await old.query(
      'role_permissions',
    )).map((r) => r['permission_key']).toSet();
    expect(keys, contains(PermissionRegistry.salesApplyDeposit));
    expect(keys, isNot(contains(PermissionRegistry.salesOverrideCreditLimit)));
    expect(keys, isNot(contains(PermissionRegistry.expensesManageCategories)));
    final ov = (await old.query(
      'user_permission_overrides',
    )).map((r) => r['permission_key']).toSet();
    expect(
      ov,
      containsAll([
        PermissionRegistry.shiftsOpen,
        PermissionRegistry.shiftsClose,
      ]),
    );
    await old.close();
    dir.deleteSync(recursive: true);
  });

  test('stocktake: a user who entered counts cannot approve them', () async {
    final svc = StocktakeService.instance;
    await helper.setStocktakeApprovalSettings(
      required: true,
      allowSelfApproval: false,
    );
    const perms = {
      PermissionRegistry.stocktakeManage,
      PermissionRegistry.stocktakeFinalize,
      PermissionRegistry.stockAdjust,
      PermissionRegistry.productsView,
    };
    final session = SessionManager.instance;
    session.setSessionForTesting(user('counter'), permissions: perms);
    final s = await svc.startSession();
    final item = (await svc.getItems(s.id!)).single;
    await svc.recordCount(item.id!, 7);
    session.setSessionForTesting(user('submitter'), permissions: perms);
    await svc.submitSession(s.id!);
    session.setSessionForTesting(user('counter'), permissions: perms);
    await expectLater(
      svc.approveSession(s.id!, confirmed: true),
      throwsA(
        isA<StocktakeApprovalException>().having(
          (e) => e.code,
          'code',
          StocktakeApprovalException.selfApproval,
        ),
      ),
    );
    expect((await helper.getProductById(pid))!.stockQuantity, 10);
    session.setSessionForTesting(user('checker'), permissions: perms);
    await svc.approveSession(s.id!, confirmed: true);
    expect((await helper.getProductById(pid))!.stockQuantity, 7);
  });

  test('editing a draft invoice to issued is refused with a legacy linked '
      'receipt', () async {
    final cust = (await helper.getContactById(
      await helper.insertContact(const Contact(name: 'c', type: 'customer')),
    ))!;
    final draft = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      contact: cust,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 1,
          price: 100,
          productId: pid,
          taxable: false,
        ),
      ],
      date: day,
      isDraft: true,
    );
    await db.insert(
      'documents',
      {
        ...Document(
          type: 'payment_receipt',
          documentNumber: 'R-LEGACY',
          date: day,
          contactId: cust.id,
          relatedDocumentId: draft,
          subtotal: 40,
          discount: 0,
          taxRate: 0,
          taxAmount: 0,
          total: 40,
          paid: 40,
          remaining: 0,
          paymentMethod: 'cash',
        ).toMap(),
      }..remove('id'),
    );
    final doc = (await helper.getDocumentById(draft))!;
    final items = await helper.getDocumentItems(draft);
    await expectLater(
      helper.updateDocumentWithItems(
        doc.copyWith(status: DocumentStatus.issued),
        items,
        contact: cust,
      ),
      throwsA(
        isA<CustomerDepositException>().having(
          (e) => e.code,
          'code',
          CustomerDepositException.draftInvoiceReceipt,
        ),
      ),
    );
    expect((await helper.getDocumentById(draft))!.status, DocumentStatus.draft);
  });

  test(
    'credit-limit alert: prefilter + deposits, cached until data changes',
    () async {
      final over = await helper.insertContact(
        const Contact(name: 'o', type: 'customer'),
      );
      await helper.setContactCreditLimit(over, 50);
      final c = (await helper.getContactById(over))!;
      await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        contact: c,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: 1,
            price: 100,
            productId: pid,
            taxable: false,
          ),
        ],
        date: day,
        overrideCreditLimit: true,
      );
      int credit(List<BusinessAlert> a) => a
          .where((x) => x.type == BusinessAlertType.creditLimitExceeded)
          .fold(0, (s, x) => s + x.count);
      expect(credit(await BusinessAlertsService.instance.compute()), 1);
      await helper.setContactCreditLimit(over, 500);
      expect(credit(await BusinessAlertsService.instance.compute()), 0);
    },
  );
}
