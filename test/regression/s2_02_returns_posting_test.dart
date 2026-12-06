// S2-02: journal posting rules for returns, settlement against the original,
// refunds, cancellation (append-only reversal + stock re-reversal), parity.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/models/document_status.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/accounting/journal_repair_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DatabaseHelper.instance;
  late Directory tempDir;
  late Business business;
  late int pid;
  late Contact cust;
  late Contact sup;
  final day = DateTime(2026, 5, 10);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await db.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_02');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await db.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '0912345678',
        address: 'a',
        taxRate: 10,
        taxesEnabled: true,
        pricesIncludeTax: false,
        currencyCode: 'SDG',
      ),
    );
    business = (await db.getFirstBusiness())!;
    pid = await ProductService.createProduct(
      name: 'p',
      salePrice: 100,
      purchasePrice: 60,
      stockQuantity: 10,
    );
    cust = (await db.getContactById(
      await db.insertContact(const Contact(name: 'c', type: 'customer')),
    ))!;
    sup = (await db.getContactById(
      await db.insertContact(const Contact(name: 's', type: 'supplier')),
    ))!;
  });

  tearDown(() async {
    await db.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> bal(String code) async {
    final r = await (await db.database).rawQuery(
      'SELECT COALESCE(SUM(debit_minor),0) d, COALESCE(SUM(credit_minor),0) c '
      'FROM journal_lines WHERE account_code = ?',
      [code],
    );
    return (r.first['d'] as num).toInt() - (r.first['c'] as num).toInt();
  }

  Future<Map<String, int>> balances() async => {
    for (final c in [
      '1110',
      '1120',
      '1130',
      '1140',
      '1150',
      '2110',
      '2120',
      '4100',
      '5100',
      '6100',
    ])
      c: await bal(c),
  };

  Future<double> stock() async => (await db.getProductById(pid))!.stockQuantity;

  Future<int> itemId(int docId) async =>
      (await db.getDocumentItems(docId)).first.id!;

  Future<void> invariants() async {
    await JournalBackfillService.verifyParity();
    final raw = await db.database;
    // AR / AP equal the open balances of issued invoices / purchases.
    for (final (type, code, sign) in [
      ('invoice', '1130', 1),
      ('purchase', '2110', -1),
    ]) {
      final r = await raw.rawQuery(
        "SELECT COALESCE(SUM(remaining),0) s FROM documents WHERE type = ? "
        "AND status NOT IN ('draft','cancelled')",
        [type],
      );
      expect(
        sign * await bal(code),
        ((r.first['s'] as num) * 100).round(),
        reason: '$code vs open $type balances',
      );
    }
    final rep = await JournalRepairService.dryRun(raw);
    expect(rep.diffs, isEmpty, reason: 'repair sees no drift');
  }

  test('sales return on an unpaid invoice credits the customer and brings '
      'stock back at cost; cancel reverses everything', () async {
    final inv = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      contact: cust,
      date: day,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 4,
          price: 100,
          productId: pid,
        ),
      ],
    );
    final before = await balances();
    final r = await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: inv,
      lines: [ReturnLineInput(originalItemId: await itemId(inv), quantity: 1)],
      date: day,
    );
    final ret = (await db.getDocumentById(r))!;
    expect(ret.total, 110);
    expect(ret.paid, 0, reason: 'fully applied to the open invoice');
    final after = await balances();
    expect(after['4100']! - before['4100']!, 10000);
    expect(after['2120']! - before['2120']!, 1000);
    expect(after['1130']! - before['1130']!, -11000);
    expect(after['1140']! - before['1140']!, 6000);
    expect(after['5100']! - before['5100']!, -6000);
    final invDoc = (await db.getDocumentById(inv))!;
    expect(invDoc.remaining, 330);
    expect(invDoc.status, DocumentStatus.partiallyPaid);
    await invariants();

    await DocumentService.cancelDocument(r);
    expect(await balances(), before);
    expect(await stock(), 6);
    expect((await db.getDocumentById(inv))!.remaining, 440);
    expect((await db.getDocumentById(r))!.status, DocumentStatus.cancelled);
    final reversals = await (await db.database).rawQuery(
      'SELECT COUNT(*) c FROM journal_entries WHERE reverses_entry_id IS NOT NULL',
    );
    expect((reversals.first['c'] as num).toInt(), greaterThanOrEqualTo(2));
    await invariants();
    // the whole quantity is returnable again
    await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: inv,
      lines: [ReturnLineInput(originalItemId: await itemId(inv), quantity: 4)],
      date: day,
    );
    expect((await db.getDocumentById(inv))!.remaining, 0);
    await invariants();
  });

  test('sales return on a paid invoice refunds in money', () async {
    final inv = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      contact: cust,
      date: day,
      payNowMethod: 'cash',
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 2,
          price: 100,
          productId: pid,
        ),
      ],
    );
    final before = await balances();
    final r = await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: inv,
      lines: [ReturnLineInput(originalItemId: await itemId(inv), quantity: 1)],
      date: day,
      refundMethod: 'bankak',
    );
    final ret = (await db.getDocumentById(r))!;
    expect(ret.paid, 110);
    final after = await balances();
    expect(after['1130']! - before['1130']!, 0);
    expect(after['1120']! - before['1120']!, -11000, reason: 'bank refund');
    await invariants();
    await DocumentService.cancelDocument(r);
    expect(await balances(), before);
    await invariants();
  });

  test('purchase return on a partly paid purchase: payable first, supplier '
      'refund for the excess; stock out at original cost', () async {
    final pur = await DocumentService.createDocument(
      type: 'purchase',
      business: business,
      contact: sup,
      date: day,
      paid: 200,
      paymentMethod: 'cash',
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 5,
          price: 80,
          productId: pid,
        ),
      ],
    );
    expect((await db.getDocumentById(pur))!.total, 440);
    final before = await balances();
    final r = await DocumentService.createReturn(
      type: DocumentTypes.purchaseReturn,
      originalDocumentId: pur,
      lines: [ReturnLineInput(originalItemId: await itemId(pur), quantity: 3)],
      date: day,
    );
    final ret = (await db.getDocumentById(r))!;
    expect(ret.total, 264);
    expect(ret.paid, 24, reason: '240 left on the purchase, 24 refunded');
    final after = await balances();
    expect(after['2110']! - before['2110']!, 24000, reason: 'AP debited 240');
    expect(after['1140']! - before['1140']!, -24000);
    expect(after['1150']! - before['1150']!, -2400);
    expect(after['1110']! - before['1110']!, 2400, reason: 'cash refund');
    expect(await stock(), 12);
    expect((await db.getDocumentById(pur))!.remaining, 0);
    await invariants();

    await DocumentService.cancelDocument(r);
    expect(await balances(), before);
    expect(await stock(), 15);
    expect((await db.getDocumentById(pur))!.remaining, 240);
    await invariants();
  });

  test('cancelling a sales return needs the stock on hand', () async {
    final inv = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      contact: cust,
      date: day,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 4,
          price: 100,
          productId: pid,
        ),
      ],
    );
    final r = await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: inv,
      lines: [ReturnLineInput(originalItemId: await itemId(inv), quantity: 4)],
      date: day,
    );
    await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      date: day,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 8,
          price: 100,
          productId: pid,
        ),
      ],
    );
    expect(await stock(), 2);
    await expectLater(DocumentService.cancelDocument(r), throwsA(anything));
    expect((await db.getDocumentById(r))!.status, DocumentStatus.issued);
    expect(await stock(), 2);
    await invariants();
  });

  test('journal rebuilt from documents (backfill) equals the live journal '
      'with returns', () async {
    final inv = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      contact: cust,
      date: day,
      paid: 100,
      paymentMethod: 'cash',
      discount: 20,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 3,
          price: 100,
          productId: pid,
        ),
      ],
    );
    await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: inv,
      lines: [ReturnLineInput(originalItemId: await itemId(inv), quantity: 3)],
      date: day,
    );
    final pur = await DocumentService.createDocument(
      type: 'purchase',
      business: business,
      contact: sup,
      date: day,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 4,
          price: 70,
          productId: pid,
        ),
      ],
    );
    await DocumentService.createReturn(
      type: DocumentTypes.purchaseReturn,
      originalDocumentId: pur,
      lines: [ReturnLineInput(originalItemId: await itemId(pur), quantity: 1)],
      date: day,
    );
    await invariants();
    final live = await balances();
    final raw = await db.database;
    await raw.delete('journal_lines');
    await raw.delete('journal_entries');
    await raw.delete('app_settings', where: "key LIKE '%backfill%'");
    expect(await JournalBackfillService.backfillIfNeeded(), greaterThan(0));
    expect(await balances(), live);
    await JournalBackfillService.verifyParity();
  });
}
