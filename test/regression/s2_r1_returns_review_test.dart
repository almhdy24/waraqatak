// S2-R1: review fixes for the returns foundation (S2-01).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/models/document_item.dart';
import 'package:warqatek/models/product.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';
import 'package:warqatek/utils/error_utils.dart';
import 'package:warqatek/utils/money_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DatabaseHelper.instance;
  late Directory tempDir;
  late int pid;
  final day = DateTime(2026, 5, 10);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await db.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_r1');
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

  int m(num v) => MoneyUtils.toMinorUnits(v.toDouble(), 2);

  Future<List<Map<String, Object?>>> items(int docId) async =>
      (await db.database).query(
        'document_items',
        where: 'document_id = ?',
        whereArgs: [docId],
        orderBy: 'id',
      );

  Future<Product> product() async => (await db.getProductById(pid))!;

  Future<int> invoice({
    required List<DocumentItem> lines,
    required double subtotal,
    double discount = 0,
    double tax = 0,
    required double total,
    String type = 'invoice',
  }) => db.insertDocumentWithItems(
    Document(
      type: type,
      documentNumber: '',
      date: day,
      subtotal: subtotal,
      discount: discount,
      taxRate: 0,
      taxAmount: tax,
      total: total,
      paid: 0,
      remaining: total,
    ),
    lines,
  );

  DocumentItem line(double qty, double price, double total, {double f = 1}) =>
      DocumentItem(
        documentId: 0,
        productId: pid,
        description: 'p',
        quantity: qty,
        price: price,
        total: total,
        unitConversionFactor: f,
        baseQuantity: qty * f,
      );

  Future<int> ret(String type, int orig, int itemId, double q) =>
      DocumentService.createReturn(
        type: type,
        originalDocumentId: orig,
        lines: [ReturnLineInput(originalItemId: itemId, quantity: q)],
        date: day,
      );

  Future<void> expectBalancedSeries(
    Document original,
    List<int> retIds, {
    required bool inclusive,
  }) async {
    var s = 0, d = 0, t = 0, g = 0;
    for (final id in retIds) {
      final r = (await db.getDocumentById(id))!;
      for (final v in [r.subtotal, r.discount, r.taxAmount, r.total]) {
        expect(m(v), greaterThanOrEqualTo(0), reason: 'no negative amounts');
      }
      final lineSum = (await items(
        id,
      )).fold<int>(0, (a, l) => a + m(l['total'] as num));
      expect(m(r.subtotal), lineSum);
      expect(
        m(r.total),
        m(r.subtotal) - m(r.discount) + (inclusive ? 0 : m(r.taxAmount)),
        reason: 'header identity per return',
      );
      s += m(r.subtotal);
      d += m(r.discount);
      t += m(r.taxAmount);
      g += m(r.total);
      expect(g, lessThanOrEqualTo(m(original.total)));
    }
    expect(
      [s, d, t, g],
      [
        m(original.subtotal),
        m(original.discount),
        m(original.taxAmount),
        m(original.total),
      ],
      reason: 'returns sum to the original on completion',
    );
  }

  test('(1)(2) tiny line: seven 1-unit returns never go negative and sum '
      'exactly to the original', () async {
    final inv = await invoice(
      lines: [line(7, 0.006, 0.04)],
      subtotal: 0.04,
      total: 0.04,
    );
    final itemId = (await items(inv)).single['id'] as int;
    final ids = [
      for (var i = 0; i < 7; i++)
        await ret(DocumentTypes.salesReturn, inv, itemId, 1),
    ];
    await expectBalancedSeries(
      (await db.getDocumentById(inv))!,
      ids,
      inclusive: false,
    );
  });

  test('(2) exclusive tax + discount split over three returns', () async {
    final inv = await invoice(
      lines: [line(3, 10, 30)],
      subtotal: 30,
      discount: 1,
      tax: 2.9,
      total: 31.9,
    );
    final itemId = (await items(inv)).single['id'] as int;
    final ids = [
      for (var i = 0; i < 3; i++)
        await ret(DocumentTypes.salesReturn, inv, itemId, 1),
    ];
    await expectBalancedSeries(
      (await db.getDocumentById(inv))!,
      ids,
      inclusive: false,
    );
  });

  test('(2) inclusive tax (total = subtotal - discount)', () async {
    final inv = await invoice(
      lines: [line(3, 10, 30)],
      subtotal: 30,
      discount: 1,
      tax: 2.64,
      total: 29,
    );
    final itemId = (await items(inv)).single['id'] as int;
    final ids = [
      await ret(DocumentTypes.salesReturn, inv, itemId, 2),
      await ret(DocumentTypes.salesReturn, inv, itemId, 1),
    ];
    await expectBalancedSeries(
      (await db.getDocumentById(inv))!,
      ids,
      inclusive: true,
    );
  });

  test(
    '(3) unknown-cost sales return marks the product cost unknown',
    () async {
      final inv = await invoice(
        lines: [line(2, 100, 200)],
        subtotal: 200,
        total: 200,
      );
      final raw = await db.database;
      // Legacy-like data: no cost on the line nor on the sale movement.
      await raw.rawUpdate(
        'UPDATE document_items SET unit_cost = NULL, total_cost = NULL, '
        'provisional_unit_cost = NULL WHERE document_id = ?',
        [inv],
      );
      await raw.rawUpdate(
        'UPDATE stock_movements SET unit_cost = NULL, total_cost = NULL '
        'WHERE reference_document_id = ?',
        [inv],
      );
      expect((await product()).costStatus, Product.costStatusKnown);
      final itemId = (await items(inv)).single['id'] as int;
      final r = await ret(DocumentTypes.salesReturn, inv, itemId, 1);
      expect((await items(r)).single['unit_cost'], isNull);
      expect((await product()).costStatus, Product.costStatusUnknown);
      expect((await product()).stockQuantity, 99);
    },
  );

  test('(4) purchase return that would leave a negative value removes the '
      'units at the current average (explicit rule, D-S2-02)', () async {
    final pur = await invoice(
      type: 'purchase',
      lines: [line(10, 80, 800)],
      subtotal: 800,
      total: 800,
    );
    final raw = await db.database;
    await raw.rawUpdate('UPDATE products SET average_cost = 5 WHERE id = ?', [
      pid,
    ]);
    final itemId = (await items(pur)).single['id'] as int;
    await ret(DocumentTypes.purchaseReturn, pur, itemId, 10);
    final p = await product();
    expect(p.stockQuantity, 100);
    expect(p.costStatus, Product.costStatusKnown);
    expect(p.averageCost, 5);
  });

  test(
    '(5) cost fallback matches the original line deterministically',
    () async {
      final inv = await invoice(
        lines: [line(1, 100, 100), line(2, 100, 200)],
        subtotal: 300,
        total: 300,
      );
      final raw = await db.database;
      await raw.rawUpdate(
        'UPDATE document_items SET unit_cost = NULL, total_cost = NULL '
        'WHERE document_id = ?',
        [inv],
      );
      final mvs = await raw.query(
        'stock_movements',
        where: 'reference_document_id = ?',
        whereArgs: [inv],
        orderBy: 'id',
      );
      expect(mvs, hasLength(2));
      await raw.rawUpdate(
        'UPDATE stock_movements SET unit_cost = 50 WHERE id = ?',
        [mvs[0]['id']],
      );
      await raw.rawUpdate(
        'UPDATE stock_movements SET unit_cost = 70 WHERE id = ?',
        [mvs[1]['id']],
      );
      final second = (await items(inv))[1]['id'] as int;
      final r = await ret(DocumentTypes.salesReturn, inv, second, 2);
      expect((await items(r)).single['unit_cost'], 70);
    },
  );

  test(
    '(6) purchase return removes exactly the stock the purchase added',
    () async {
      final pur = await invoice(
        type: 'purchase',
        lines: [line(3, 80, 240, f: 2)],
        subtotal: 240,
        total: 240,
      );
      final added = (await product()).stockQuantity - 100;
      final itemId = (await items(pur)).single['id'] as int;
      await ret(DocumentTypes.purchaseReturn, pur, itemId, 3);
      expect((await product()).stockQuantity, 100, reason: 'added $added');
    },
  );

  test('(7) ReturnDocumentException is shown localized', () {
    for (final lang in ['ar', 'en']) {
      final l10n = AppLocalizations(lang);
      for (final code in [
        ReturnDocumentException.hasActiveReturns,
        ReturnDocumentException.quantityExceeded,
        ReturnDocumentException.notSupportedYet,
      ]) {
        expect(
          ErrorUtils.toFriendlyMessage(ReturnDocumentException(code), l10n),
          l10n.returnErrorMessage(code),
        );
      }
    }
  });
}
