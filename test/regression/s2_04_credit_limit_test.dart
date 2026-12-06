// S2-04: customer credit limit (contacts.credit_limit, v40). Enforced in the
// database transaction on issued credit invoices: warn (default, audited) or
// block (setting) with an audited override permission. Returns reduce the
// open balance. Journal and stock are unaffected by the check itself.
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
import 'package:warqatek/services/access/access_admin_service.dart';
import 'package:warqatek/services/access/access_guard.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/auth_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;
  late Business business;
  late Contact customer;
  late int pid;
  late AppUser clerk;
  final day = DateTime(2026, 5, 10);

  const clerkPerms = {
    PermissionRegistry.salesView,
    PermissionRegistry.salesCreate,
    PermissionRegistry.salesEdit,
    PermissionRegistry.salesReturn,
    PermissionRegistry.contactsManage,
  };

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s204');
    AuthService.useCompute = false;
    AuthService.testingIterations = 50;
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    AuthService.resetDeviceThrottle();
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_04');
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
    final cid = await helper.insertContact(
      const Contact(name: 'c', type: 'customer'),
    );
    await helper.setContactCreditLimit(cid, 1500);
    customer = (await helper.getContactById(cid))!;

    final owner = AppUser(
      id: AccessDao.ownerUserId,
      workspaceId: AccessDao.defaultWorkspaceId,
      username: 'owner',
      displayName: 'Owner',
      roleId: AccessDao.ownerRoleId,
      isOwner: true,
      isActive: true,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    final role = await AccessAdminService.instance.createRole(
      name: 'Clerk',
      permissions: clerkPerms,
      actor: owner,
      db: db,
    );
    clerk = await AccessAdminService.instance.createUser(
      username: 'clerk',
      displayName: 'Clerk',
      roleId: role.id,
      password: 'Password123!',
      actor: owner,
      db: db,
    );
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> asClerk(Set<String> extra) async {
    await db.rawInsert(
      "INSERT OR REPLACE INTO app_settings (key, value) VALUES ('multi_user_enabled', '1')",
    );
    SessionManager.instance.setMultiUserEnabledForTesting(true);
    SessionManager.instance.setSession(clerk, {...clerkPerms, ...extra});
  }

  Future<int> invoice(
    int qty, {
    double paid = 0,
    bool draft = false,
    bool override = false,
  }) => DocumentService.createDocument(
    type: 'invoice',
    business: business,
    contact: customer,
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
    date: day,
    isDraft: draft,
    strictStock: true,
    overrideCreditLimit: override,
  );

  Future<int> count(String sql) async =>
      ((await db.rawQuery(sql)).first.values.first as num).toInt();
  Future<double> stock() async =>
      (await helper.getProductById(pid))!.stockQuantity;
  Future<List<String>> audits(String action) async => [
    for (final r in await db.query(
      'audit_log',
      where: 'action = ?',
      whereArgs: [action],
    ))
      '${r['details']}',
  ];

  test('v40 migration: column added once, data kept, no limit', () async {
    final dir = Directory.systemTemp.createTempSync('s2_04_mig');
    final old = await databaseFactoryFfi.openDatabase('${dir.path}/o.db');
    await old.execute(
      'CREATE TABLE contacts (id INTEGER PRIMARY KEY, name TEXT NOT NULL)',
    );
    await old.insert('contacts', {'name': 'a'});
    for (var i = 0; i < 2; i++) {
      await DatabaseHelper.ensureCreditLimitColumn(old);
    }
    final row = (await old.query('contacts')).single;
    expect(row['name'], 'a');
    expect(row.containsKey('credit_limit'), isTrue);
    expect(row['credit_limit'], isNull);
    await old.close();
    dir.deleteSync(recursive: true);
    // no-op without the table
    final mem = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await DatabaseHelper.ensureCreditLimitColumn(mem);
    await mem.close();
  });

  test('warn mode (default): over-limit sale allowed and audited; '
      'paid part and fully paid sales do not count', () async {
    expect(await helper.isCreditLimitBlocking(), isFalse);
    await invoice(10); // 1000 credit
    expect(await audits('credit_limit_exceeded_warning'), isEmpty);
    await invoice(6, paid: 100); // +500 -> exactly 1500, not over
    expect(await audits('credit_limit_exceeded_warning'), isEmpty);
    await invoice(5, paid: 500); // fully paid: adds nothing
    expect(await audits('credit_limit_exceeded_warning'), isEmpty);
    final id = await invoice(1); // +100 -> 1600 > 1500
    expect(await helper.getDocumentById(id), isNotNull);
    final w = await audits('credit_limit_exceeded_warning');
    expect(w, hasLength(1));
    expect(w.single, contains('limit=1500'));
    expect(w.single, contains('open_balance=1500'));
  });

  test('block mode: refused with nothing written (doc, stock, journal); '
      'override needs the permission and is audited', () async {
    await helper.setCreditLimitBlocking(true);
    await invoice(10);
    final docs = await count('SELECT COUNT(*) FROM documents');
    final je = await count('SELECT COUNT(*) FROM journal_entries');
    final mv = await count('SELECT COUNT(*) FROM stock_movements');
    final st = await stock();

    await asClerk({});
    await expectLater(
      invoice(6),
      throwsA(
        isA<CreditLimitExceededException>()
            .having((e) => e.limit, 'limit', 1500)
            .having((e) => e.openBalance, 'open', 1000)
            .having((e) => e.addedCredit, 'added', 600),
      ),
    );
    await expectLater(
      invoice(6, override: true),
      throwsA(isA<PermissionDeniedException>()),
    );
    expect(await count('SELECT COUNT(*) FROM documents'), docs);
    expect(await count('SELECT COUNT(*) FROM journal_entries'), je);
    expect(await count('SELECT COUNT(*) FROM stock_movements'), mv);
    expect(await stock(), st);

    await asClerk({PermissionRegistry.salesOverrideCreditLimit});
    final id = await invoice(6, override: true);
    final doc = (await helper.getDocumentById(id))!;
    final o = await audits('credit_limit_override');
    expect(o, hasLength(1));
    expect(o.single, contains(doc.documentNumber));
    expect(o.single, contains('limit=1500'));
    expect(await stock(), st - 6, reason: 'stock moves as usual');
  });

  test('block mode: returns reduce the open balance', () async {
    await helper.setCreditLimitBlocking(true);
    final inv = await invoice(10); // 1000 open
    await expectLater(invoice(6), throwsA(isA<CreditLimitExceededException>()));
    final itemId =
        (await db.query(
              'document_items',
              where: 'document_id = ?',
              whereArgs: [inv],
            )).single['id']
            as int;
    await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: inv,
      lines: [ReturnLineInput(originalItemId: itemId, quantity: 4)],
      date: day,
    );
    // open 600 + 600 = 1200 <= 1500
    await invoice(6);
  });

  test('block mode: issuing a draft and edits that add credit are checked; '
      'edits adding none are not', () async {
    await invoice(14); // 1400 open
    await helper.setCreditLimitBlocking(true);
    final draft = await invoice(2, draft: true);
    await expectLater(
      DocumentService.issueDocument(draft, strictStock: true),
      throwsA(isA<CreditLimitExceededException>()),
    );
    expect((await helper.getDocumentById(draft))!.status, 'draft');

    // Lower the limit below the current balance: a harmless edit still works.
    await helper.setContactCreditLimit(customer.id!, 1000);
    final first = (await helper.getDocumentsByContact(
      customer.id!,
    )).firstWhere((d) => d.status != 'draft');
    Future<void> edit(int qty) => DocumentService.updateDocument(
      documentId: first.id!,
      type: 'invoice',
      business: business,
      contact: customer,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: qty.toDouble(),
          price: 100,
          productId: pid,
          taxable: false,
        ),
      ],
      date: day,
      notes: 'edited',
      strictStock: true,
    );
    await edit(14); // same total
    await edit(13); // less credit
    await expectLater(edit(15), throwsA(isA<CreditLimitExceededException>()));
    expect((await helper.getDocumentById(first.id!))!.total, 1300);
  });

  test(
    'limit is permission-gated and never cleared by a contact save',
    () async {
      await asClerk({});
      await expectLater(
        helper.setContactCreditLimit(customer.id!, 10),
        throwsA(isA<PermissionDeniedException>()),
      );
      await helper.updateContact(customer.copyWith(name: 'renamed'));
      expect((await helper.getContactById(customer.id!))!.creditLimit, 1500);
      await asClerk({PermissionRegistry.contactsSetCreditLimit});
      await helper.setContactCreditLimit(customer.id!, null);
      expect((await helper.getContactById(customer.id!))!.creditLimit, isNull);
      final changes = await audits('credit_limit_changed');
      expect(changes.last, contains('1500.0->none'));
      expect(
        () => helper.setContactCreditLimit(customer.id!, -1),
        throwsArgumentError,
      );
      expect(
        AccessGuard.can(PermissionRegistry.salesOverrideCreditLimit),
        isFalse,
      );
    },
  );
}
