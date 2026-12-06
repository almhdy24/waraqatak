// S2-06: applying customer deposits (2130) to invoices. Non-cash
// `deposit_applied` payment row + append-only journal entry Dr 2130 / Cr 1130
// (`deposit_application`, keyed by the payment row id); cancel = reversal
// row + journal reversal at the application date. Parity, repair, backfill,
// cash reports, statement, credit limit, guards, permission, period lock.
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
import 'package:warqatek/services/access/access_admin_service.dart';
import 'package:warqatek/services/access/access_error.dart';
import 'package:warqatek/services/access/access_seeder.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/auth_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/accounting/journal_repair_service.dart';
import 'package:warqatek/services/customer_statement_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';
import 'package:warqatek/widgets/apply_deposit_dialog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;
  late Business business;
  late Contact cust;
  late int pid;
  final day = DateTime(2026, 5, 10);

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s206');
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
    tempDir = Directory.systemTemp.createTempSync('s2_06');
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

  Future<int> deposit(double amount, {Contact? c}) =>
      helper.insertDocumentWithItems(
        Document(
          type: 'payment_receipt',
          documentNumber: 'REC-${DateTime.now().microsecondsSinceEpoch}',
          date: day,
          contactId: (c ?? cust).id,
          currencyCode: 'SDG',
          subtotal: amount,
          discount: 0,
          taxRate: 0,
          taxAmount: 0,
          total: amount,
          paid: amount,
          remaining: 0,
          status: DocumentStatus.issued,
          paymentMethod: 'cash',
        ),
        [],
      );

  Future<int> invoice(int qty, {double paid = 0}) =>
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
        date: day,
        strictStock: true,
      );

  Future<int> bal(String code, {int? contact}) async {
    final r = await db.rawQuery(
      'SELECT COALESCE(SUM(debit_minor),0) d, COALESCE(SUM(credit_minor),0) c '
      'FROM journal_lines WHERE account_code = ?'
      '${contact == null ? '' : ' AND contact_id = $contact'}',
      [code],
    );
    return (r.first['d'] as num).toInt() - (r.first['c'] as num).toInt();
  }

  Future<double> depositBalance() => helper.getCustomerDepositBalance(cust.id!);

  Future<void> invariants() async {
    await JournalBackfillService.verifyParity();
    final r = await db.rawQuery(
      "SELECT COALESCE(SUM(remaining),0) s FROM documents WHERE type = 'invoice' "
      "AND status NOT IN ('draft','cancelled')",
    );
    expect(await bal('1130'), ((r.first['s'] as num) * 100).round());
    // 2130 per customer (credit balance) == derivable unapplied deposits.
    expect(
      -await bal('2130', contact: cust.id),
      (await depositBalance() * 100).round(),
    );
    final pm = await db.rawQuery(
      "SELECT d.id, d.paid, COALESCE((SELECT SUM(amount) FROM document_payments p "
      "WHERE p.document_id=d.id),0) s FROM documents d WHERE d.type='invoice' "
      "AND d.status!='cancelled'",
    );
    for (final row in pm) {
      expect(((row['paid'] as num) - (row['s'] as num)).abs(), lessThan(0.005));
    }
    final rep = await JournalRepairService.dryRun(db);
    expect(rep.diffs, isEmpty, reason: 'repair sees no drift');
  }

  Future<double> cashIn() async {
    final r = await db.rawQuery(
      'SELECT COALESCE(SUM(dp.amount),0) s FROM document_payments dp '
      'WHERE ${DatabaseHelper.nonReturnPaymentSql}',
    );
    return (r.first['s'] as num).toDouble();
  }

  test('v42 migration: reverses_payment_id added once, rows kept', () async {
    final dir = Directory.systemTemp.createTempSync('s2_06_mig');
    final old = await databaseFactoryFfi.openDatabase('${dir.path}/o.db');
    await old.execute(
      'CREATE TABLE document_payments (id INTEGER PRIMARY KEY, '
      'document_id INTEGER NOT NULL, amount REAL NOT NULL, date TEXT NOT NULL, '
      'payment_origin TEXT)',
    );
    await old.insert('document_payments', {
      'document_id': 1,
      'amount': 5.0,
      'date': '2026-01-01',
      'payment_origin': 'upfront',
    });
    for (var i = 0; i < 2; i++) {
      await DatabaseHelper.ensureDepositReversalColumn(old);
    }
    final row = (await old.query('document_payments')).single;
    expect(row['amount'], 5.0);
    expect(row.containsKey('reverses_payment_id'), isTrue);
    expect(row['reverses_payment_id'], isNull);
    await old.close();
    dir.deleteSync(recursive: true);
    final mem = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await DatabaseHelper.ensureDepositReversalColumn(mem);
    await mem.close();
    expect(DatabaseHelper.dbVersion, greaterThanOrEqualTo(42));
  });

  test('apply: invoice settled, 2130 -> 1130 entry keyed by payment row, '
      'no cash, limits enforced, audited', () async {
    await deposit(500);
    expect(await depositBalance(), 500);
    expect(await bal('2130'), -50000);
    final inv = await invoice(10); // 1000 credit
    final cashBefore = await cashIn();

    await expectLater(
      helper.applyCustomerDeposit(invoiceId: inv, amount: 600),
      throwsA(
        isA<CustomerDepositException>().having(
          (e) => e.code,
          'code',
          CustomerDepositException.exceedsBalance,
        ),
      ),
    );
    await expectLater(
      helper.applyCustomerDeposit(invoiceId: inv, amount: 0),
      throwsA(isA<CustomerDepositException>()),
    );

    final pay = await helper.applyCustomerDeposit(invoiceId: inv, amount: 300);
    final d = (await helper.getDocumentById(inv))!;
    expect(d.paid, 300);
    expect(d.remaining, 700);
    expect(d.status, DocumentStatus.partiallyPaid);
    expect(await depositBalance(), 200);
    expect(await cashIn(), cashBefore, reason: 'applications are not cash');
    final e = await db.query(
      'journal_entries',
      where: 'source_type = ?',
      whereArgs: ['deposit_application'],
    );
    expect(e, hasLength(1));
    expect(e.single['source_id'], pay);
    expect(await bal('2130', contact: cust.id), -20000);
    expect(await bal('1130'), 70000);
    final audit = await db.query(
      'audit_log',
      where: 'action = ?',
      whereArgs: ['customer_deposit_applied'],
    );
    expect(audit, hasLength(1));
    await invariants();

    // Remaining cap: a second 200 fits the balance but a 900 invoice cap
    // check uses the invoice remaining.
    final small = await invoice(1); // 100
    await expectLater(
      helper.applyCustomerDeposit(invoiceId: small, amount: 150),
      throwsA(
        isA<CustomerDepositException>().having(
          (e) => e.code,
          'code',
          CustomerDepositException.exceedsRemaining,
        ),
      ),
    );
    await helper.applyCustomerDeposit(invoiceId: small, amount: 100);
    expect((await helper.getDocumentById(small))!.status, DocumentStatus.paid);
    expect(await depositBalance(), 100);
    await invariants();
  });

  test('cancel application: append-only reversal at the application date, '
      'balance restored, twice refused', () async {
    await deposit(500);
    final inv = await invoice(10);
    final pay = await helper.applyCustomerDeposit(invoiceId: inv, amount: 400);
    Future<int> entries() async =>
        ((await db.rawQuery(
                  'SELECT COUNT(*) c FROM journal_entries',
                )).first['c']
                as num)
            .toInt();
    final entriesBefore = await entries();
    await helper.cancelDepositApplication(pay);
    final d = (await helper.getDocumentById(inv))!;
    expect(d.paid, 0);
    expect(d.remaining, 1000);
    expect(await depositBalance(), 500);
    final rev = await db.query(
      'journal_entries',
      where: 'source_type = ? AND reverses_entry_id IS NOT NULL',
      whereArgs: ['deposit_application'],
    );
    expect(rev, hasLength(1));
    final orig = await db.query(
      'journal_entries',
      where: 'id = ?',
      whereArgs: [rev.single['reverses_entry_id']],
    );
    expect(rev.single['effective_date'], orig.single['effective_date']);
    expect(
      await entries(),
      entriesBefore + 1,
      reason: 'nothing updated/deleted, one reversal appended',
    );
    final revRow = await db.query(
      'document_payments',
      where: 'payment_origin = ?',
      whereArgs: [PaymentOrigin.depositReversal],
    );
    expect(revRow.single['reverses_payment_id'], pay);
    expect(revRow.single['amount'], -400);
    await expectLater(
      helper.cancelDepositApplication(pay),
      throwsA(
        isA<CustomerDepositException>().having(
          (e) => e.code,
          'code',
          CustomerDepositException.alreadyReversed,
        ),
      ),
    );
    await invariants();
  });

  test('invoice cancel returns applied deposits; receipt cancel refused '
      'while the deposit is in use', () async {
    final rec = await deposit(500);
    final inv = await invoice(10, paid: 100);
    await helper.applyCustomerDeposit(invoiceId: inv, amount: 300);
    await expectLater(
      DocumentService.cancelDocument(rec),
      throwsA(
        isA<CustomerDepositException>().having(
          (e) => e.code,
          'code',
          CustomerDepositException.depositInUse,
        ),
      ),
    );
    expect((await helper.getDocumentById(rec))!.status, DocumentStatus.issued);
    await invariants();

    await DocumentService.cancelDocument(inv);
    expect(await depositBalance(), 500);
    expect(await bal('2130', contact: cust.id), -50000);
    await invariants();

    await DocumentService.cancelDocument(rec);
    expect(await depositBalance(), 0);
    await invariants();
  });

  test(
    'invoice edit keeps applications; paid/contact change refused',
    () async {
      await deposit(500);
      final inv = await invoice(5); // 500
      await helper.applyCustomerDeposit(invoiceId: inv, amount: 200);
      Future<void> edit({
        required double paid,
        Contact? contact,
        int qty = 6,
      }) => DocumentService.updateDocument(
        documentId: inv,
        type: 'invoice',
        business: business,
        contact: contact ?? cust,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: qty.toDouble(),
            price: 100,
            productId: pid,
            taxable: false,
          ),
        ],
        discount: 0,
        paid: paid,
        paymentMethod: 'cash',
        strictStock: true,
      );
      await expectLater(
        edit(paid: 250),
        throwsA(
          isA<CustomerDepositException>().having(
            (e) => e.code,
            'code',
            CustomerDepositException.invoiceHasDeposits,
          ),
        ),
      );
      final other = (await helper.getContactById(
        await helper.insertContact(const Contact(name: 'o', type: 'customer')),
      ))!;
      await expectLater(
        edit(paid: 200, contact: other),
        throwsA(isA<CustomerDepositException>()),
      );
      await edit(paid: 200); // 600 total, deposit kept
      final d = (await helper.getDocumentById(inv))!;
      expect(d.total, 600);
      expect(d.paid, 200);
      expect(d.remaining, 400);
      expect(await depositBalance(), 300);
      await invariants();
    },
  );

  test('backfill rebuild reproduces deposit applications exactly', () async {
    await deposit(500);
    final inv = await invoice(10);
    final keep = await helper.applyCustomerDeposit(invoiceId: inv, amount: 150);
    final gone = await helper.applyCustomerDeposit(invoiceId: inv, amount: 100);
    await helper.cancelDepositApplication(gone);
    final before = {
      for (final c in ['1110', '1130', '2130', '4100']) c: await bal(c),
    };
    await JournalBackfillService.rebuildJournal();
    for (final c in before.keys) {
      expect(await bal(c), before[c], reason: c);
    }
    final e = await db.query(
      'journal_entries',
      where: 'source_type = ?',
      whereArgs: ['deposit_application'],
    );
    expect(e.map((r) => r['source_id']).toList(), [keep]);
    await invariants();
  });

  test('permission enforced in the DB layer; period lock honoured', () async {
    await deposit(500);
    final inv = await invoice(10);
    final pay = await helper.applyCustomerDeposit(
      invoiceId: inv,
      amount: 100,
      date: day,
    );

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
    const perms = {PermissionRegistry.salesView, PermissionRegistry.salesEdit};
    final role = await AccessAdminService.instance.createRole(
      name: 'Clerk',
      permissions: perms,
      actor: owner,
      db: db,
    );
    final clerk = await AccessAdminService.instance.createUser(
      username: 'clerk',
      displayName: 'Clerk',
      roleId: role.id,
      password: 'Password123!',
      actor: owner,
      db: db,
    );
    await db.rawInsert(
      "INSERT OR REPLACE INTO app_settings (key, value) VALUES ('multi_user_enabled', '1')",
    );
    SessionManager.instance.setMultiUserEnabledForTesting(true);
    SessionManager.instance.setSession(clerk, perms);
    await expectLater(
      helper.applyCustomerDeposit(invoiceId: inv, amount: 50),
      throwsA(isA<PermissionDeniedException>()),
    );
    await expectLater(
      helper.cancelDepositApplication(pay),
      throwsA(isA<PermissionDeniedException>()),
    );
    SessionManager.instance.resetForTesting();

    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateAccountant,
      ),
      contains(PermissionRegistry.salesApplyDeposit),
    );
    expect(
      PermissionRegistry.allKeys,
      contains(PermissionRegistry.salesApplyDeposit),
    );

    await helper.setBooksClosedThrough(day);
    await expectLater(helper.cancelDepositApplication(pay), throwsStateError);
    await expectLater(
      helper.applyCustomerDeposit(invoiceId: inv, amount: 50, date: day),
      throwsStateError,
    );
    expect((await helper.getDocumentById(inv))!.paid, 100);
  });

  test('statement: application moves no balance; credit limit nets '
      'unapplied deposits', () async {
    await deposit(500);
    final inv = await invoice(10);
    final pay = await helper.applyCustomerDeposit(invoiceId: inv, amount: 300);
    await helper.cancelDepositApplication(pay);
    await helper.applyCustomerDeposit(invoiceId: inv, amount: 200);
    final st = await CustomerStatementService.getStatementForContact(
      contactId: cust.id!,
      from: DateTime(2026, 1, 1),
      to: DateTime(2026, 12, 31),
    );
    expect(st.entries.where((e) => e.isAdjustment), isEmpty);
    expect(st.closingBalance, closeTo(500, 0.001));

    await helper.setContactCreditLimit(cust.id!, 1000);
    // open = 800 remaining - 300 unapplied deposit = 500
    final s = await helper.checkCreditLimit(cust.id!, 500);
    expect(s.openBalance, 500);
    expect(s.exceeded, isFalse);
    expect((await helper.checkCreditLimit(cust.id!, 501)).exceeded, isTrue);
  });

  test('UI eligibility: issued customer invoice with a balance due', () async {
    await deposit(100);
    final inv = await invoice(2);
    expect(
      ApplyDepositDialog.eligible(
        (await helper.getDocumentById(inv))!,
        baseCurrency: 'SDG',
      ),
      isTrue,
    );
    await helper.applyCustomerDeposit(invoiceId: inv, amount: 100);
    await DocumentService.recordPayment(documentId: inv, amount: 100);
    expect(
      ApplyDepositDialog.eligible(
        (await helper.getDocumentById(inv))!,
        baseCurrency: 'SDG',
      ),
      isFalse,
      reason: 'fully paid',
    );
    final rec = (await helper.getDocumentsByContact(
      cust.id!,
    )).firstWhere((d) => d.type == 'payment_receipt');
    expect(ApplyDepositDialog.eligible(rec, baseCurrency: 'SDG'), isFalse);
  });
}
