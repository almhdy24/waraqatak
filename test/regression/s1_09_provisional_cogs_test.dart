// S1-09 (F-05): oversold lines in non-strict mode are costed provisionally
// (last known average) in the journal; the document line stays uncosted.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DatabaseHelper.instance;
  late Directory tempDir;
  late Business business;
  late int pid;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await db.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s1_09');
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
      stockQuantity: 2,
    );
  });

  tearDown(() async {
    await db.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> balance(String code) async {
    final r = await (await db.database).rawQuery(
      'SELECT COALESCE(SUM(debit_minor),0) d, COALESCE(SUM(credit_minor),0) c '
      'FROM journal_lines WHERE account_code = ?',
      [code],
    );
    return (r.first['d'] as num).toInt() - (r.first['c'] as num).toInt();
  }

  test(
    'partially oversold line posts COGS for the whole line at average cost',
    () async {
      final id = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        strictStock: false,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: 5,
            price: 100,
            productId: pid,
          ),
        ],
      );
      final item = (await (await db.database).query(
        'document_items',
        where: 'document_id = ?',
        whereArgs: [id],
      )).single;
      expect(
        item['total_cost'],
        isNull,
        reason: 'line stays uncosted / unreliable',
      );
      expect((await db.getProductById(pid))!.stockQuantity, 0, reason: 'INV-2');
      expect(
        await balance('5100'),
        5 * 60 * 100,
        reason: 'provisional COGS 5 x 60',
      );
      final memo =
          (await (await db.database).rawQuery(
                "SELECT memo FROM journal_entries WHERE source_type='cogs'",
              )).single['memo']
              as String;
      expect(memo, contains('provisional'));

      // cancelling reverses the provisional COGS exactly
      await DocumentService.cancelDocument(id);
      expect(await balance('5100'), 0);
    },
  );

  test(
    'fully backed sale is unchanged (recorded cost, no provisional memo)',
    () async {
      await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: 2,
            price: 100,
            productId: pid,
          ),
        ],
      );
      expect(await balance('5100'), 2 * 60 * 100);
      final memo =
          (await (await db.database).rawQuery(
                "SELECT memo FROM journal_entries WHERE source_type='cogs'",
              )).single['memo']
              as String;
      expect(memo, isNot(contains('provisional')));
    },
  );

  test(
    'provisional cost is frozen at sale time (later purchase does not change it)',
    () async {
      final id = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        strictStock: false,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: 5,
            price: 100,
            productId: pid,
          ),
        ],
      );
      final row = (await (await db.database).query(
        'document_items',
        where: 'document_id = ?',
        whereArgs: [id],
      )).single;
      expect(row['provisional_unit_cost'], 60.0);
      expect(row['unit_cost'], isNull);
      // purchase at a very different price changes the product average
      await DocumentService.createDocument(
        type: 'purchase',
        business: business,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: 10,
            price: 200,
            productId: pid,
          ),
        ],
      );
      // editing metadata-free: cancel reverses exactly the frozen 5 x 60
      await DocumentService.cancelDocument(id);
      expect(await balance('5100'), 0);
    },
  );

  test(
    'cancelling a FULLY oversold invoice does not inflate physical stock',
    () async {
      // stock 2: first sale consumes it, second sale is entirely oversold
      await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        strictStock: false,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: 2,
            price: 100,
            productId: pid,
          ),
        ],
      );
      final over = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        strictStock: false,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: 4,
            price: 100,
            productId: pid,
          ),
        ],
      );
      expect((await db.getProductById(pid))!.stockQuantity, 0);
      await DocumentService.cancelDocument(over);
      expect(
        (await db.getProductById(pid))!.stockQuantity,
        0,
        reason: 'nothing was deducted, so nothing may be restored',
      );
      final sum =
          (await (await db.database).rawQuery(
                'SELECT SUM(quantity) s FROM stock_movements WHERE product_id = ?',
                [pid],
              )).first['s']
              as num;
      expect(sum, 0, reason: 'stock must equal the sum of movements (INV-11)');
    },
  );

  test(
    'editing an oversold line DOWN does not create phantom stock (S1-R1 A-02)',
    () async {
      final id = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        strictStock: false,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: 5,
            price: 100,
            productId: pid,
          ),
        ],
      );
      expect(
        (await db.getProductById(pid))!.stockQuantity,
        0,
        reason: '2 in stock, 3 oversold',
      );
      await DocumentService.updateDocument(
        documentId: id,
        type: 'invoice',
        business: business,
        strictStock: false,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: 1,
            price: 100,
            productId: pid,
          ),
        ],
      );
      // only 2 units ever left stock; selling 1 now means 1 unit is back, not 4
      final stock = (await db.getProductById(pid))!.stockQuantity;
      expect(stock, lessThanOrEqualTo(1), reason: 'stock was $stock');
      final sum =
          (await (await db.database).rawQuery(
                'SELECT SUM(quantity) s FROM stock_movements WHERE product_id = ?',
                [pid],
              )).first['s']
              as num;
      expect(stock, sum, reason: 'stock must equal sum of movements');
    },
  );

  test(
    'oversold sale after the average cost was reset still gets a provisional cost (S1-R1 A-07)',
    () async {
      await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: 2,
            price: 100,
            productId: pid,
          ),
        ],
      );
      final raw = await db.database;
      // what a purchase cancellation does when stock reaches zero
      await raw.update(
        'products',
        {'average_cost': null, 'cost_status': 'unknown'},
        where: 'id = ?',
        whereArgs: [pid],
      );
      final before = await balance('5100');
      final id = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        strictStock: false,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: 3,
            price: 100,
            productId: pid,
          ),
        ],
      );
      final row = (await raw.query(
        'document_items',
        where: 'document_id = ?',
        whereArgs: [id],
      )).single;
      expect(
        row['provisional_unit_cost'],
        60.0,
        reason: 'last known movement cost',
      );
      expect(await balance('5100') - before, 3 * 60 * 100);
    },
  );
}
