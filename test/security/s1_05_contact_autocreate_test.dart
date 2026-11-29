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
import 'package:warqatek/services/access/access_admin_service.dart';
import 'package:warqatek/services/access/access_guard.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/auth_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late Database db;
  late AppUser ownerUser;
  late AppUser authorizedUser;
  late AppUser unauthorizedUser;
  late Business testBusiness;
  late Contact testCustomer;

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir = Directory.systemTemp.createTempSync('s1_05');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    AuditService.instance.setTestingDeviceId('test-device-s105');
    AuthService.useCompute = false;
    AuthService.testingIterations = 50;
    SessionManager.enableInactivityTimer = false;
  });

  tearDownAll(() async {
    SessionManager.enableInactivityTimer = true;
    try {
      await DatabaseHelper.instance.closeDatabase();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  setUp(() async {
    AuthService.resetDeviceThrottle();
    SessionManager.instance.resetForTesting();
    await DatabaseHelper.instance.closeDatabase();

    final runDir = Directory.systemTemp.createTempSync('s1_05_run_');
    await databaseFactory.setDatabasesPath(runDir.path);
    db = await DatabaseHelper.instance.database;

    ownerUser = AppUser(
      id: AccessDao.ownerUserId,
      workspaceId: AccessDao.defaultWorkspaceId,
      username: 'owner',
      displayName: 'Owner User',
      roleId: AccessDao.ownerRoleId,
      isOwner: true,
      isActive: true,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );

    // Create a role WITH paymentsRecord
    final authorizedRole = await AccessAdminService.instance.createRole(
      name: 'Authorized Role',
      permissions: {
        PermissionRegistry.salesView,
        PermissionRegistry.salesCreate,
        PermissionRegistry.contactsManage,
      },
      actor: ownerUser,
      db: db,
    );

    // Create a role WITHOUT paymentsRecord (sales/purchase/vouchers only)
    final unauthorizedRole = await AccessAdminService.instance.createRole(
      name: 'Unauthorized Role',
      permissions: {
        PermissionRegistry.salesView,
        PermissionRegistry.salesCreate,
        PermissionRegistry.purchasesView,
        PermissionRegistry.purchasesCreate,
        PermissionRegistry.vouchersCreate,
        PermissionRegistry.salesCancel,
      },
      actor: ownerUser,
      db: db,
    );

    authorizedUser = await AccessAdminService.instance.createUser(
      username: 'auth_user',
      displayName: 'Authorized User',
      roleId: authorizedRole.id,
      password: 'Password123!',
      actor: ownerUser,
      db: db,
    );

    unauthorizedUser = await AccessAdminService.instance.createUser(
      username: 'unauth_user',
      displayName: 'Unauthorized User',
      roleId: unauthorizedRole.id,
      password: 'Password123!',
      actor: ownerUser,
      db: db,
    );

    // Setup base business and contact as system
    await AccessGuard.runAsSystem(() async {
      await DatabaseHelper.instance.insertBusiness(
        const Business(
          name: 'Test Business',
          ownerName: 'Test Owner',
          phone: '123456789',
          address: 'Khartoum',
          currencyCode: 'SDG',
        ),
      );
      testBusiness = (await DatabaseHelper.instance.getFirstBusiness())!;

      final custId = await DatabaseHelper.instance.insertContact(
        const Contact(name: 'Test Customer', type: 'customer'),
      );
      testCustomer = (await DatabaseHelper.instance.getContactById(custId))!;

      // Create an issued invoice with balance 1000 SDG
      await DocumentService.createDocument(
        type: 'invoice',
        business: testBusiness,
        contact: testCustomer,
        items: [
          DocumentItemInput(
            description: 'Item 1',
            quantity: 1,
            price: 1000,
            taxable: false,
          ),
        ],
        paid: 0,
        paymentMethod: 'cash',
      );
    });

    // Enable multi-user mode
    await db.rawInsert('''
      INSERT INTO app_settings (key, value) VALUES ('multi_user_enabled', '1')
      ON CONFLICT(key) DO UPDATE SET value = '1'
    ''');
    SessionManager.instance.resetForTesting();
    await SessionManager.instance.init();
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await DatabaseHelper.instance.closeDatabase();
  });

  group('S1-05: contact auto-creation requires contacts.manage', () {
    DocumentItemInput item() => DocumentItemInput(
      description: 'Item',
      quantity: 1,
      price: 10,
      taxable: false,
    );

    test(
      'create/update with a NEW contact is denied without the permission',
      () async {
        SessionManager.instance.setSession(unauthorizedUser, {
          PermissionRegistry.salesView,
          PermissionRegistry.salesCreate,
          PermissionRegistry.salesEdit,
        });
        expect(AccessGuard.can(PermissionRegistry.contactsManage), isFalse);
        final before = (await db.rawQuery(
          'SELECT COUNT(*) c FROM contacts',
        )).first['c'];

        await expectLater(
          DocumentService.createDocument(
            type: 'invoice',
            business: testBusiness,
            contact: const Contact(name: 'Sneaky', type: 'customer'),
            items: [item()],
          ),
          throwsA(isA<PermissionDeniedException>()),
        );
        expect(
          (await db.rawQuery('SELECT COUNT(*) c FROM contacts')).first['c'],
          before,
        );

        // existing contact is still fine
        await DocumentService.createDocument(
          type: 'invoice',
          business: testBusiness,
          contact: testCustomer,
          items: [item()],
        );
      },
    );

    test('allowed with the permission', () async {
      SessionManager.instance.setSession(authorizedUser, {
        PermissionRegistry.salesView,
        PermissionRegistry.salesCreate,
        PermissionRegistry.contactsManage,
      });
      await DocumentService.createDocument(
        type: 'invoice',
        business: testBusiness,
        contact: const Contact(name: 'Legit', type: 'customer'),
        items: [item()],
      );
      expect(
        (await db.rawQuery(
          "SELECT COUNT(*) c FROM contacts WHERE name='Legit'",
        )).first['c'],
        1,
      );
    });
  });
}
