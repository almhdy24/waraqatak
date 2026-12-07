// S2-14: post-dated cheques (v48). Pending = memo only; clearing records a
// real payment through the normal flow (linked document or FIFO), in the
// same transaction (journal parity holds); bounce/cancel touch no money;
// period lock, permissions, alerts, audit.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/cheque.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/services/access/access_error.dart';
import 'package:warqatek/services/access/access_seeder.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/business_alerts_service.dart';
import 'package:warqatek/services/cheque_service.dart';
import 'package:warqatek/services/document_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  final svc = ChequeService.instance;
  late Directory tempDir;
  late Database db;
  late Business business;
  late Contact customer;
  late Contact supplier;
  final today = DateTime.now();
  final day = DateTime(today.year, today.month, today.day);

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s214');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_14');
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
    customer = (await helper.getContactById(
      await helper.insertContact(const Contact(name: 'c', type: 'customer')),
    ))!;
    supplier = (await helper.getContactById(
      await helper.insertContact(const Contact(name: 's', type: 'supplier')),
    ))!;
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> doc(String type, double amount, {int daysAgo = 5}) =>
      DocumentService.createDocument(
        type: type,
        business: business,
        contact: type == 'purchase' ? supplier : customer,
        items: [
          DocumentItemInput(
            description: 'service',
            quantity: 1,
            price: amount,
            taxable: false,
          ),
        ],
        date: day.subtract(Duration(days: daysAgo)),
      );

  Future<int> count(String table) async =>
      (await db.rawQuery('SELECT COUNT(*) AS n FROM $table')).first['n'] as int;

  Matcher code(String c) =>
      throwsA(isA<ChequeException>().having((e) => e.code, 'code', c));

  test('v48 migration on an old DB: idempotent, permission granted to '
      'vouchers.create roles and overrides', () async {
    final dir = Directory.systemTemp.createTempSync('s2_14_mig');
    final old = await databaseFactoryFfi.openDatabase('${dir.path}/o.db');
    await old.execute(
      'CREATE TABLE role_permissions (role_id TEXT, permission_key TEXT, '
      'PRIMARY KEY (role_id, permission_key))',
    );
    await old.execute(
      'CREATE TABLE user_permission_overrides (user_id TEXT, '
      'permission_key TEXT, effect TEXT, PRIMARY KEY (user_id, permission_key))',
    );
    await old.insert('role_permissions', {
      'role_id': 'acc',
      'permission_key': PermissionRegistry.vouchersCreate,
    });
    await old.insert('role_permissions', {
      'role_id': 'sp',
      'permission_key': PermissionRegistry.paymentsRecord,
    });
    await old.insert('user_permission_overrides', {
      'user_id': 'u1',
      'permission_key': PermissionRegistry.vouchersCreate,
      'effect': 'grant',
    });
    for (var i = 0; i < 2; i++) {
      await helper.upgradeTablesForTest(old, 47, 48);
    }
    expect(
      (await old.query(
        'role_permissions',
        where: 'permission_key = ?',
        whereArgs: [PermissionRegistry.chequesManage],
      )).map((r) => r['role_id']),
      ['acc'],
    );
    expect(
      (await old.query(
        'user_permission_overrides',
        where: 'permission_key = ?',
        whereArgs: [PermissionRegistry.chequesManage],
      )).single['effect'],
      'grant',
    );
    expect(await old.query('cheques'), isEmpty);
    await old.close();
    dir.deleteSync(recursive: true);
  });

  test('received cheque linked to an invoice: pending writes no money; '
      'clearing records a bank receipt; parity holds', () async {
    final inv = await doc('invoice', 300);
    final journalBefore = await count('journal_entries');
    final paymentsBefore = await count('document_payments');
    final id = await svc.addCheque(
      direction: ChequeDirection.received,
      contactId: customer.id!,
      chequeNumber: ' CH-77 ',
      bankName: 'Bank of Khartoum',
      amount: 200,
      dueDate: day.add(const Duration(days: 3)),
      documentId: inv,
    );
    expect(await count('journal_entries'), journalBefore);
    expect(await count('document_payments'), paymentsBefore);
    expect((await helper.getDocumentById(inv))!.paid, 0);
    expect(await svc.countDue(now: today), 0);
    expect(await svc.countDue(now: today, withinDays: 3), 1);

    await expectLater(svc.clearCheque(id), code(ChequeException.notDueYet));
    final at = day.add(const Duration(days: 3, hours: 10));
    expect(await svc.countDue(now: at), 1);
    final receipts = await svc.clearCheque(id, now: at);
    final receipt = (await helper.getDocumentById(receipts.single))!;
    expect(receipt.type, 'payment_receipt');
    expect(receipt.paymentMethod, ChequeService.clearingMethod);
    expect(receipt.reference, 'CH-77');
    expect(receipt.total, 200);
    final invoice = (await helper.getDocumentById(inv))!;
    expect(invoice.paid, 200);
    expect(invoice.remaining, 100);
    expect(await count('journal_entries'), greaterThan(journalBefore));
    await JournalBackfillService.verifyParity();
    final c = (await svc.list()).single;
    expect(c.status, ChequeStatus.cleared);
    expect(c.paymentDocumentIds, '${receipts.single}');
    expect(c.documentNumber, invoice.documentNumber);
    await expectLater(svc.clearCheque(id), code(ChequeException.notPending));
    await expectLater(svc.bounceCheque(id), code(ChequeException.notPending));
    expect(await svc.countDue(now: at), 0);
    for (final a in ['cheque_registered', 'cheque_cleared']) {
      expect(
        await db.query('audit_log', where: 'action = ?', whereArgs: [a]),
        hasLength(1),
      );
    }
  });

  test('unlinked cheque clears FIFO; over the open balance refused with '
      'nothing written; issued cheque pays a purchase', () async {
    final a = await doc('invoice', 100, daysAgo: 9);
    final b = await doc('invoice', 100, daysAgo: 4);
    final big = await svc.addCheque(
      direction: ChequeDirection.received,
      contactId: customer.id!,
      chequeNumber: '1',
      amount: 250,
      dueDate: day,
    );
    final docsBefore = await count('documents');
    await expectLater(
      svc.clearCheque(big),
      code(ChequeException.exceedsBalance),
    );
    expect(await count('documents'), docsBefore);
    expect((await svc.list()).single.status, ChequeStatus.pending);
    await svc.cancelCheque(big);

    final ok = await svc.addCheque(
      direction: ChequeDirection.received,
      contactId: customer.id!,
      chequeNumber: '2',
      amount: 150,
      dueDate: day,
    );
    expect(await svc.clearCheque(ok), hasLength(2));
    expect((await helper.getDocumentById(a))!.remaining, 0);
    expect((await helper.getDocumentById(b))!.remaining, 50);

    final p = await doc('purchase', 80);
    final issued = await svc.addCheque(
      direction: ChequeDirection.issued,
      contactId: supplier.id!,
      chequeNumber: 'S-1',
      amount: 80,
      dueDate: day,
      documentId: p,
    );
    final v = await svc.clearCheque(issued);
    expect((await helper.getDocumentById(v.single))!.type, 'expense_voucher');
    expect((await helper.getDocumentById(p))!.remaining, 0);
    await JournalBackfillService.verifyParity();

    // Wrong link direction refused at registration.
    await expectLater(
      svc.addCheque(
        direction: ChequeDirection.issued,
        contactId: supplier.id!,
        chequeNumber: 'x',
        amount: 1,
        dueDate: day,
        documentId: b,
      ),
      code(ChequeException.invalidDocument),
    );
  });

  test('bounce moves no money; period lock blocks clearing; alerts; '
      'permissions', () async {
    final inv = await doc('invoice', 100);
    final id = await svc.addCheque(
      direction: ChequeDirection.received,
      contactId: customer.id!,
      chequeNumber: 'B',
      amount: 100,
      dueDate: day,
      documentId: inv,
    );
    final alerts = await BusinessAlertsService.instance.compute();
    expect(
      alerts.where((x) => x.type == BusinessAlertType.chequesDue).single.count,
      1,
    );
    await helper.setBooksClosedThrough(day);
    await expectLater(svc.clearCheque(id), throwsA(isA<StateError>()));
    expect((await svc.list()).single.status, ChequeStatus.pending);
    expect(await count('document_payments'), 0);
    await helper.setBooksClosedThrough(null);

    await svc.bounceCheque(id, reason: 'insufficient funds');
    expect((await svc.list()).single.status, ChequeStatus.bounced);
    expect((await helper.getDocumentById(inv))!.paid, 0);
    expect(await count('document_payments'), 0);
    final audit = await db.query(
      'audit_log',
      where: 'action = ?',
      whereArgs: ['cheque_bounced'],
    );
    expect(audit.single['details'], contains('insufficient funds'));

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
    SessionManager.instance.setSessionForTesting(
      user('a'),
      permissions: {PermissionRegistry.paymentsRecord},
    );
    await expectLater(
      svc.addCheque(
        direction: ChequeDirection.received,
        contactId: customer.id!,
        chequeNumber: 'n',
        amount: 1,
        dueDate: day,
      ),
      throwsA(isA<PermissionDeniedException>()),
    );
    expect(
      (await BusinessAlertsService.instance.compute()).where(
        (x) => x.type == BusinessAlertType.chequesDue,
      ),
      isEmpty,
    );
    SessionManager.instance.setSessionForTesting(
      user('b'),
      permissions: {PermissionRegistry.chequesManage},
    );
    final c2 = await svc.addCheque(
      direction: ChequeDirection.received,
      contactId: customer.id!,
      chequeNumber: 'n2',
      amount: 10,
      dueDate: day,
    );
    await expectLater(
      svc.clearCheque(c2),
      throwsA(isA<PermissionDeniedException>()),
    );
    SessionManager.instance.resetForTesting();
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateSalesperson,
      ),
      isNot(contains(PermissionRegistry.chequesManage)),
    );
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateAccountant,
      ),
      contains(PermissionRegistry.chequesManage),
    );
  });
}
