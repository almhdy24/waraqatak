// S2-01: returns foundation. sales_return / purchase_return documents linked
// to the original invoice/purchase, quantity-capped per original line, stock
// back in (or out) at the ORIGINAL line cost through StockLedger, snapshot
// fields preserved, period lock honoured, no journal posting yet (S2-02).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/models/document_item.dart';
import 'package:warqatek/models/document_status.dart';
import 'package:warqatek/models/stock_movement.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DatabaseHelper.instance;
  late Directory tempDir;
  late Business business;
  late int pid;
  final day = DateTime(2026, 5, 10);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await db.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_01');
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
      stockQuantity: 10,
    );
  });

  tearDown(() async {
    await db.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<double> stock() async => (await db.getProductById(pid))!.stockQuantity;

  Future<List<Map<String, Object?>>> items(int docId) async =>
      (await db.database).query(
        'document_items',
        where: 'document_id = ?',
        whereArgs: [docId],
        orderBy: 'id',
      );

  Document doc(String type, {String status = DocumentStatus.issued}) =>
      Document(
        type: type,
        documentNumber: '',
        date: day,
        subtotal: 400,
        discount: 0,
        taxRate: 0,
        taxAmount: 0,
        total: 400,
        paid: 0,
        remaining: 400,
        status: status,
      );

  // Invoice: 2 boxes x 2 base units (wholesale price 200/box) = 4 base units.
  Future<int> boxInvoice({String status = DocumentStatus.issued}) =>
      db.insertDocumentWithItems(doc('invoice', status: status), [
        DocumentItem(
          documentId: 0,
          productId: pid,
          description: 'p box',
          quantity: 2,
          price: 200,
          total: 400,
          pricingCategory: 'wholesale',
          saleUnit: 'box',
          unitConversionFactor: 2,
          baseQuantity: 4,
        ),
      ]);

  test('sales return: linked, numbered, snapshot kept, stock back at '
      'original cost, audited, no journal yet, parity holds', () async {
    final invId = await boxInvoice();
    expect(await stock(), 6);
    final origItem = (await items(invId)).single;
    expect(origItem['unit_cost'], 60);

    // Average moves after the sale (6x60 + 2x90 = 67.5); the return must
    // still come back at the original 60.
    await DocumentService.createDocument(
      type: 'purchase',
      business: business,
      date: day,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 2,
          price: 90,
          productId: pid,
        ),
      ],
    );
    expect((await db.getProductById(pid))!.averageCost, closeTo(67.5, 1e-9));

    final retId = await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: invId,
      lines: [
        ReturnLineInput(originalItemId: origItem['id'] as int, quantity: 1),
      ],
      date: day,
    );
    final ret = (await db.getDocumentById(retId))!;
    expect(ret.type, 'sales_return');
    expect(ret.documentNumber, startsWith('SRT-'));
    expect(ret.originalDocumentId, invId);
    expect(ret.status, DocumentStatus.issued);
    expect(ret.subtotal, 200);
    expect(ret.total, 200);
    expect(ret.paid, 0);
    expect(ret.remaining, 0);

    final line = (await items(retId)).single;
    expect(line['original_item_id'], origItem['id']);
    expect(line['sale_unit'], 'box');
    expect(line['unit_conversion_factor'], 2);
    expect(line['base_quantity'], 2);
    expect(line['pricing_category'], 'wholesale');
    expect(line['price'], 200);
    expect(line['quantity'], 1);
    expect(line['unit_cost'], 60);
    expect(line['total_cost'], 120);

    expect(await stock(), 10);
    // (8 x 67.5 + 2 x 60) / 10
    expect((await db.getProductById(pid))!.averageCost, closeTo(66, 1e-9));
    final mv = (await (await db.database).query(
      'stock_movements',
      where: 'reference_document_id = ?',
      whereArgs: [retId],
    )).single;
    expect(mv['type'], StockMovement.typeSaleReturn);
    expect(mv['quantity'], 2);
    expect(mv['unit_cost'], 60);

    final audit = await (await db.database).query(
      'audit_log',
      where: "action = 'return_created' AND entity_id = ?",
      whereArgs: [retId],
    );
    expect(audit, hasLength(1));

    final journal = await (await db.database).query(
      'journal_entries',
      where: 'source_id = ?',
      whereArgs: [retId],
    );
    expect(journal, isNotEmpty, reason: 'S2-02 posting rules');
    await JournalBackfillService.verifyParity();
  });

  test('cumulative returned quantity is capped per original line', () async {
    final invId = await boxInvoice();
    final itemId = (await items(invId)).single['id'] as int;
    await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: invId,
      lines: [ReturnLineInput(originalItemId: itemId, quantity: 1.5)],
      date: day,
    );
    final before = await stock();
    await expectLater(
      DocumentService.createReturn(
        type: DocumentTypes.salesReturn,
        originalDocumentId: invId,
        lines: [ReturnLineInput(originalItemId: itemId, quantity: 1)],
        date: day,
      ),
      throwsA(isA<ReturnDocumentException>()),
    );
    // duplicate lines are summed
    await expectLater(
      DocumentService.createReturn(
        type: DocumentTypes.salesReturn,
        originalDocumentId: invId,
        lines: [
          ReturnLineInput(originalItemId: itemId, quantity: 0.3),
          ReturnLineInput(originalItemId: itemId, quantity: 0.3),
        ],
        date: day,
      ),
      throwsA(isA<ReturnDocumentException>()),
    );
    expect(await stock(), before, reason: 'rolled back');
    // the exact remainder is accepted
    await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: invId,
      lines: [ReturnLineInput(originalItemId: itemId, quantity: 0.5)],
      date: day,
    );
    expect(await stock(), 10);
  });

  test('original must exist, be issued and of the matching type', () async {
    final draftId = await boxInvoice(status: DocumentStatus.draft);
    final draftItem = (await items(draftId)).single['id'] as int;
    await expectLater(
      DocumentService.createReturn(
        type: DocumentTypes.salesReturn,
        originalDocumentId: draftId,
        lines: [ReturnLineInput(originalItemId: draftItem, quantity: 1)],
        date: day,
      ),
      throwsA(isA<ReturnDocumentException>()),
    );
    final invId = await boxInvoice();
    final invItem = (await items(invId)).single['id'] as int;
    await expectLater(
      DocumentService.createReturn(
        type: DocumentTypes.purchaseReturn,
        originalDocumentId: invId,
        lines: [ReturnLineInput(originalItemId: invItem, quantity: 1)],
        date: day,
      ),
      throwsA(isA<ReturnDocumentException>()),
    );
    await expectLater(
      DocumentService.createReturn(
        type: DocumentTypes.salesReturn,
        originalDocumentId: 99999,
        lines: [ReturnLineInput(originalItemId: invItem, quantity: 1)],
        date: day,
      ),
      throwsA(isA<ReturnDocumentException>()),
    );
    // line from another document
    await expectLater(
      DocumentService.createReturn(
        type: DocumentTypes.salesReturn,
        originalDocumentId: invId,
        lines: [ReturnLineInput(originalItemId: draftItem, quantity: 1)],
        date: day,
      ),
      throwsA(isA<ReturnDocumentException>()),
    );
    await DocumentService.cancelDocument(invId);
    await expectLater(
      DocumentService.createReturn(
        type: DocumentTypes.salesReturn,
        originalDocumentId: invId,
        lines: [ReturnLineInput(originalItemId: invItem, quantity: 1)],
        date: day,
      ),
      throwsA(isA<ReturnDocumentException>()),
    );
    // non-finite / non-positive quantities
    for (final q in [0.0, -1.0, double.nan]) {
      await expectLater(
        DocumentService.createReturn(
          type: DocumentTypes.salesReturn,
          originalDocumentId: invId,
          lines: [ReturnLineInput(originalItemId: invItem, quantity: q)],
          date: day,
        ),
        throwsA(anything),
      );
    }
  });

  test('period lock blocks a return dated in a closed period', () async {
    final invId = await boxInvoice();
    final itemId = (await items(invId)).single['id'] as int;
    await db.setBooksClosedThrough(day);
    await expectLater(
      DocumentService.createReturn(
        type: DocumentTypes.salesReturn,
        originalDocumentId: invId,
        lines: [ReturnLineInput(originalItemId: itemId, quantity: 1)],
        date: day,
      ),
      throwsA(anything),
    );
    expect(await stock(), 6);
    final n = await (await db.database).query(
      'documents',
      where: 'type = ?',
      whereArgs: [DocumentTypes.salesReturn],
    );
    expect(n, isEmpty);
  });

  test('original with an active return cannot be cancelled or edited; '
      'return cannot be edited/copied before S2-03 (cancel: S2-02)', () async {
    final invId = await boxInvoice();
    final itemId = (await items(invId)).single['id'] as int;
    final retId = await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: invId,
      lines: [ReturnLineInput(originalItemId: itemId, quantity: 1)],
      date: day,
    );
    await expectLater(
      DocumentService.cancelDocument(invId),
      throwsA(isA<ReturnDocumentException>()),
    );
    final inv = (await db.getDocumentById(invId))!;
    await expectLater(
      db.updateDocumentWithItems(inv, [
        DocumentItem(
          documentId: invId,
          productId: pid,
          description: 'p box',
          quantity: 2,
          price: 200,
          total: 400,
          pricingCategory: 'wholesale',
          saleUnit: 'box',
          unitConversionFactor: 2,
          baseQuantity: 4,
        ),
      ]),
      throwsA(isA<ReturnDocumentException>()),
    );
    await expectLater(
      db.copyDocumentWithItems(retId),
      throwsA(isA<ReturnDocumentException>()),
    );
    expect(await stock(), 8);
    // S2-02: a return can be cancelled (stock goes back out).
    await db.cancelDocument(retId);
    expect(await stock(), 6);
    // a plain insert of a return type without the original link is refused
    await expectLater(
      db.insertDocumentWithItems(doc(DocumentTypes.salesReturn), []),
      throwsA(isA<ReturnDocumentException>()),
    );
  });

  test('purchase return removes stock at original cost; blocked when stock '
      'is insufficient', () async {
    final purId = await DocumentService.createDocument(
      type: 'purchase',
      business: business,
      date: day,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 10,
          price: 80,
          productId: pid,
        ),
      ],
    );
    expect(await stock(), 20);
    final purItem = (await items(purId)).single;
    expect(purItem['unit_cost'], 80);
    final retId = await DocumentService.createReturn(
      type: DocumentTypes.purchaseReturn,
      originalDocumentId: purId,
      lines: [
        ReturnLineInput(originalItemId: purItem['id'] as int, quantity: 4),
      ],
      date: day,
    );
    final ret = (await db.getDocumentById(retId))!;
    expect(ret.documentNumber, startsWith('PRT-'));
    expect(await stock(), 16);
    final mv = (await (await db.database).query(
      'stock_movements',
      where: 'reference_document_id = ?',
      whereArgs: [retId],
    )).single;
    expect(mv['type'], StockMovement.typePurchaseReturn);
    expect(mv['quantity'], -4);
    expect(mv['unit_cost'], 80);
    // (10*60 + 10*80 - 4*80) / 16 = 67.5
    expect((await db.getProductById(pid))!.averageCost, closeTo(67.5, 1e-9));
    await JournalBackfillService.verifyParity();

    // sell most of the stock, then try to return more than is on hand
    await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      date: day,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 14,
          price: 100,
          productId: pid,
        ),
      ],
    );
    expect(await stock(), 2);
    await expectLater(
      DocumentService.createReturn(
        type: DocumentTypes.purchaseReturn,
        originalDocumentId: purId,
        lines: [
          ReturnLineInput(originalItemId: purItem['id'] as int, quantity: 3),
        ],
        date: day,
      ),
      throwsA(anything),
    );
    expect(await stock(), 2);
  });
}
