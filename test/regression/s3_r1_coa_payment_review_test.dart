// S3-R1: review fixes for chart of accounts / payment accounts.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/chart_of_accounts_service.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/payment_account_service.dart';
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
    AuditService.instance.setTestingDeviceId('test-device-s3r1');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_r1');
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

  test('P1-2: changing only the payment method of an issued invoice with an '
      'upfront payment moves the payment row too (no parity drift)', () async {
    final id = await invoice(100, 'cash');
    expect(await balance('1110'), 10000);
    await DocumentService.updateDocument(
      documentId: id,
      type: 'invoice',
      business: business,
      contact: await helper.getContactById(customer),
      items: [DocumentItemInput(description: 'svc', quantity: 1, price: 100)],
      discount: 0,
      paid: 100,
      paymentMethod: 'bankak',
    );
    expect(await balance('1110'), 0);
    expect(await balance('1120'), 10000);
    final rows = await db.query(
      'document_payments',
      where: 'document_id = ?',
      whereArgs: [id],
    );
    expect(rows.single['payment_method'], 'bankak');
    await JournalBackfillService.verifyParity(executor: db);
  });

  test('P1-1: an account in the mapping history is in use; a mapped unused '
      'method is deleted with its history (re-created key starts legacy); '
      'unknown history accounts never break loading', () async {
    await ChartOfAccountsService.addAccount(
      code: '1127',
      nameAr: 'م',
      nameEn: 'M',
      type: AccountType.asset,
    );
    await helper.insertCustomPaymentMethod(
      key: 'mywallet',
      labelAr: 'م',
      labelEn: 'M',
    );
    await PaymentAccountService.setAccount('mywallet', '1127');
    await PaymentAccountService.setAccount('mywallet', '1120');
    // Mapped back away, still in the history: deleting it would orphan it.
    await expectLater(
      ChartOfAccountsService.deleteAccount('1127'),
      coa(ChartOfAccountsException.inUse),
    );
    final pm = (await db.query(
      'payment_methods',
      where: "key = 'mywallet'",
    )).single;
    await helper.deletePaymentMethod(pm['id'] as int);
    expect(
      await db.query(
        'payment_method_account_history',
        where: "method_key = 'mywallet'",
      ),
      isEmpty,
    );
    await helper.insertCustomPaymentMethod(
      key: 'mywallet',
      labelAr: 'م',
      labelEn: 'M',
    );
    final map = await PaymentAccountService.loadMap(db);
    expect(map.resolve('mywallet', '9999'), isNull);
    await ChartOfAccountsService.deleteAccount('1127');

    // A history row pointing at an unknown code (older data) falls back.
    await db.insert('payment_method_account_history', {
      'method_key': 'bankak',
      'account_code': '1999',
      'effective_at': '2000-01-01T00:00:00.000',
    });
    final m2 = await PaymentAccountService.loadMap(db);
    expect(m2.resolve('bankak', '2030-01-01')?.code, '1120');
  });

  test('P1-1: setAccount no-op check uses the history when account_code is '
      'NULL', () async {
    await ChartOfAccountsService.addAccount(
      code: '1128',
      nameAr: 'ن',
      nameEn: 'N',
      type: AccountType.asset,
    );
    await PaymentAccountService.setAccount('bankak', '1128');
    await db.rawUpdate(
      "UPDATE payment_methods SET account_code = NULL WHERE key = 'bankak'",
    );
    // Back to the legacy account must be a real change, not a no-op.
    await PaymentAccountService.setAccount('bankak', '1120');
    final h = await db.query(
      'payment_method_account_history',
      where: "method_key = 'bankak'",
      orderBy: 'id',
    );
    expect(h.map((r) => r['account_code']), ['1128', '1120']);
  });

  test('P2: verifyParity reports (does not crash on) an unknown journal '
      'account code', () async {
    await invoice(10, 'cash');
    await JournalBackfillService.verifyParity(executor: db);
    await db.execute('PRAGMA foreign_keys = OFF');
    final e = (await db.query('journal_entries', limit: 1)).single;
    await db.insert('journal_lines', {
      'entry_id': e['id'],
      'account_code': '1998',
      'debit_minor': 5,
      'credit_minor': 0,
    });
    await expectLater(
      JournalBackfillService.verifyParity(executor: db),
      throwsA(
        isA<StateError>().having((x) => x.message, 'message', contains('1998')),
      ),
    );
  });

  test('P2: a draft issued after a mapping change posts to the account in '
      'force at issue time (journal = derived)', () async {
    final id = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      items: [DocumentItemInput(description: 'svc', quantity: 1, price: 100)],
      paid: 60,
      paymentMethod: 'bankak',
      isDraft: true,
      contact: await helper.getContactById(customer),
    );
    await ChartOfAccountsService.addAccount(
      code: '1129',
      nameAr: 'ب',
      nameEn: 'B',
      type: AccountType.asset,
    );
    // Stamps have millisecond precision: make the change strictly later.
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await PaymentAccountService.setAccount('bankak', '1129');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await DocumentService.issueDocument(id);
    expect(await balance('1129'), 6000);
    expect(await balance('1120'), 0);
    await JournalBackfillService.verifyParity(executor: db);
  });
}
