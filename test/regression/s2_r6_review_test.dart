// S2-R6: review fixes for the Stage 2 tail (shift clock, payment edits,
// cheques, installments, VAT list with returns, price history growth).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/cheque.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/models/installment.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/business_reporting_service.dart';
import 'package:warqatek/services/cheque_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/installment_service.dart';
import 'package:warqatek/services/price_history_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;
  late Business business;
  late int customer;
  final now = DateTime.now();
  final day = DateTime(now.year, now.month, now.day);

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s2r6');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_r6');
    await databaseFactory.setDatabasesPath(tempDir.path);
    db = await helper.database;
    await helper.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '0912345678',
        address: 'a',
        taxRate: 10,
        taxesEnabled: true,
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
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> invoice({double paid = 0, String method = 'cash'}) async =>
      DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [
          DocumentItemInput(
            description: 's',
            quantity: 1,
            price: 100,
            taxable: false,
          ),
        ],
        paid: paid,
        paymentMethod: method,
        contact: await helper.getContactById(customer),
      );

  test('P1: shift window uses the recorded_at clock (Dart local time '
      'ahead of SQLite localtime still counts the sale)', () async {
    final shift = await helper.openCashShift(openingCash: 0);
    // Simulate a device where Dart's local time is 2 h ahead of SQLite's.
    await db.update(
      'cash_shifts',
      {
        'opened_at': DateTime.now()
            .add(const Duration(hours: 2))
            .toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [shift],
    );
    await invoice(paid: 40);
    expect((await helper.computeCashShiftTotals(shift)).cashIn, 40);
    await helper.closeCashShift(shift, countedCash: 40);
    final row = (await db.query(
      'cash_shifts',
      where: 'id = ?',
      whereArgs: [shift],
    )).single;
    expect(row['closed_recorded_at'], isNotNull);
    expect(row['expected_cash'], 40);
  });

  test('P2: editing an upfront payment amount re-stamps it into the '
      'current shift', () async {
    final id = await invoice(paid: 10);
    // Recorded long before the shift.
    await db.update(
      'document_payments',
      {'recorded_at': '2000-01-01T00:00:00.000'},
      where: 'document_id = ?',
      whereArgs: [id],
    );
    final shift = await helper.openCashShift(openingCash: 0);
    final d = (await helper.getDocumentById(id))!;
    await DocumentService.updateDocument(
      documentId: id,
      type: 'invoice',
      business: business,
      contact: await helper.getContactById(customer),
      items: [
        DocumentItemInput(
          description: 's',
          quantity: 1,
          price: 100,
          taxable: false,
        ),
      ],
      paid: 30,
      paymentMethod: d.paymentMethod,
    );
    expect((await helper.computeCashShiftTotals(shift)).cashIn, 30);
  });

  test('cheques: linked document must be open and in base currency; '
      'payment errors mapped', () async {
    final paid = await invoice(paid: 100);
    Matcher code(String c) =>
        throwsA(isA<ChequeException>().having((e) => e.code, 'code', c));
    await expectLater(
      ChequeService.instance.addCheque(
        direction: ChequeDirection.received,
        contactId: customer,
        chequeNumber: '1',
        amount: 10,
        dueDate: day,
        documentId: paid,
      ),
      code(ChequeException.invalidDocument),
    );
    final usd = await invoice();
    await db.update(
      'documents',
      {'currency_code': 'USD'},
      where: 'id = ?',
      whereArgs: [usd],
    );
    await expectLater(
      ChequeService.instance.addCheque(
        direction: ChequeDirection.received,
        contactId: customer,
        chequeNumber: '2',
        amount: 10,
        dueDate: day,
        documentId: usd,
      ),
      code(ChequeException.invalidDocument),
    );
    // Registered on an open invoice that is then paid in full: clearing
    // reports the balance problem (StateError no longer leaks).
    final open = await invoice();
    final c = await ChequeService.instance.addCheque(
      direction: ChequeDirection.received,
      contactId: customer,
      chequeNumber: '3',
      amount: 10,
      dueDate: day,
      documentId: open,
    );
    await DocumentService.recordPayment(documentId: open, amount: 100);
    await expectLater(
      ChequeService.instance.clearCheque(c),
      code(ChequeException.exceedsBalance),
    );
    // Cancelled meanwhile -> invalid document.
    final open2 = await invoice();
    final c2 = await ChequeService.instance.addCheque(
      direction: ChequeDirection.received,
      contactId: customer,
      chequeNumber: '4',
      amount: 10,
      dueDate: day,
      documentId: open2,
    );
    await DocumentService.cancelDocument(open2);
    await expectLater(
      ChequeService.instance.clearCheque(c2),
      code(ChequeException.invalidDocument),
    );
  });

  test(
    'installments: invoice total cannot change under an active plan',
    () async {
      final id = await invoice();
      await InstallmentService.instance.createPlan(
        documentId: id,
        count: 2,
        firstDueDate: day.add(const Duration(days: 30)),
      );
      Future<void> edit(double price) async => DocumentService.updateDocument(
        documentId: id,
        type: 'invoice',
        business: business,
        contact: await helper.getContactById(customer),
        items: [
          DocumentItemInput(
            description: 'edited',
            quantity: 1,
            price: price,
            taxable: false,
          ),
        ],
        paymentMethod: 'cash',
      );
      await expectLater(
        edit(150),
        throwsA(
          isA<InstallmentException>().having(
            (e) => e.code,
            'code',
            'plan_blocks_edit',
          ),
        ),
      );
      expect((await helper.getDocumentById(id))!.total, 100);
      await edit(100); // same total: allowed
    },
  );

  test('VAT report lists returns when net-of-returns is on', () async {
    final id = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      items: [DocumentItemInput(description: 's', quantity: 2, price: 100)],
      contact: await helper.getContactById(customer),
    );
    final item = (await helper.getDocumentItems(id)).single;
    final ret = await DocumentService.createReturn(
      type: 'sales_return',
      originalDocumentId: id,
      lines: [ReturnLineInput(originalItemId: item.id!, quantity: 1)],
    );
    final from = day.subtract(const Duration(days: 1));
    final to = day.add(const Duration(days: 1));
    Future<List<int?>> listed() async =>
        (await BusinessReportingService.instance.getTaxDiscountSummary(
          from: from,
          to: to,
        )).documents.map((d) => d.id).toList();
    expect(await listed(), isNot(contains(ret)));
    await helper.setSetting('returns_in_reports_enabled', 'true');
    expect(await listed(), containsAll([id, ret]));
  });

  test('price history: automatic average-cost moves are not logged, '
      'explicit ones are; v53 replaces the trigger', () async {
    final pid = await ProductService.createProduct(
      name: 'p',
      salePrice: 100,
      purchasePrice: 60,
      stockQuantity: 0,
    );
    await DocumentService.createDocument(
      type: 'purchase',
      business: business,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 10,
          price: 50,
          productId: pid,
          taxable: false,
        ),
      ],
    );
    Future<int> avgRows() async => (await db.query(
      'price_history',
      where: "field = 'average_cost'",
    )).length;
    expect(await avgRows(), 0);
    await db.transaction(
      (txn) => PriceHistoryService.withContext(
        txn,
        source: 'manual',
        body: () => txn.update(
          'products',
          {'average_cost': 42.0},
          where: 'id = ?',
          whereArgs: [pid],
        ),
      ),
    );
    expect(await avgRows(), 1);
    final trg = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='trigger' "
      "AND name LIKE 'trg_products_history_average_cost%'",
    );
    expect(trg.map((r) => r['name']), [
      'trg_products_history_average_cost_explicit',
    ]);
  });
}
