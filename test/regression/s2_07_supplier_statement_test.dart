// S2-07: supplier statement mirrors the customer one (purchases, upfront
// payments, supplier payments incl. FIFO-allocated vouchers, purchase-return
// credits labelled as purchase returns, opening and running balance), PDF
// builds; the statement dialog path now loads payment rows (without them the
// legacy path counted an applied customer deposit twice and labelled return
// credits as initial payments).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/models/customer_statement.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/models/document_status.dart';
import 'package:warqatek/services/customer_statement_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/pdf/pdf_customer_statement_builder.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Business business;
  late Contact sup;
  late Contact cust;
  late int pid;
  final day1 = DateTime(2026, 3, 1);
  final day2 = DateTime(2026, 4, 1);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_07');
    await databaseFactory.setDatabasesPath(tempDir.path);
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
      purchasePrice: 50,
      stockQuantity: 0,
    );
    sup = (await helper.getContactById(
      await helper.insertContact(const Contact(name: 's', type: 'supplier')),
    ))!;
    cust = (await helper.getContactById(
      await helper.insertContact(const Contact(name: 'c', type: 'customer')),
    ))!;
  });

  tearDown(() async {
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> doc(
    String type,
    Contact c,
    int qty,
    DateTime date, {
    double paid = 0,
  }) => DocumentService.createDocument(
    type: type,
    business: business,
    contact: c,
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
    date: date,
    strictStock: false,
  );

  Future<CustomerStatement> dialogPath(Contact c, DateTime from) async {
    // Same calls as CustomerStatementDialog._loadData/_computeStatement.
    final docs = await helper.getDocumentsByContact(c.id!);
    final payments = await CustomerStatementService.loadPayments(
      docs,
      isSupplier: CustomerStatementService.isSupplierContact(c),
    );
    return CustomerStatementService.generateStatement(
      contact: c,
      documents: docs,
      payments: payments,
      isSupplier: CustomerStatementService.isSupplierContact(c),
      from: from,
      to: DateTime(2026, 12, 31),
    );
  }

  test('supplier statement: purchases, upfront, FIFO payment, purchase '
      'return credit; opening and running balance', () async {
    // Before the period: purchase 500, paid 100 upfront -> opening 400.
    await doc('purchase', sup, 5, day1, paid: 100);
    // In the period: purchase 1000, a FIFO supplier payment of 600 (spans
    // both purchases), a purchase return of 2 units (200 credit).
    final p2 = await doc('purchase', sup, 10, day2);
    final vouchers = await DocumentService.recordFifoPayment(
      contactId: sup.id!,
      isCustomer: false,
      amount: 600,
      paymentMethod: 'cash',
    );
    expect(vouchers, isNotEmpty);
    final items = await helper.getDocumentItems(p2);
    final ret = await DocumentService.createReturn(
      type: DocumentTypes.purchaseReturn,
      originalDocumentId: p2,
      lines: [ReturnLineInput(originalItemId: items.first.id!, quantity: 2)],
    );
    final retDoc = (await helper.getDocumentById(ret))!;

    final st = await dialogPath(sup, DateTime(2026, 3, 15));
    expect(st.isSupplier, isTrue);
    expect(st.openingBalance, closeTo(400, 0.001));
    expect(st.totalInvoiced, closeTo(1000, 0.001));
    expect(st.closingBalance, closeTo(400 + 1000 - 600 - 200, 0.001));
    // Same as what the business still owes on open purchases.
    final open = (await helper.getDocumentsByContact(sup.id!))
        .where(
          (d) => d.type == 'purchase' && d.status != DocumentStatus.cancelled,
        )
        .fold<double>(0, (s, d) => s + d.remaining);
    expect(st.closingBalance, closeTo(open, 0.001));

    final en = AppLocalizations('en');
    final labels = [
      for (final e in st.entries)
        PdfCustomerStatementBuilder.describeEntry(e, en, isSupplier: true),
    ];
    expect(labels, contains('Purchase Return #${retDoc.documentNumber}'));
    expect(labels.where((l) => l.startsWith('Supplier Payment #')), isNotEmpty);
    expect(
      labels.where((l) => l.startsWith('Purchase Invoice #')),
      hasLength(1),
    );
    var running = st.openingBalance;
    for (final e in st.entries) {
      running += e.debit - e.credit;
      expect(e.runningBalance, closeTo(running, 0.001));
    }

    final pdf = await PdfCustomerStatementBuilder.build(
      statement: st,
      business: business,
      l10n: AppLocalizations('ar'),
    );
    expect(pdf, isNotEmpty);

    // getStatementForContact gives the same supplier statement.
    final viaService = await CustomerStatementService.getStatementForContact(
      contactId: sup.id!,
      from: DateTime(2026, 3, 15),
      to: DateTime(2026, 12, 31),
    );
    expect(viaService.closingBalance, closeTo(st.closingBalance, 0.001));
    expect(viaService.isSupplier, isTrue);
  });

  test('customer statement dialog path: FIFO receipt counted once; '
      'sales return labelled; applied deposit counted once', () async {
    final inv = await doc('invoice', cust, 3, day1); // 300
    await DocumentService.recordFifoPayment(
      contactId: cust.id!,
      isCustomer: true,
      amount: 100,
      paymentMethod: 'cash',
    );
    final items = await helper.getDocumentItems(inv);
    final ret = await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: inv,
      lines: [ReturnLineInput(originalItemId: items.first.id!, quantity: 1)],
    );
    final st = await dialogPath(cust, DateTime(2026, 1, 1));
    expect(st.isSupplier, isFalse);
    expect(st.closingBalance, closeTo(100, 0.001));
    final en = AppLocalizations('en');
    final retNo = (await helper.getDocumentById(ret))!.documentNumber;
    expect(
      st.entries.map((e) => PdfCustomerStatementBuilder.describeEntry(e, en)),
      contains('Sales Return #$retNo'),
    );

    // S2-06 deposit applied to a new invoice: the legacy path (no payment
    // rows) counts the 200 applied twice.
    await DocumentService.recordFifoPayment(
      contactId: cust.id!,
      isCustomer: true,
      amount: 100,
      paymentMethod: 'cash',
    );
    await helper.insertDocumentWithItems(
      Document(
        type: 'payment_receipt',
        documentNumber: 'DEP-1',
        date: day2,
        contactId: cust.id,
        currencyCode: 'SDG',
        subtotal: 400,
        discount: 0,
        taxRate: 0,
        taxAmount: 0,
        total: 400,
        paid: 400,
        remaining: 0,
        status: DocumentStatus.issued,
        paymentMethod: 'cash',
      ),
      [],
    );
    final inv2 = await doc('invoice', cust, 5, day2); // 500
    await helper.applyCustomerDeposit(invoiceId: inv2, amount: 200);
    final st2 = await dialogPath(cust, DateTime(2026, 1, 1));
    expect(st2.closingBalance, closeTo(500 - 400, 0.001));
    final legacy = CustomerStatementService.generateStatement(
      contact: cust,
      documents: await helper.getDocumentsByContact(cust.id!),
      from: DateTime(2026, 1, 1),
      to: DateTime(2026, 12, 31),
    );
    expect(
      legacy.closingBalance,
      closeTo(100 - 200, 0.001),
      reason: 'documents the legacy-path defect the dialog no longer uses',
    );
  });
}
