// S2-R2: review fixes for returns posting (S2-02).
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
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/business_reporting_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';
import 'package:warqatek/utils/money_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DatabaseHelper.instance;
  late Directory tempDir;
  late Business business;
  late int pid;
  late Contact cust;
  final day = DateTime(2026, 5, 10);
  final from = DateTime(2000);
  final to = DateTime(2100);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await db.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_r2');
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
      stockQuantity: 0,
    );
    cust = (await db.getContactById(
      await db.insertContact(const Contact(name: 'c', type: 'customer')),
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

  Future<int> doc(String type, double qty, double price, {String? pay}) =>
      DocumentService.createDocument(
        type: type,
        business: business,
        contact: type == 'invoice' ? cust : null,
        date: day,
        payNowMethod: pay,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: qty,
            price: price,
            productId: pid,
          ),
        ],
      );

  Future<int> item(int d) async => (await db.getDocumentItems(d)).first.id!;

  Map<String, Map<String, double>> byMethod(List<Map<String, dynamic>> rows) =>
      {
        for (final r in rows)
          r['method'] as String: {
            'in': (r['in_amount'] as num).toDouble(),
            'out': (r['out_amount'] as num).toDouble(),
          },
      };

  test('(P1) a return credit is not cash; a refund is cash out; cancelling '
      'nets to zero by method', () async {
    await doc('purchase', 10, 50);
    final credit = await doc('invoice', 2, 100); // unpaid: return = credit
    final paid = await doc('invoice', 2, 100, pay: 'cash'); // refund
    final r1 = await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: credit,
      lines: [ReturnLineInput(originalItemId: await item(credit), quantity: 1)],
      date: day,
    );
    await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: paid,
      lines: [ReturnLineInput(originalItemId: await item(paid), quantity: 1)],
      date: day,
      refundMethod: 'bankak',
    );
    var flow = byMethod(await db.getPaymentMethodCashFlow(from: from, to: to));
    expect(flow['cash']!['in'], 220, reason: 'only the real cash sale');
    expect(flow['bankak']!['out'], 110, reason: 'refund paid by bank');

    final summary = await db.getPeriodSummary(
      from: from,
      to: to,
      currencyCode: 'SDG',
    );
    expect(summary['paymentsIn'], 220);
    expect(summary['paymentsOut'], 110);

    final daily = await BusinessReportingService.instance
        .getDailyClosingSummary(from: from, to: to);
    expect(daily.totalCollected, 220);
    expect(daily.disbursementsByMethod['bankak'], 110);

    await DocumentService.cancelDocument(r1);
    flow = byMethod(await db.getPaymentMethodCashFlow(from: from, to: to));
    expect(flow['cash']!['in'], 220);
    final rows = await (await db.database).query(
      'document_payments',
      where: 'receipt_document_id = ?',
      whereArgs: [r1],
    );
    expect(rows, hasLength(2));
    for (final r in rows) {
      expect(r['payment_method'], isNull, reason: 'credit and its reversal');
      expect(r['notes'], isNull, reason: 'no hardcoded English notes');
    }
    expect(rows.map((r) => r['payment_origin']).toSet(), {
      PaymentOrigin.returnCredit,
      PaymentOrigin.reversal,
    });
  });

  test('(P1) purchase return of expensive units after the average fell: '
      'inventory account follows the stock value', () async {
    final p1 = await doc('purchase', 10, 10);
    await doc('purchase', 10, 30);
    await doc('invoice', 15, 50);
    expect(await bal('1140'), 10000, reason: '100 + 300 - 15 x 20');
    final p2Id =
        (await (await db.database).query(
              'documents',
              where: "type = 'purchase' AND id != ?",
              whereArgs: [p1],
            )).single['id']
            as int;
    await DocumentService.createReturn(
      type: DocumentTypes.purchaseReturn,
      originalDocumentId: p2Id,
      lines: [ReturnLineInput(originalItemId: await item(p2Id), quantity: 5)],
      date: day,
    );
    final p = (await db.getProductById(pid))!;
    expect(p.stockQuantity, 0);
    expect(
      await bal('1140'),
      greaterThanOrEqualTo(0),
      reason: 'no negative inventory with nothing on hand',
    );
    final mv = (await (await db.database).query(
      'stock_movements',
      where: "type = 'purchase_return'",
    )).single;
    expect(mv['unit_cost'], closeTo(20, 1e-9), reason: 'actual cost used');
    await JournalBackfillService.verifyParity();
  });

  test('(P2) refund needs no explicit method: defaults to cash', () async {
    await doc('purchase', 10, 50);
    final paid = await doc('invoice', 1, 100, pay: 'bankak');
    final r = await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: paid,
      lines: [ReturnLineInput(originalItemId: await item(paid), quantity: 1)],
      date: day,
    );
    expect((await db.getDocumentById(r))!.paymentMethod, 'cash');
  });

  test(
    '(P2) amounts stay consistent after a cancelled return in between',
    () async {
      await doc('purchase', 10, 50);
      final inv = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        contact: cust,
        date: day,
        discount: 1,
        items: [
          DocumentItemInput(
            description: 'a',
            quantity: 3,
            price: 10,
            productId: pid,
          ),
          DocumentItemInput(
            description: 'b',
            quantity: 3,
            price: 7,
            productId: pid,
          ),
        ],
      );
      final its = await db.getDocumentItems(inv);
      Future<int> ret(int i, double q) => DocumentService.createReturn(
        type: DocumentTypes.salesReturn,
        originalDocumentId: inv,
        lines: [ReturnLineInput(originalItemId: its[i].id!, quantity: q)],
        date: day,
      );
      final a = await ret(0, 1);
      await ret(1, 1);
      await DocumentService.cancelDocument(a);
      await ret(0, 2);
      await ret(1, 2);
      await ret(0, 1);
      final original = (await db.getDocumentById(inv))!;
      final rs = (await DocumentService.getReturnsOf(
        inv,
      )).where((r) => r.status != 'cancelled').toList();
      int m(double v) => MoneyUtils.toMinorUnits(v, 2);
      var s = 0, d = 0, t = 0, g = 0;
      for (final r in rs) {
        expect(m(r.total), m(r.subtotal) - m(r.discount) + m(r.taxAmount));
        s += m(r.subtotal);
        d += m(r.discount);
        t += m(r.taxAmount);
        g += m(r.total);
      }
      expect(
        [s, d, t, g],
        [
          m(original.subtotal),
          m(original.discount),
          m(original.taxAmount),
          m(original.total),
        ],
      );
    },
  );
}
