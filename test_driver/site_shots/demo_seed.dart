// Seeds the website demo shop (tool/site_screenshots/shop.json) through the
// app's own services, one day at a time. The host driver sets the emulator
// clock to each day before calling [seedDay], so every record the app stamps
// with "now" (payments, receipts, stock movements) carries the real day.
// No raw SQL writes. Screenshot tooling only, never part of the app build.
import 'dart:convert';

import 'package:warqatek/core/feature_gate.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/models/exchange_rate.dart';
import 'package:warqatek/models/product.dart';
import 'package:warqatek/models/product_unit.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/reference_pricing_service.dart';
import 'package:warqatek/services/stocktake_service.dart';

class DemoShop {
  DemoShop(this.json);
  final Map<String, dynamic> json;

  late Business business;
  final contacts = <String, Contact>{};
  final products = <String, Product>{};
  final units = <String, ProductUnit>{};
  final docs = <String, int>{};
  final log = <String>[];

  List<Map<String, dynamic>> get _products =>
      (json['products'] as List).cast<Map<String, dynamic>>();
  List<Map<String, dynamic>> get _events =>
      (json['events'] as List).cast<Map<String, dynamic>>();
  Map<String, dynamic> _p(String sku) =>
      _products.firstWhere((p) => p['sku'] == sku);

  double _d(Object? v) => (v as num).toDouble();

  /// Business, exchange rate, contacts and products with opening stock.
  Future<void> init() async {
    final db = DatabaseHelper.instance;
    final b = json['business'] as Map<String, dynamic>;
    await db.insertBusiness(Business(
      name: b['name'] as String,
      ownerName: b['owner'] as String,
      phone: b['phone'] as String,
      address: b['address'] as String,
      currencyCode: 'SDG',
      taxesEnabled: false,
      wholesalePricingEnabled: true,
    ));
    business = (await db.getFirstBusiness())!;

    for (final r in (json['exchangeRates'] as List).cast<Map<String, dynamic>>()) {
      await ReferencePricingService.addCurrencyWithRate(ExchangeRate(
        code: r['code'] as String,
        nameAr: r['nameAr'] as String,
        symbol: r['symbol'] as String,
        rate: _d(r['rate']),
        updatedAt: DateTime.now(),
      ));
    }

    for (final c in (json['customers'] as List).cast<Map<String, dynamic>>()) {
      await _contact(c, 'customer');
    }
    for (final c in (json['suppliers'] as List).cast<Map<String, dynamic>>()) {
      await _contact(c, 'supplier');
    }

    for (final p in _products) {
      final service = p['type'] == 'service';
      final aed = p['priceCurrency'] != null;
      final id = await db.insertProduct(Product(
        name: p['name'] as String,
        type: service ? Product.typeService : Product.typeProduct,
        code: (p['sku'] as String).toUpperCase(),
        barcode: p['barcode'] as String?,
        unit: p['unit'] as String?,
        salePrice: aed ? 0 : _d(p['sale']),
        purchasePrice: aed ? 0 : _d(p['cost']),
        wholesalePrice: p['wholesale'] == null ? null : _d(p['wholesale']),
        stockQuantity: service ? 0 : _d(p['opening']),
        minStock: service ? 0 : _d(p['minStock']),
        priceCurrency: aed ? p['priceCurrency'] as String : null,
        referenceSalePrice: aed ? _d(p['refSale']) : null,
        referencePurchasePrice: aed ? _d(p['refCost']) : null,
        isTaxable: false,
      ));
      final saved = (await db.getProductById(id))!;
      products[p['sku'] as String] = saved;
      if (saved.salePrice != _d(p['sale']) || saved.purchasePrice != _d(p['cost'])) {
        log.add('price of ${p['sku']}: app ${saved.salePrice}/${saved.purchasePrice}, '
            'demo ${p['sale']}/${p['cost']}');
      }
      final carton = p['carton'] as Map<String, dynamic>?;
      if (carton != null) {
        await db.syncProductUnits(id, [
          ProductUnit(
            productId: id,
            unitName: carton['name'] as String,
            conversionFactor: _d(carton['factor']),
            salePrice: _d(carton['price']),
          ),
        ]);
        units[p['sku'] as String] = (await db.getProductUnits(id)).first;
      }
    }
  }

