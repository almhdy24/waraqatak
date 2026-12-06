// S1-16: payment / receipt reference numbers (additive v38 columns).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final db = DatabaseHelper.instance;
  late Directory tempDir;
  late Business business;
  late int pid;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    databaseFactory = databaseFactoryFfi;
    await db.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s1_16');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await db.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '0912345678',
        address: 'a',
        taxRate: 0,
        currencyCode: 'SDG',
      ),
    );
    business = (await db.getFirstBusiness())!;
    pid = await ProductService.createProduct(
      name: 'p',
      salePrice: 100,
      purchasePrice: 60,
      stockQuantity: 100,
    );
  });

  tearDown(() async {
    await db.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  DocumentItemInput item() => DocumentItemInput(
    description: 'p',
    quantity: 2,
    price: 100,
    productId: pid,
  );

  test('migration adds both columns once and keeps data', () async {
    final d = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await d.execute(
      'CREATE TABLE document_payments (id INTEGER PRIMARY KEY, amount REAL)',
    );
    await d.execute(
      'CREATE TABLE documents (id INTEGER PRIMARY KEY, total REAL)',
    );
    await d.insert('document_payments', {'amount': 5.0});
    await DatabaseHelper.ensureReferenceColumns(d);
    await DatabaseHelper.ensureReferenceColumns(d);
    final row = (await d.query('document_payments')).single;
    expect(row.containsKey('reference'), isTrue);
    expect(row['amount'], 5.0);
    expect((await d.query('documents')).isEmpty, isTrue);
    await d.close();
  });

  test(
    'receipt payment stores a trimmed reference on the payment row and receipt',
    () async {
      final inv = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item()],
      );
      final rc = await DocumentService.recordPayment(
        documentId: inv,
        amount: 50,
        paymentMethod: 'bankak',
        reference: '  BK-12345 ',
      );
      final raw = await db.database;
      final pay = await raw.query(
        'document_payments',
        where: 'receipt_document_id = ?',
        whereArgs: [rc],
      );
      expect(pay.single['reference'], 'BK-12345');
      expect((await db.getDocumentById(rc))!.reference, 'BK-12345');
      // blank -> null
      final rc2 = await DocumentService.recordPayment(
        documentId: inv,
        amount: 10,
        paymentMethod: 'cash',
        reference: '   ',
      );
      expect((await db.getDocumentById(rc2))!.reference, isNull);
    },
  );

  test(
    'FIFO payment forwards the reference to every receipt; search finds it',
    () async {
      final cid = await db.insertContact(
        const Contact(name: 'c', type: 'customer'),
      );
      final c = (await db.getContactById(cid))!;
      final a = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        contact: c,
        items: [item()],
      );
      await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        contact: c,
        items: [item()],
      );
      final receipts = await DocumentService.recordFifoPayment(
        contactId: cid,
        isCustomer: true,
        amount: 300,
        paymentMethod: 'bankak',
        reference: 'TRX-9',
      );
      expect(receipts.length, 2);
      for (final r in receipts) {
        expect((await db.getDocumentById(r))!.reference, 'TRX-9');
      }
      final found = await db.searchDocuments('TRX-9');
      expect(found.map((d) => d.id), containsAll(receipts));
      expect(
        found.map((d) => d.id),
        contains(a),
        reason: 'invoice found via its payment reference',
      );
    },
  );

  test('old rows without a reference still load', () async {
    final inv = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      items: [item()],
      paid: 20,
    );
    final pays = await db.getDocumentPayments(inv);
    expect(pays.single.reference, isNull);
  });

  test(
    'vouchers created through createDocument keep the reference (review C-01)',
    () async {
      final cid = await db.insertContact(
        const Contact(name: 'c', type: 'customer'),
      );
      final c = (await db.getContactById(cid))!;
      await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        contact: c,
        items: [item()],
      );
      final rc = await DocumentService.createDocument(
        type: 'payment_receipt',
        business: business,
        contact: c,
        items: const [],
        paid: 80,
        paymentMethod: 'bankak',
        reference: '  V-77 ',
      );
      expect((await db.getDocumentById(rc))!.reference, 'V-77');
      final pays = await (await db.database).query(
        'document_payments',
        where: 'receipt_document_id = ?',
        whereArgs: [rc],
      );
      expect(pays, isNotEmpty);
      expect(pays.every((p) => p['reference'] == 'V-77'), isTrue);

      final ev = await DocumentService.createDocument(
        type: 'expense_voucher',
        business: business,
        items: const [],
        paid: 10,
        paymentMethod: 'cash',
        recipientName: 'x',
        reference: 'CHQ-1',
      );
      expect((await db.getDocumentById(ev))!.reference, 'CHQ-1');
    },
  );
}
