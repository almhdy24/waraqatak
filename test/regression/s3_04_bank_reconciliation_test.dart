// S3-04: bank / wallet reconciliation (separate tables, never the journal).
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
import 'package:warqatek/services/access/access_error.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/bank_reconciliation_service.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/backup_service.dart';
import 'package:warqatek/services/document_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;
  late Business business;
  late int customer;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s304');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_04');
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
    customer = await helper.insertContact(
      const Contact(name: 'c', type: 'customer'),
    );
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    Accounts.setChart(const []);
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> invoice(double paid, String method) async =>
      DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [DocumentItemInput(description: 'svc', quantity: 1, price: 100)],
        discount: 0,
        paid: paid,
        paymentMethod: method,
        contact: await helper.getContactById(customer),
      );

  Matcher rec(String c) =>
      throwsA(isA<ReconciliationException>().having((e) => e.code, 'code', c));

  Future<int> journalCount() async =>
      ((await db.rawQuery(
                'SELECT (SELECT COUNT(*) FROM journal_entries) + '
                '(SELECT COUNT(*) FROM journal_lines) AS c',
              )).first['c']
              as num)
          .toInt();

  test('v54 migration on a seeded old DB: additive, idempotent, grant '
      'follows accounts.manage', () async {
    final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await o.execute(
      'CREATE TABLE role_permissions (role_id TEXT, permission_key TEXT, '
      'PRIMARY KEY (role_id, permission_key))',
    );
    await o.execute(
      'CREATE TABLE user_permission_overrides (user_id TEXT, '
      'permission_key TEXT, effect TEXT, PRIMARY KEY (user_id, permission_key))',
    );
    await o.insert('role_permissions', {
      'role_id': 'acct',
      'permission_key': PermissionRegistry.accountsManage,
    });
    await o.insert('role_permissions', {
      'role_id': 'sales',
      'permission_key': PermissionRegistry.salesCreate,
    });
    await DatabaseHelper.ensureBankReconciliation(o);
    await DatabaseHelper.ensureBankReconciliation(o);
    await DatabaseHelper.grantPermissionLike(
      o,
      PermissionRegistry.accountsReconcile,
      PermissionRegistry.accountsManage,
    );
    final grants = await o.query(
      'role_permissions',
      where: 'permission_key = ?',
      whereArgs: [PermissionRegistry.accountsReconcile],
    );
    expect(grants.map((r) => r['role_id']), ['acct']);
    for (final t in [
      'reconciliation_sessions',
      'reconciliation_statement_lines',
      'reconciliation_items',
    ]) {
      expect(await o.query(t), isEmpty);
    }
    await o.close();
    expect(DatabaseHelper.dbVersion, greaterThanOrEqualTo(54));
  });

  test('reconcile a bank account: tick, difference, finalize (no journal '
      'write), next session opens at previous statement, reopen latest only', () async {
    final inv1 = await invoice(60, 'bankak'); // 1120 +60
    await DocumentService.recordPayment(
      documentId: inv1,
      amount: 30,
      paymentMethod: 'bankak',
      reference: 'TRX-778',
    ); // 1120 +30
    await invoice(10, 'cash'); // 1110 only
    final journalBefore = await journalCount();

    final id = await BankReconciliationService.startSession(
      accountCode: '1120',
      statementDate: DateTime.now(),
      statementBalance: 90,
    );
    await expectLater(
      BankReconciliationService.startSession(
        accountCode: '1120',
        statementDate: DateTime.now(),
        statementBalance: 1,
      ),
      rec(ReconciliationException.openExists),
    );
    await expectLater(
      BankReconciliationService.startSession(
        accountCode: '4100',
        statementDate: DateTime.now(),
        statementBalance: 1,
      ),
      rec(ReconciliationException.invalidAccount),
    );

    var v = await BankReconciliationService.load(id);
    expect(v.transactions.map((t) => t.amountMinor).toList()..sort(), [
      3000,
      6000,
    ]);
    expect(v.bookMinor, 9000);
    expect(v.differenceMinor, 9000);
    expect(v.bookVsStatementMinor, 0);
    // The payment reference is shown on its transaction.
    expect(v.transactions.any((t) => t.label.contains('TRX-778')), isTrue);

    await BankReconciliationService.addStatementLine(
      id,
      date: DateTime.now(),
      amount: 60,
      reference: 'dep',
    );
    final (imported, skipped) =
        await BankReconciliationService.importStatementCsv(
          id,
          'date,amount,reference\n'
          '${DateTime.now().toIso8601String().substring(0, 10)},30,TRX-778\n'
          'bad,row,x\n',
        );
    expect((imported, skipped), (1, 2));

    // Only one tick: not balanced.
    final big = v.transactions.firstWhere((t) => t.amountMinor == 6000);
    await BankReconciliationService.setReconciled(id, big, reconciled: true);
    await expectLater(
      BankReconciliationService.finalize(id),
      rec(ReconciliationException.notBalanced),
    );
    for (final t in v.transactions) {
      await BankReconciliationService.setReconciled(id, t, reconciled: true);
    }
    v = await BankReconciliationService.load(id);
    expect(v.clearedMinor, 9000);
    expect(v.differenceMinor, 0);
    expect(v.statementLinesTotalMinor, 9000);
    await BankReconciliationService.finalize(id);
    expect(await journalCount(), journalBefore);
    await JournalBackfillService.verifyParity(executor: db);
    final audit = await db.query(
      'audit_log',
      where: 'action = ?',
      whereArgs: ['reconciliation_finalized'],
    );
    expect(audit.single['details'], contains('cleared_minor=9000'));
    await expectLater(
      BankReconciliationService.addStatementLine(
        id,
        date: DateTime.now(),
        amount: 1,
      ),
      rec(ReconciliationException.notOpen),
    );

    // Next statement: opening = 90, cleared items no longer listed.
    await invoice(5, 'bankak');
    final id2 = await BankReconciliationService.startSession(
      accountCode: '1120',
      statementDate: DateTime.now(),
      statementBalance: 95,
    );
    final v2 = await BankReconciliationService.load(id2);
    expect(v2.session.openingMinor, 9000);
    expect(v2.transactions.single.amountMinor, 500);
    // Cannot tick an item cleared by the finalized session.
    await expectLater(
      BankReconciliationService.setReconciled(
        id2,
        v.transactions.first,
        reconciled: true,
      ),
      rec(ReconciliationException.itemsChanged),
    );
    // Reopen: not the latest while a newer (open) session exists.
    await expectLater(
      BankReconciliationService.reopen(id),
      rec(ReconciliationException.notLatest),
    );
    await BankReconciliationService.setReconciled(
      id2,
      v2.transactions.single,
      reconciled: true,
    );
    await BankReconciliationService.finalize(id2);
    await expectLater(
      BankReconciliationService.reopen(id),
      rec(ReconciliationException.notLatest),
    );
    await BankReconciliationService.reopen(id2);
    expect((await BankReconciliationService.load(id2)).session.isOpen, isTrue);
    expect(
      await db.query(
        'audit_log',
        where: 'action = ?',
        whereArgs: ['reconciliation_reopened'],
      ),
      hasLength(1),
    );
    expect(await journalCount(), greaterThan(journalBefore));
  });

  test('a ticked transaction cancelled afterwards blocks finalize', () async {
    final inv = await invoice(0, 'bankak');
    final rid = await DocumentService.recordPayment(
      documentId: inv,
      amount: 40,
      paymentMethod: 'bankak',
    );
    final id = await BankReconciliationService.startSession(
      accountCode: '1120',
      statementDate: DateTime.now(),
      statementBalance: 40,
    );
    final v = await BankReconciliationService.load(id);
    await BankReconciliationService.setReconciled(
      id,
      v.transactions.single,
      reconciled: true,
    );
    await DocumentService.cancelDocument(rid);
    final v2 = await BankReconciliationService.load(id);
    expect(v2.changedKeys, hasLength(1));
    await expectLater(
      BankReconciliationService.finalize(id),
      rec(ReconciliationException.itemsChanged),
    );
  });

  test('permission enforced; backup round-trip keeps reconciliations', () async {
    await invoice(20, 'bankak');
    final id = await BankReconciliationService.startSession(
      accountCode: '1120',
      statementDate: DateTime.now(),
      statementBalance: 20,
    );
    final jsonMap =
        jsonDecode(await BackupService.buildBackupJsonForTest())
            as Map<String, dynamic>;
    expect(
      await BackupService.restoreFromJsonMap(
        jsonMap,
        createSafetyBackup: false,
      ),
      isTrue,
    );
    db = await helper.database;
    expect(
      (await db.query('reconciliation_sessions')).single['id'],
      id,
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
      permissions: {PermissionRegistry.accountsManage},
    );
    await expectLater(
      BankReconciliationService.load(id),
      throwsA(isA<PermissionDeniedException>()),
    );
    await expectLater(
      BankReconciliationService.finalize(id),
      throwsA(isA<PermissionDeniedException>()),
    );
  });
}