  Future<void> _contact(Map<String, dynamic> c, String type) async {
    final db = DatabaseHelper.instance;
    final id = await db.insertContact(Contact(
      name: c['name'] as String,
      phone: c['phone'] as String,
      type: type,
      createdAt: DateTime.now(),
    ));
    contacts[c['key'] as String] = (await db.getContactById(id))!;
  }

  DocumentItemInput _line(Map<String, dynamic> l, {bool purchase = false}) {
    final sku = l['sku'] as String;
    final p = products[sku]!;
    final qty = _d(l['qty']);
    if (purchase) {
      return DocumentItemInput(
          description: p.name, quantity: qty, price: p.purchasePrice,
          taxable: false, productId: p.id);
    }
    if (l['unit'] == 'carton') {
      final u = units[sku]!;
      final price = DocumentService.resolveLinePrice(
        product: p, availableUnits: [u], unit: u, quantity: qty,
        saleUnit: u.unitName, unitConversionFactor: u.conversionFactor,
        pricingCategory: 'retail', targetCategory: 'retail',
        wholesalePricingEnabled: true,
      );
      return DocumentItemInput(
        description: '${p.name} (${u.unitName})', quantity: qty, price: price,
        taxable: false, productId: p.id, pricingCategory: 'retail',
        saleUnit: u.unitName, unitConversionFactor: u.conversionFactor,
        baseQuantity: qty * u.conversionFactor,
      );
    }
    if (l['wholesale'] == true) {
      final price = DocumentService.resolveLinePrice(
        product: p, quantity: qty, pricingCategory: 'wholesale',
        targetCategory: 'wholesale', wholesalePricingEnabled: true,
      );
      return DocumentItemInput(
          description: p.name, quantity: qty, price: price, taxable: false,
          productId: p.id, pricingCategory: 'wholesale');
    }
    return DocumentItemInput(
        description: p.name, quantity: qty, price: p.salePrice, taxable: false,
        productId: p.id);
  }

