// S2-R4: review fixes for customer deposit application (S2-06/S2-07):
// deposit must exist on the application date, invoice date edits keep the
// application ordering, receipts on draft invoices refused (parity), base
// currency eligibility, prefill rounding, v45 permission + index migration.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/models/document_payment.dart';
import 'package:warqatek/models/document_status.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/auth_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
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
    AuditService.instance.setTestingDeviceId('test-device-s2r4');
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
    tempDir = Directory.systemTemp.createTempSync('s2_r4');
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

  Future<int> receiptOn(DateTime d, double amount) =>
      helper.insertDocumentWithItems(
        Document(
          type: 'payment_receipt',
          documentNumber: 'REC-${DateTime.now().microsecondsSinceEpoch}',
          date: d,
          contactId: cust.id,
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

  Matcher depositError(String code) => throwsA(
    isA<CustomerDepositException>().having((e) => e.code, 'code', code),
  );

  test('P1: a deposit dated after the application date cannot fund it; '
      'applying on or after the receipt date works', () async {
    final now = DateTime.now();
    // Receipt dated next week (post-dated): not yet a deposit today.
    await receiptOn(now.add(const Duration(days: 7)), 100);
    final inv = await DocumentService.createDocument(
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
      date: now,
      strictStock: true,
    );
    expect(await helper.getCustomerDepositBalance(cust.id!), 100);
    await expectLater(
      helper.applyCustomerDeposit(invoiceId: inv, amount: 50),
      depositError(CustomerDepositException.exceedsBalance),
    );
    expect(
      await db.query(
        'document_payments',
        where: 'payment_origin = ?',
        whereArgs: [PaymentOrigin.depositApplied],
      ),
      isEmpty,
      reason: 'refused application rolled back',
    );
    // Applying on/after the receipt date is fine.
    await helper.applyCustomerDeposit(
      invoiceId: inv,
      amount: 50,
      date: now.add(const Duration(days: 8)),
    );
    await JournalBackfillService.verifyParity();
  });

  test('P2: invoice date cannot move after one of its applications', () async {
    await deposit(500);
    final inv = await invoice(2);
    await helper.applyCustomerDeposit(invoiceId: inv, amount: 100);
    Future<void> edit(DateTime d) => DocumentService.updateDocument(
      documentId: inv,
      type: 'invoice',
      business: business,
      contact: cust,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 2,
          price: 100,
          productId: pid,
          taxable: false,
        ),
      ],
      paid: 100,
      date: d,
      strictStock: true,
    );
    await expectLater(
      edit(DateTime.now().add(const Duration(days: 30))),
      depositError(CustomerDepositException.invoiceDateAfterDeposit),
    );
    await edit(day); // unchanged date still fine
    await JournalBackfillService.verifyParity();
  });

  test('receipt on a draft invoice refused; legacy one blocks issuing '
      '(journal/derived parity)', () async {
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
      strictStock: true,
    );
    Document linked() => Document(
      type: 'payment_receipt',
      documentNumber: 'R-L',
      date: day,
      contactId: cust.id,
      relatedDocumentId: draft,
      currencyCode: 'SDG',
      subtotal: 40,
      discount: 0,
      taxRate: 0,
      taxAmount: 0,
      total: 40,
      paid: 40,
      remaining: 0,
      status: DocumentStatus.issued,
      paymentMethod: 'cash',
    );
    await expectLater(
      helper.insertDocumentWithItems(linked(), []),
      depositError(CustomerDepositException.draftInvoiceReceipt),
    );
    // Legacy row (written before this fix): issuing the draft is refused.
    await db.insert('documents', {
      ...linked().toMap(),
      'document_number': 'R-LEGACY',
    });
    await expectLater(
      helper.issueDocument(draft),
      depositError(CustomerDepositException.draftInvoiceReceipt),
    );
    expect((await helper.getDocumentById(draft))!.status, DocumentStatus.draft);
  });

  test('UI: base-currency eligibility and minor-unit prefill', () async {
    await deposit(100);
    final doc = (await helper.getDocumentById(await invoice(2)))!;
    expect(ApplyDepositDialog.eligible(doc, baseCurrency: 'SDG'), isTrue);
    expect(ApplyDepositDialog.eligible(doc, baseCurrency: 'USD'), isFalse);
    expect(ApplyDepositDialog.eligible(doc, baseCurrency: null), isFalse);
    // 3-decimal currency: never rounds above balance or remaining.
    expect(ApplyDepositDialog.prefillAmount(10.0049, 20, 3), 10.004);
    expect(ApplyDepositDialog.prefillAmount(10.0049, 20, 2), 10.0);
    expect(ApplyDepositDialog.prefillAmount(30, 12.345, 3), 12.345);
    expect(ApplyDepositDialog.prefillAmount(-1, 5, 2), 0);
  });

  test('DocumentPayment.toMap keeps reverses_payment_id', () {
    final p = DocumentPayment(
      documentId: 1,
      amount: -5,
      date: day,
      paymentOrigin: PaymentOrigin.depositReversal,
      reversesPaymentId: 7,
    );
    expect(
      DocumentPayment.fromMap({...p.toMap(), 'id': 1}).reversesPaymentId,
      7,
    );
  });

  test('v45 migration: index + new permissions granted to matching roles '
      '(once, idempotent)', () async {
    final dir = Directory.systemTemp.createTempSync('s2_r4_mig');
    final old = await databaseFactoryFfi.openDatabase('${dir.path}/o.db');
    await old.execute(
      'CREATE TABLE document_payments (id INTEGER PRIMARY KEY, '
      'reverses_payment_id INTEGER)',
    );
    await old.execute(
      'CREATE TABLE role_permissions (role_id TEXT, permission_key TEXT, '
      'PRIMARY KEY (role_id, permission_key))',
    );
    for (final r in [
      ('cashier', PermissionRegistry.salesCreate),
      ('acct', PermissionRegistry.salesRefund),
      ('acct', PermissionRegistry.reportsViewFinancials),
      ('boss', PermissionRegistry.salesDelete),
      ('boss', PermissionRegistry.contactsDelete),
    ]) {
      await old.insert('role_permissions', {
        'role_id': r.$1,
        'permission_key': r.$2,
      });
    }
    for (var i = 0; i < 2; i++) {
      await DatabaseHelper.ensureDepositReversalIndex(old);
      await DatabaseHelper.ensureStage2Permissions(old);
    }
    final idx = await old.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='index' "
      "AND name='idx_document_payments_reverses'",
    );
    expect(idx, hasLength(1));
    Future<Set<String>> perms(String role) async => (await old.query(
      'role_permissions',
      where: 'role_id = ?',
      whereArgs: [role],
    )).map((r) => r['permission_key'] as String).toSet();
    expect(
      await perms('cashier'),
      containsAll([
        PermissionRegistry.shiftsOpen,
        PermissionRegistry.shiftsClose,
      ]),
    );
    expect(
      await perms('cashier'),
      isNot(contains(PermissionRegistry.salesApplyDeposit)),
    );
    expect(
      await perms('acct'),
      containsAll([
        PermissionRegistry.salesApplyDeposit,
        PermissionRegistry.shiftsViewAll,
      ]),
    );
    expect(await perms('boss'), contains(PermissionRegistry.contactsSetCreditLimit));
    // S2-R5: least privilege, the sensitive override is no longer derived
    // from sales.delete (owners grant it explicitly).
    expect(
      await perms('boss'),
      isNot(contains(PermissionRegistry.salesOverrideCreditLimit)),
    );
    await old.close();
    dir.deleteSync(recursive: true);
  });
}
