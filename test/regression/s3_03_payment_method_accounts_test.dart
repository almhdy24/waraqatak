// S3-03: account per payment method (effective-dated by recorded_at).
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
import 'package:warqatek/services/accounting/chart_of_accounts_service.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/accounting/journal_repair_service.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
import 'package:warqatek/services/accounting/payment_account_service.dart';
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
    AuditService.instance.setTestingDeviceId('test-device-s303');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_03');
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

  Future<int> balance(String code) async {
    final r = await db.rawQuery(
      'SELECT COALESCE(SUM(debit_minor - credit_minor), 0) b '
      'FROM journal_lines WHERE account_code = ?',
      [code],
    );
    return (r.first['b'] as num).toInt();
  }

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

  Matcher coa(String c) =>
      throwsA(isA<ChartOfAccountsException>().having((e) => e.code, 'code', c));

  test('v52 migration on an old payment_methods table: additive, '
      'idempotent, legacy defaults', () async {
    final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await o.execute(
      'CREATE TABLE payment_methods (id INTEGER PRIMARY KEY, key TEXT UNIQUE, '
      'label_ar TEXT, label_en TEXT)',
    );
    for (final k in ['cash', 'bankak', 'my_custom']) {
      await o.insert('payment_methods', {
        'key': k,
        'label_ar': k,
        'label_en': k,
      });
    }
    await DatabaseHelper.ensurePaymentMethodAccounts(o);
    await DatabaseHelper.ensurePaymentMethodAccounts(o);
    final rows = {
      for (final r in await o.query('payment_methods'))
        r['key']: r['account_code'],
    };
    expect(rows, {'cash': '1110', 'bankak': '1120', 'my_custom': '1120'});
    expect(await o.query('payment_method_account_history'), isEmpty);
    await o.close();
  });

  test('mapping applies to documents recorded after the change only; '
      'parity zero drift; repair sees nothing; cancel reverses on the '
      'original account', () async {
    final before = await invoice(100, 'bankak');
    expect(await balance('1120'), 10000);

    await ChartOfAccountsService.addAccount(
      code: '1125',
      nameAr: 'بنكك',
      nameEn: 'Bankak',
      type: AccountType.asset,
    );
    await PaymentAccountService.setAccount('bankak', '1125');
    expect(
      (await db.query(
        'payment_methods',
        where: "key = 'bankak'",
      )).single['account_code'],
      '1125',
    );
    final audit = await db.query(
      'audit_log',
      where: 'action = ?',
      whereArgs: ['payment_method_account_changed'],
    );
    expect(audit.single['details'], contains('from=1120 to=1125'));

    // New invoice paid by Bankak -> 1125; the old one stays on 1120.
    final after = await invoice(40, 'bankak');
    expect(await balance('1125'), 4000);
    expect(await balance('1120'), 10000);
    // A receipt recorded now (on the old invoice? fully paid) -> on the new
    // invoice's remaining balance: new document -> 1125.
    await DocumentService.recordPayment(
      documentId: after,
      amount: 10,
      paymentMethod: 'bankak',
    );
    expect(await balance('1125'), 5000);
    // Cash is unaffected.
    await invoice(5, 'cash');
    expect(await balance('1110'), 500);

    await JournalBackfillService.verifyParity(executor: db);
    final report = await JournalRepairService.dryRun(db);
    expect(report.diffs.where((d) => !d.costOnly), isEmpty);

    // Cancelling the pre-change invoice reverses on 1120 (append-only).
    await DocumentService.cancelDocument(before);
    expect(await balance('1120'), 0);
    expect(await balance('1125'), 5000);
    await JournalBackfillService.verifyParity(executor: db);

    // Derived ledger (reports) shows the user account with its own name.
    final book = await LedgerService.load(forceDerived: true);
    final tb = AccountingReports.trialBalance(book.entries);
    expect(tb.rows.where((r) => r.account.code == '1125').single.balance, 50.0);

    // Remapping back affects only later documents.
    await PaymentAccountService.setAccount('bankak', '1120');
    await invoice(20, 'bankak');
    expect(await balance('1120'), 2000);
    expect(await balance('1125'), 5000);
    await JournalBackfillService.verifyParity(executor: db);
  });

  test('validation, permission and deactivation guard', () async {
    await expectLater(
      PaymentAccountService.setAccount('bankak', '4100'),
      coa(ChartOfAccountsException.notMoneyAccount),
    );
    await expectLater(
      PaymentAccountService.setAccount('bankak', '1130'),
      coa(ChartOfAccountsException.notMoneyAccount),
    );
    await expectLater(
      PaymentAccountService.setAccount('nope', '1110'),
      coa(ChartOfAccountsException.notFound),
    );
    await ChartOfAccountsService.addAccount(
      code: '1126',
      nameAr: 'ف',
      nameEn: 'Fawry',
      type: AccountType.asset,
    );
    await PaymentAccountService.setAccount('fawry', '1126');
    await expectLater(
      ChartOfAccountsService.setAccountActive('1126', active: false),
      coa(ChartOfAccountsException.inUse),
    );
    await PaymentAccountService.setAccount('fawry', '1120');
    await ChartOfAccountsService.setAccountActive('1126', active: false);
    await expectLater(
      PaymentAccountService.setAccount('fawry', '1126'),
      coa(ChartOfAccountsException.notMoneyAccount),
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
      permissions: {PermissionRegistry.paymentMethodsManage},
    );
    await expectLater(
      PaymentAccountService.setAccount('cash', '1120'),
      throwsA(isA<PermissionDeniedException>()),
    );
  });

  test('backup round-trip keeps the history; an old backup without it '
      'restores the legacy mapping', () async {
    await ChartOfAccountsService.addAccount(
      code: '1125',
      nameAr: 'ب',
      nameEn: 'B',
      type: AccountType.asset,
    );
    await PaymentAccountService.setAccount('bankak', '1125');
    await invoice(30, 'bankak');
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
    expect(await db.query('payment_method_account_history'), hasLength(1));
    // Genuine stamps survive a restore made right after recording.
    expect(
      (await db.query('documents')).every((d) => d['recorded_at'] != null),
      isTrue,
    );
    expect(await balance('1125'), 3000);
    await JournalBackfillService.verifyParity(executor: db);

    final data = jsonMap['data'] as Map<String, dynamic>;
    data.remove('payment_method_account_history');
    data['payment_methods'] = [
      for (final m in (data['payment_methods'] as List).cast<Map>())
        {
          for (final e in m.entries)
            if (e.key != 'account_code') e.key: e.value,
        },
    ];
    // Older backup rows have no recorded_at: they must stay NULL (legacy
    // rule), not be stamped with the restore time.
    data['documents'] = [
      for (final d in (data['documents'] as List).cast<Map>())
        {
          for (final e in d.entries)
            if (e.key != 'recorded_at') e.key: e.value,
        },
    ];
    expect(
      await BackupService.restoreFromJsonMap(
        jsonMap,
        createSafetyBackup: false,
      ),
      isTrue,
    );
    db = await helper.database;
    expect(await db.query('payment_method_account_history'), isEmpty);
    expect((await db.query('documents')).map((d) => d['recorded_at']).toSet(), {
      null,
    });
    expect(
      (await db.query(
        'payment_methods',
        where: "key = 'bankak'",
      )).single['account_code'],
      '1120',
    );
  });
}
