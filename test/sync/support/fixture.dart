// A generated, anonymized database shaped like a real shop at dbVersion 66:
// many invoices with lines, payments, stock movements (document-linked and
// facts), price history, purchases, cash shifts and settings. No real
// data: names are synthetic, values come from a seeded Random.
import 'dart:math';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';

class FixtureSize {
  const FixtureSize({
    this.contacts = 300,
    this.products = 400,
    this.invoices = 2500,
    this.purchases = 150,
    this.adjustments = 300,
    this.priceChanges = 600,
  });
  final int contacts;
  final int products;
  final int invoices;
  final int purchases;
  final int adjustments;
  final int priceChanges;
}

String _day(DateTime d) => d.toIso8601String();

/// Creates the v66 schema at [path] and fills it. Returns the database.
Future<Database> buildV66Fixture(
  String path, {
  int seed = 66,
  FixtureSize size = const FixtureSize(),
}) async {
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: 66,
      onConfigure: (d) => d.execute('PRAGMA foreign_keys = ON'),
      onCreate: (d, v) => DatabaseHelper.instance.createTablesForTest(d, v),
      singleInstance: false,
    ),
  );
  final r = Random(seed);
  final start = DateTime(2025, 1, 1);
  await db.transaction((t) async {
    await t.insert('businesses', {
      'name': 'Shop ${r.nextInt(999)}',
      'owner_name': 'Owner',
      'phone': '0900000000',
      'address': 'Address',
      'currency_code': 'SDG',
    });
    final b = t.batch();
    for (var i = 0; i < size.contacts; i++) {
      b.insert('contacts', {
        'name': 'Contact $i',
        'phone': '09${(10000000 + i).toString()}',
        'type': i % 5 == 0 ? 'supplier' : 'customer',
      });
    }
    for (var i = 0; i < size.products; i++) {
      b.insert('products', {
        'name': 'Item $i',
        'type': i % 25 == 0 ? 'service' : 'product',
        'barcode': i % 7 == 0 ? null : 'BC${100000 + i}',
        'sale_price': 50.0 + r.nextInt(500),
        'purchase_price': 30.0 + r.nextInt(300),
        'stock_quantity': 0.0,
        'average_cost': 30.0 + r.nextInt(300),
        'cost_status': 'known',
      });
    }
    await b.commit(noResult: true);
    final stock = List<double>.filled(size.products + 1, 0);
    final m = t.batch();
    for (var p = 1; p <= size.products; p++) {
      if (p % 25 == 1) continue; // services (ids are 1-based)
      final q = 20.0 + r.nextInt(200);
      stock[p] += q;
      m.insert('stock_movements', {
        'product_id': p,
        'type': 'opening',
        'quantity': q,
        'date': _day(start),
        'unit_cost': 40.0,
        'total_cost': q * 40,
        'cost_status': 'known',
        'provenance': 'opening_stock',
      });
    }
    await m.commit(noResult: true);
    for (var i = 0; i < size.invoices; i++) {
      final date = start.add(Duration(hours: i * 3));
      final lines = 1 + r.nextInt(4);
      final items = <Map<String, Object?>>[];
      var total = 0.0;
      for (var j = 0; j < lines; j++) {
        var p = 1 + r.nextInt(size.products);
        if (p % 25 == 1) p++;
        final q = 1.0 + r.nextInt(5);
        final price = 50.0 + r.nextInt(400);
        total += q * price;
        items.add({'product_id': p, 'description': 'Line', 'quantity': q, 'price': price, 'total': q * price, 'unit_cost': 40.0});
      }
      final paid = switch (r.nextInt(3)) { 0 => 0.0, 1 => total, _ => (total / 2).roundToDouble() };
      final status = i % 40 == 0 ? 'draft' : (paid >= total ? 'paid' : (paid > 0 ? 'partially_paid' : 'issued'));
      final doc = await t.insert('documents', {
        'type': 'invoice',
        'document_number': 'INV-${(i + 1).toString().padLeft(5, '0')}',
        'date': _day(date),
        'contact_id': 1 + r.nextInt(size.contacts),
        'subtotal': total,
        'total': total,
        'paid': status == 'draft' ? 0.0 : paid,
        'remaining': status == 'draft' ? total : total - paid,
        'status': status,
        'currency_code': 'SDG',
      });
      final ib = t.batch();
      for (final it in items) {
        ib.insert('document_items', {...it, 'document_id': doc});
        if (status != 'draft') {
          stock[it['product_id'] as int] -= it['quantity'] as double;
          ib.insert('stock_movements', {
            'product_id': it['product_id'],
            'type': 'sale',
            'quantity': -(it['quantity'] as double),
            'reference_document_id': doc,
            'date': _day(date),
            'unit_cost': 40.0,
            'total_cost': (it['quantity'] as double) * 40,
            'cost_status': 'known',
            'provenance': 'sales_invoice',
          });
        }
      }
      if (status != 'draft' && paid > 0) {
        ib.insert('document_payments', {
          'document_id': doc,
          'amount': paid,
          'payment_method': 'cash',
          'date': _day(date),
        });
      }
      await ib.commit(noResult: true);
    }
    for (var i = 0; i < size.purchases; i++) {
      final date = start.add(Duration(days: i));
      var p = 1 + r.nextInt(size.products);
      if (p % 25 == 1) p++;
      final q = 10.0 + r.nextInt(50);
      final doc = await t.insert('documents', {
        'type': 'purchase',
        'document_number': 'PUR-${(i + 1).toString().padLeft(5, '0')}',
        'date': _day(date),
        'contact_id': 1,
        'subtotal': q * 40,
        'total': q * 40,
        'paid': q * 40,
        'remaining': 0.0,
        'status': 'paid',
        'currency_code': 'SDG',
      });
      stock[p] += q;
      await t.insert('document_items', {'document_id': doc, 'product_id': p, 'description': 'Buy', 'quantity': q, 'price': 40.0, 'total': q * 40, 'unit_cost': 40.0});
      await t.insert('stock_movements', {
        'product_id': p,
        'type': 'purchase',
        'quantity': q,
        'reference_document_id': doc,
        'date': _day(date),
        'unit_cost': 40.0,
        'total_cost': q * 40,
        'cost_status': 'known',
        'provenance': 'purchase_document',
      });
      await t.insert('document_payments', {'document_id': doc, 'amount': q * 40, 'payment_method': 'cash', 'date': _day(date)});
    }
    final a = t.batch();
    for (var i = 0; i < size.adjustments; i++) {
      var p = 1 + r.nextInt(size.products);
      if (p % 25 == 1) p++;
      final q = (r.nextInt(11) - 5).toDouble();
      stock[p] += q;
      a.insert('stock_movements', {
        'product_id': p,
        'type': 'adjustment',
        'quantity': q,
        'date': _day(start.add(Duration(days: i % 300))),
        'provenance': 'manual_adjustment',
      });
    }
    for (var i = 0; i < size.priceChanges; i++) {
      a.insert('price_history', {
        'product_id': 1 + r.nextInt(size.products),
        'field': 'sale_price',
        'old_value': 10.0 + i,
        'new_value': 11.0 + i,
        'changed_at': _day(start.add(Duration(hours: i))),
        'source': 'manual',
      });
    }
    a.insert('cash_shifts', {
      'opened_by': 'owner',
      'opened_at': _day(start),
      'opening_cash': 0.0,
      'origin_device_id': 'pc-1',
    });
    a.insert('app_settings', {'key': 'books_closed_through', 'value': '2024-12-31'});
    a.insert('app_settings', {'key': 'local_printer', 'value': 'POS-80'});
    await a.commit(noResult: true);
    final s = t.batch();
    for (var p = 1; p <= size.products; p++) {
      s.update('products', {'stock_quantity': stock[p]}, where: 'id = ?', whereArgs: [p]);
    }
    await s.commit(noResult: true);
  });
  return db;
}

/// Everything in user tables except sync bookkeeping, for "unchanged" checks.
Future<Map<String, String>> contentFingerprint(Database db) async {
  final out = <String, String>{};
  final tables = await db.rawQuery(
    "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' "
    "AND name NOT LIKE 'sync_%' ORDER BY name",
  );
  for (final t in tables) {
    final name = t['name'] as String;
    final cols = [
      for (final c in await db.rawQuery('PRAGMA table_info($name)'))
        if (c['name'] != 'sync_id') c['name'] as String,
    ];
    final rows = await db.rawQuery('SELECT ${cols.map((c) => '"$c"').join(', ')} FROM $name ORDER BY rowid');
    var h = 0;
    for (final r in rows) {
      h = Object.hash(h, Object.hashAll(r.values));
    }
    out[name] = '${rows.length}:$h';
  }
  return out;
}