  DateTime _at(int hour) {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day, hour);
  }

  /// All events of one day. The device clock is already set to that day.
  Future<int> seedDay(int day) async {
    var n = 0;
    for (final e in _events.where((e) => e['day'] == day)) {
      await _event(e);
      n++;
    }
    return n;
  }

  Future<void> _event(Map<String, dynamic> e) async {
    final lines = ((e['lines'] as List?) ?? const []).cast<Map<String, dynamic>>();
    switch (e['type']) {
      case 'purchase':
        final id = await DocumentService.createDocument(
          type: 'purchase', business: business,
          contact: contacts[e['supplier']],
          items: [for (final l in lines) _line(l, purchase: true)],
          date: _at(9),
        );
        docs[e['ref'] as String] = id;
        final pay = e['pay'] as Map<String, dynamic>?;
        if (pay != null) {
          await DocumentService.recordPayment(
              documentId: id, amount: _d(pay['amount']),
              paymentMethod: pay['method'] as String);
        }
      case 'sale':
        final credit = e['pay'] == 'credit';
        final id = await DocumentService.createDocument(
          type: 'invoice', business: business,
          contact: e['customer'] == null ? null : contacts[e['customer']],
          items: [for (final l in lines) _line(l)],
          date: _at(e['hour'] as int),
          payNowMethod: credit ? null : e['pay'] as String,
          posSale: !credit,
        );
        docs[e['ref'] as String] = id;
      case 'payment':
        await DocumentService.recordPayment(
            documentId: docs[e['ref']]!, amount: _d(e['amount']),
            paymentMethod: e['method'] as String);
      case 'return':
        final original = docs[e['ref']]!;
        final items = await DatabaseHelper.instance.getDocumentItems(original);
        final item = items.firstWhere((i) => i.productId == products[e['sku']]!.id);
        await DocumentService.createReturn(
          type: DocumentTypes.salesReturn, originalDocumentId: original,
          lines: [ReturnLineInput(originalItemId: item.id!, quantity: _d(e['qty']))],
          date: _at(12), refundMethod: e['method'] as String,
          notes: 'الزبون رجّع القطعة',
        );
      case 'count':
        final st = StocktakeService.instance;
        final session = await st.startSession(notes: 'جرد الرفوف');
        final items = await st.getItems(session.id!);
        for (final c in (e['counts'] as List).cast<Map<String, dynamic>>()) {
          final p = products[c['sku']]!;
          final item = items.firstWhere((i) => i.productId == p.id);
          final live = (await DatabaseHelper.instance.getProductById(p.id!))!;
          await st.recordCount(item.id!, live.stockQuantity - _d(c['missing']));
        }
        await st.finalizeSession(session.id!, confirmed: true);
      case 'expense':
        await DocumentService.createDocument(
          type: 'expense_voucher', business: business, items: const [],
          paid: _d(e['amount']), notes: e['reason'] as String,
          date: _at(10), paymentMethod: e['method'] as String,
        );
      default:
        throw StateError('unknown event ${e['type']}');
    }
  }

  /// Compares what the app shows with the expected totals computed outside
  /// the app (tool/site_screenshots/expected.json). Returns the mismatches.
  Future<List<String>> verify(Map<String, dynamic> expected) async {
    final db = DatabaseHelper.instance;
    final bad = <String>[...log];
    void cmp(String what, num app, num want) {
      if ((app - want).abs() > 0.005) bad.add('$what: app $app, expected $want');
    }

    final stock = (expected['stock'] as Map).cast<String, dynamic>();
    for (final e in stock.entries) {
      final p = (await db.getProductById(products[e.key]!.id!))!;
      cmp('stock ${e.key}', p.stockQuantity, e.value as num);
    }

    Future<void> balances(String type, String doc, String key) async {
      final want = (expected[key] as Map).cast<String, dynamic>();
      final rows = await db.getContactBalances(type, doc, currencyCode: 'SDG');
      final byId = {for (final r in rows) r['contact_id'] as int: (r['outstanding'] as num)};
      final keys = {for (final c in contacts.entries) if (c.value.type == type) c.key};
      for (final k in keys) {
        cmp('$type $k balance', byId[contacts[k]!.id] ?? 0, (want[k] ?? 0) as num);
      }
    }

    await balances('customer', 'invoice', 'customerBalances');
    await balances('supplier', 'purchase', 'supplierBalances');

    final book = await LedgerService.load();
    final period = (expected['period'] as Map).cast<String, dynamic>();
    final from = DateTime.parse(period['from'] as String);
    final to = DateTime.parse(period['to'] as String);
    final inc = AccountingReports.incomeStatement(book.entries,
        from: DateTime(from.year, from.month, from.day),
        to: DateTime(to.year, to.month, to.day, 23, 59, 59, 999));
    final net = (period['revenue'] as num) - (period['returns'] as num);
    cmp('period sales revenue (net of returns)', inc.salesRevenue, net);
    cmp('period cost of sales',
        inc.costOfSales, (period['cogs'] as num) - (period['returnsCogs'] as num));
    cmp('period operating expenses', inc.operatingExpenses, period['expenses'] as num);
    cmp('period inventory adjustments', inc.inventoryAdjustments, period['countLoss'] as num);
    cmp('period net profit', inc.netProfit, period['net'] as num);
    if (inc.hasIncompleteCostOfSales) bad.add('income statement has incomplete cost of sales');
    return bad;
  }

  Map<String, dynamic> ids() => {
        'contacts': {for (final c in contacts.entries) c.key: c.value.id},
        'docs': docs,
      };

  static String encode(Object o) => jsonEncode(o);

  /// Pro features on, for the screenshots only. See site_shots.dart for the
  /// release-build guard.
  static void enablePro() => FeatureGate.setOverrideForTesting(true);
}
