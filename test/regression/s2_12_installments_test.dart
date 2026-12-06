// S2-12: installment plans on credit invoices (v46). Equal split with the
// remainder on the last installment (minor units), payments through the
// normal flow settle the oldest installment first (derived, no journal
// change), overdue detection feeds the alerts, permissions + audit.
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
import 'package:warqatek/models/installment.dart';
import 'package:warqatek/services/access/access_error.dart';
import 'package:warqatek/services/access/access_seeder.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/business_alerts_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/installment_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  final svc = InstallmentService.instance;
  late Directory tempDir;
  late Database db;
  late Business business;
  late Contact customer;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s212');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_12');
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
    final cid = await helper.insertContact(
      const Contact(name: 'c', type: 'customer'),
    );
    customer = (await helper.getContactById(cid))!;
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> creditInvoice(
    double amount, {
    DateTime? date,
    bool draft = false,
  }) => DocumentService.createDocument(
    type: 'invoice',
    business: business,
    contact: customer,
    items: [
      DocumentItemInput(
        description: 'service',
        quantity: 1,
        price: amount,
        taxable: false,
      ),
    ],
    date: date ?? DateTime(2026, 1, 10),
    isDraft: draft,
  );

  Future<int> journalCount() async =>
      (await db.rawQuery(
            'SELECT COUNT(*) AS n FROM journal_entries',
          )).first['n']
          as int;

  group('InstallmentScheduler', () {
    test('equal split, remainder on the last installment', () {
      final s = InstallmentScheduler.generate(
        total: 100,
        count: 3,
        firstDue: DateTime(2026, 1, 31),
        frequency: InstallmentFrequency.monthly,
      );
      expect(s.map((e) => e.amount), [33.33, 33.33, 33.34]);
      expect(s.map((e) => e.due), [
        DateTime(2026, 1, 31),
        DateTime(2026, 2, 28),
        DateTime(2026, 3, 31),
      ]);
      final k = InstallmentScheduler.generate(
        total: 10,
        count: 3,
        firstDue: DateTime(2026, 1, 1),
        frequency: InstallmentFrequency.weekly,
        digits: 3,
      );
      expect(k.map((e) => e.amount), [3.333, 3.333, 3.334]);
      expect(k.last.due, DateTime(2026, 1, 15));
    });

    test('invalid count / frequency refused', () {
      for (final c in [0, 121]) {
        expect(
          () => InstallmentScheduler.generate(
            total: 100,
            count: c,
            firstDue: DateTime(2026),
            frequency: InstallmentFrequency.monthly,
          ),
          throwsA(isA<InstallmentException>()),
        );
      }
      expect(
        () => InstallmentScheduler.generate(
          total: 0.02,
          count: 3,
          firstDue: DateTime(2026),
          frequency: InstallmentFrequency.monthly,
        ),
        throwsA(isA<InstallmentException>()),
      );
      expect(
        () => InstallmentScheduler.generate(
          total: 100,
          count: 2,
          firstDue: DateTime(2026),
          frequency: 'daily',
        ),
        throwsA(isA<InstallmentException>()),
      );
    });
  });

  test(
    'v46 migration on an old DB: idempotent, one active plan per invoice, '
    'permission granted to roles and overrides holding apply_deposit',
    () async {
      final dir = Directory.systemTemp.createTempSync('s2_12_mig');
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
        'permission_key': PermissionRegistry.salesApplyDeposit,
      });
      await old.insert('role_permissions', {
        'role_id': 'sp',
        'permission_key': PermissionRegistry.salesCreate,
      });
      await old.insert('user_permission_overrides', {
        'user_id': 'u1',
        'permission_key': PermissionRegistry.salesApplyDeposit,
        'effect': 'deny',
      });
      for (var i = 0; i < 2; i++) {
        await helper.upgradeTablesForTest(old, 45, 46);
      }
      final roles = await old.query(
        'role_permissions',
        where: 'permission_key = ?',
        whereArgs: [PermissionRegistry.installmentsManage],
      );
      expect(roles.map((r) => r['role_id']), ['acc']);
      final ov = await old.query(
        'user_permission_overrides',
        where: 'permission_key = ?',
        whereArgs: [PermissionRegistry.installmentsManage],
      );
      expect(ov.single['effect'], 'deny');
      Map<String, Object?> plan(String status) => {
        'document_id': 7,
        'total_amount': 10.0,
        'installment_count': 1,
        'first_due_date': '2026-01-01',
        'status': status,
        'created_at': '2026-01-01T00:00:00.000',
      };
      await old.insert('installment_plans', plan('active'));
      await expectLater(
        old.insert('installment_plans', plan('active')),
        throwsA(isA<DatabaseException>()),
      );
      await old.update('installment_plans', {'status': 'cancelled'});
      await old.insert('installment_plans', plan('active'));
      expect(await old.query('installment_plans'), hasLength(2));
      await old.close();
      dir.deleteSync(recursive: true);
    },
  );

  test('plan on a credit invoice; payments settle the oldest installment; '
      'overdue derived; journal untouched; audited', () async {
    final inv = await creditInvoice(300);
    final before = await journalCount();
    final planId = await svc.createPlan(
      documentId: inv,
      count: 3,
      firstDueDate: DateTime(2026, 2, 10),
    );
    expect(await journalCount(), before);
    expect(
      await db.query(
        'audit_log',
        where: 'action = ?',
        whereArgs: ['installment_plan_created'],
      ),
      hasLength(1),
    );
    final rows = await db.query(
      'installments',
      where: 'plan_id = ?',
      whereArgs: [planId],
      orderBy: 'seq',
    );
    expect(rows.map((r) => r['due_date']), [
      '2026-02-10',
      '2026-03-10',
      '2026-04-10',
    ]);
    expect(rows.map((r) => r['amount']), [100.0, 100.0, 100.0]);

    // Duplicate refused.
    await expectLater(
      svc.createPlan(
        documentId: inv,
        count: 2,
        firstDueDate: DateTime(2026, 3),
      ),
      throwsA(
        isA<InstallmentException>().having(
          (e) => e.code,
          'code',
          InstallmentException.alreadyHasPlan,
        ),
      ),
    );

    await DocumentService.recordPayment(documentId: inv, amount: 150);
    final now = DateTime(2026, 3, 20); // two installments due
    final d = (await svc.getPlanForDocument(inv, now: now))!;
    expect(d.installments.map((v) => v.paid), [100.0, 50.0, 0.0]);
    expect(d.installments.map((v) => v.status), [
      InstallmentStatus.paid,
      InstallmentStatus.overdue,
      InstallmentStatus.pending,
    ]);
    expect(await svc.countOverdue(now: now), 1);
    expect(await svc.countOverdue(now: DateTime(2026, 5, 1)), 2);
    expect(await svc.countOverdue(now: DateTime(2026, 2, 1)), 0);
    final due = await svc.getDueInstallments(now: now);
    expect(due.first.view.status, InstallmentStatus.overdue);
    expect(due.first.view.outstanding, 50);
    expect(due, hasLength(2));

    // Alert feed.
    final alerts = await BusinessAlertsService.instance.compute(now: now);
    expect(
      alerts
          .where((a) => a.type == BusinessAlertType.overdueInstallments)
          .single
          .count,
      1,
    );

    // Paying the rest settles everything.
    await DocumentService.recordPayment(documentId: inv, amount: 150);
    final paid = (await svc.getPlanForDocument(inv, now: now))!;
    expect(
      paid.installments.every((v) => v.status == InstallmentStatus.paid),
      isTrue,
    );
    expect(await svc.countOverdue(now: DateTime(2027)), 0);
  });

  test(
    'plan covers the balance at creation; cancel plan / cancel invoice',
    () async {
      final inv = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        contact: customer,
        items: [
          DocumentItemInput(
            description: 's',
            quantity: 1,
            price: 100,
            taxable: false,
          ),
        ],
        paid: 40,
        date: DateTime(2026, 1, 10),
      );
      final planId = await svc.createPlan(
        documentId: inv,
        count: 3,
        firstDueDate: DateTime(2026, 1, 10),
        frequency: InstallmentFrequency.weekly,
      );
      final d = (await svc.getPlanForDocument(inv, now: DateTime(2026, 1, 1)))!;
      expect(d.plan.totalAmount, 60);
      expect(d.installments.map((v) => v.installment.amount), [20, 20, 20]);
      expect(d.installments.map((v) => v.paid), [0, 0, 0]);

      await svc.cancelPlan(planId);
      await expectLater(
        svc.cancelPlan(planId),
        throwsA(isA<InstallmentException>()),
      );
      final c = (await svc.getPlanForDocument(inv))!;
      expect(c.plan.isActive, isFalse);
      expect(
        c.installments.every((v) => v.status == InstallmentStatus.cancelled),
        isTrue,
      );
      expect((await helper.getDocumentById(inv))!.paid, 40);

      // New plan allowed after cancelling; cancelling the invoice voids it.
      await svc.createPlan(
        documentId: inv,
        count: 2,
        firstDueDate: DateTime(2026, 1, 10),
      );
      expect(await svc.countOverdue(now: DateTime(2026, 6)), 2);
      await DocumentService.cancelDocument(inv);
      expect(await svc.countOverdue(now: DateTime(2026, 6)), 0);
      expect(
        (await svc.getPlanForDocument(inv))!.installments.map((v) => v.status),
        everyElement(InstallmentStatus.cancelled),
      );
    },
  );

  test('eligibility, date and permission checks', () async {
    final draft = await creditInvoice(100, draft: true);
    final paidInv = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      contact: customer,
      items: [
        DocumentItemInput(
          description: 's',
          quantity: 1,
          price: 50,
          taxable: false,
        ),
      ],
      paid: 50,
      date: DateTime(2026, 1, 10),
    );
    for (final id in [draft, paidInv]) {
      await expectLater(
        svc.createPlan(
          documentId: id,
          count: 2,
          firstDueDate: DateTime(2026, 2),
        ),
        throwsA(
          isA<InstallmentException>().having(
            (e) => e.code,
            'code',
            InstallmentException.notEligible,
          ),
        ),
      );
    }
    final inv = await creditInvoice(100);
    await expectLater(
      svc.createPlan(
        documentId: inv,
        count: 2,
        firstDueDate: DateTime(2026, 1, 9),
      ),
      throwsA(
        isA<InstallmentException>().having(
          (e) => e.code,
          'code',
          InstallmentException.invalidDate,
        ),
      ),
    );

    final user = AppUser(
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
      user,
      permissions: {
        PermissionRegistry.salesView,
        PermissionRegistry.salesCreate,
      },
    );
    await expectLater(
      svc.createPlan(
        documentId: inv,
        count: 2,
        firstDueDate: DateTime(2026, 2),
      ),
      throwsA(isA<PermissionDeniedException>()),
    );
    expect(await db.query('installment_plans'), isEmpty);
    SessionManager.instance.setSessionForTesting(
      user,
      permissions: {PermissionRegistry.salesView},
    );
    expect(
      (await BusinessAlertsService.instance.compute(
        now: DateTime(2027),
      )).where((a) => a.type == BusinessAlertType.overdueInstallments),
      isEmpty,
    );
    SessionManager.instance.resetForTesting();
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateAccountant,
      ),
      contains(PermissionRegistry.installmentsManage),
    );
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateSalesperson,
      ),
      isNot(contains(PermissionRegistry.installmentsManage)),
    );
  });
}
