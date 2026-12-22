import 'dart:math' as math;

import 'package:sqflite/sqflite.dart';

import '../models/document_status.dart';
import '../models/product.dart';
import '../models/stock_movement.dart';
import '../services/inventory_costing_service.dart';

/// The reviewed stock writer of sync mode (exempted in the single stock
/// writer guard, like the restore path). It runs only while sync is on and
/// only inside a sync transaction.
///
/// Contract 1.4 and 5.2: stock is Σ synced movements + Σ effects of the
/// winning revisions of live, non-draft, non-cancelled documents; it is
/// recomputed from all facts, never incrementally, so the arrival order
/// does not matter. Document movements are derived per device from the
/// winning revision with exact quantities (no clamping, never refused;
/// negative stock is allowed and shown, as offline overselling is today).
abstract final class SyncStockWriter {
  static const String provenanceDocument = 'sync_document';
  static const String provenanceBaseline = 'sync_baseline';
  static const double _eps = 1e-9;

  static const Map<String, (String, int)> _effects = {
    'invoice': (StockMovement.typeSale, -1),
    'purchase': (StockMovement.typePurchase, 1),
    'sales_return': (StockMovement.typeSaleReturn, 1),
    'purchase_return': (StockMovement.typePurchaseReturn, -1),
  };

  static double _d(Object? v) => (v as num?)?.toDouble() ?? 0.0;

  /// The movements a document implies, one per stock line.
  static Future<List<Map<String, Object?>>> _canonical(
    DatabaseExecutor txn,
    int docId,
  ) async {
    final docs = await txn.rawQuery(
      'SELECT id, type, status, date, warehouse_id FROM documents WHERE id = ?',
      [docId],
    );
    if (docs.isEmpty) return const [];
    final doc = docs.first;
    final effect = _effects[doc['type']];
    final status = doc['status'] as String?;
    if (effect == null ||
        status == DocumentStatus.draft ||
        status == DocumentStatus.cancelled) {
      return const [];
    }
    final items = await txn.rawQuery(
      'SELECT di.*, p.type AS product_type FROM document_items di '
      'JOIN products p ON p.id = di.product_id WHERE di.document_id = ?',
      [docId],
    );
    final out = <Map<String, Object?>>[];
    for (final it in items) {
      final type = it['product_type'] as String? ?? 'product';
      if (type != 'product') continue;
      final factor = (it['unit_conversion_factor'] as num?)?.toDouble() ?? 1.0;
      final base =
          (it['base_quantity'] as num?)?.toDouble() ?? _d(it['quantity']) * factor;
      if (base.abs() < _eps) continue;
      final qty = effect.$2 * base;
      final unit = ((it['unit_cost'] ?? it['provisional_unit_cost']) as num?)
          ?.toDouble();
      out.add({
        'product_id': it['product_id'],
        'type': effect.$1,
        'quantity': qty,
        'reference_document_id': docId,
        'date': doc['date'],
        'unit_cost': unit,
        'total_cost': unit == null ? null : qty.abs() * unit,
        'cost_status': unit == null
            ? StockMovement.costStatusUnknown
            : StockMovement.costStatusKnown,
        'provenance': provenanceDocument,
        if (doc['warehouse_id'] != null) 'warehouse_id': doc['warehouse_id'],
      });
    }
    return out;
  }

  static Map<int, double> _byProduct(Iterable<Map<String, Object?>> rows) {
    final m = <int, double>{};
    for (final r in rows) {
      final p = (r['product_id'] as num).toInt();
      m[p] = (m[p] ?? 0) + _d(r['quantity']);
    }
    return m;
  }

  /// One movement as compared: product, quantity, unit cost and date
  /// (rounded), so a revision's movements are the same rows everywhere.
  static String _sig(Map<String, Object?> m) {
    String r(Object? v) => v == null ? '-' : ((v as num) * 1e6).round().toString();
    return '${m['product_id']}|${r(m['quantity'])}|${r(m['unit_cost'])}|${m['date']}';
  }

  /// Brings the movements of document [docId] to what its current revision
  /// implies. The app's own rows are kept when they are exactly those rows
  /// (the usual case); an edit history (sale plus reversal) or a clamped
  /// oversell is replaced, because average cost replays every costed
  /// incoming row. Returns the products whose stock or cost may change.
  static Future<Set<int>> syncDocument(DatabaseExecutor txn, int docId) async {
    final want = await _canonical(txn, docId);
    final have = await txn.rawQuery(
      'SELECT product_id, quantity, unit_cost, date FROM stock_movements '
      'WHERE reference_document_id = ? AND quantity != 0',
      [docId],
    );
    final a = _byProduct(want);
    final b = _byProduct(have);
    final keys = {...a.keys, ...b.keys};
    final wantSig = [for (final m in want) _sig(m)]..sort();
    final haveSig = [for (final m in have) _sig(m)]..sort();
    final zeroMarkers = await txn.rawQuery(
      'SELECT 1 FROM stock_movements WHERE reference_document_id = ? AND quantity = 0 LIMIT 1',
      [docId],
    );
    if (zeroMarkers.isEmpty && wantSig.join(',') == haveSig.join(',')) {
      return const {};
    }
    await txn.delete(
      'stock_movements',
      where: 'reference_document_id = ?',
      whereArgs: [docId],
    );
    for (final m in want) {
      await txn.insert('stock_movements', m);
    }
    return keys;
  }

  /// Removes the derived movements of a document about to be deleted.
  static Future<Set<int>> dropDocument(DatabaseExecutor txn, int docId) async {
    final have = await txn.rawQuery(
      'SELECT DISTINCT product_id FROM stock_movements '
      'WHERE reference_document_id = ?',
      [docId],
    );
    await txn.delete(
      'stock_movements',
      where: 'reference_document_id = ?',
      whereArgs: [docId],
    );
    return {for (final r in have) (r['product_id'] as num).toInt()};
  }

  /// Inserts a synced movement fact (no document). Returns its local id.
  static Future<int> insertFact(
    DatabaseExecutor txn,
    Map<String, Object?> values,
  ) => txn.insert('stock_movements', values);

  /// Recomputes stock, average cost and cost status of [products] from
  /// all their movements (contract 1.4). Average cost is a deterministic
  /// replay ordered by (date, row sync id): the app's weighted average for
  /// known incoming costs, the incoming cost when stock was empty, and
  /// "unknown" when stock with an unknown cost remains.
  static Future<void> recompute(
    DatabaseExecutor txn,
    Iterable<int> products,
  ) async {
    for (final pid in products.toSet()) {
      final p = await txn.rawQuery(
        'SELECT type FROM products WHERE id = ?',
        [pid],
      );
      if (p.isEmpty || (p.first['type'] as String? ?? 'product') != 'product') {
        continue;
      }
      final rows = await txn.rawQuery(
        'SELECT sm.quantity, sm.unit_cost, sm.date, '
        "COALESCE(sm.sync_id, d.sync_id, '') AS k "
        'FROM stock_movements sm '
        'LEFT JOIN documents d ON d.id = sm.reference_document_id '
        'WHERE sm.product_id = ? '
        'ORDER BY sm.date, k, sm.quantity, sm.unit_cost',
        [pid],
      );
      var stock = 0.0;
      double? avg;
      var known = false;
      for (final r in rows) {
        final q = _d(r['quantity']);
        final c = (r['unit_cost'] as num?)?.toDouble();
        if (q > _eps) {
          if (c != null) {
            if (known && avg != null && stock > 0) {
              avg = InventoryCostingService.calculateNewWeightedAverage(
                currentStock: stock,
                currentAvgCost: avg,
                incomingQty: q,
                incomingUnitCost: c,
              );
            } else {
              known = stock <= 0;
              avg = c;
            }
          } else if (stock > 0) {
            known = false;
          }
        }
        stock += q;
      }
      // Rounding noise of the sums must not show as a tiny stock.
      stock = (stock * 1e9).roundToDouble() / 1e9;
      await txn.update(
        'products',
        {
          'stock_quantity': stock,
          'average_cost': avg,
          'cost_status': known && avg != null
              ? Product.costStatusKnown
              : Product.costStatusUnknown,
        },
        where: 'id = ?',
        whereArgs: [pid],
      );
    }
  }

  /// Founding (contract 2.3, "the sealer turns every existing row into
  /// ops"): the movement set must explain today's stock, or a device that
  /// joins from a snapshot would show other numbers. Document movements
  /// are brought to their revisions, then each product whose stock is not
  /// the sum of its movements gets one `sync_baseline` adjustment fact for
  /// the difference. Stock quantities on this device do not change.
  /// Returns the number of baseline facts written.
  static Future<int> baseline(DatabaseExecutor txn, DateTime now) async {
    final before = {
      for (final r in await txn.rawQuery(
        "SELECT id, stock_quantity, average_cost FROM products "
        "WHERE COALESCE(type, 'product') = 'product'",
      ))
        (r['id'] as num).toInt(): (_d(r['stock_quantity']), r['average_cost']),
    };
    final docs = await txn.rawQuery(
      "SELECT id FROM documents WHERE type IN "
      "('invoice', 'purchase', 'sales_return', 'purchase_return')",
    );
    for (final d in docs) {
      await syncDocument(txn, (d['id'] as num).toInt());
    }
    final sums = {
      for (final r in await txn.rawQuery(
        'SELECT product_id, SUM(quantity) AS q FROM stock_movements '
        'GROUP BY product_id',
      ))
        (r['product_id'] as num).toInt(): _d(r['q']),
    };
    var written = 0;
    for (final e in before.entries) {
      final diff = e.value.$1 - (sums[e.key] ?? 0);
      if (diff.abs() < 1e-6) continue;
      final unit = (e.value.$2 as num?)?.toDouble();
      await insertFact(txn, {
        'product_id': e.key,
        'type': StockMovement.typeAdjustment,
        'quantity': diff,
        'date': now.toIso8601String(),
        'unit_cost': unit,
        'total_cost': unit == null ? null : diff.abs() * unit,
        'cost_status': unit == null
            ? StockMovement.costStatusUnknown
            : StockMovement.costStatusKnown,
        'provenance': provenanceBaseline,
        'reason': provenanceBaseline,
      });
      written++;
    }
    await recompute(txn, before.keys);
    return written;
  }

  /// Largest difference between stored stock and the sum of movements
  /// (diagnostics and tests).
  static Future<double> maxStockDrift(DatabaseExecutor txn) async {
    final rows = await txn.rawQuery(
      'SELECT p.stock_quantity AS s, '
      '(SELECT COALESCE(SUM(quantity), 0) FROM stock_movements m '
      'WHERE m.product_id = p.id) AS q FROM products p '
      "WHERE COALESCE(p.type, 'product') = 'product'",
    );
    var worst = 0.0;
    for (final r in rows) {
      worst = math.max(worst, (_d(r['s']) - _d(r['q'])).abs());
    }
    return worst;
  }
}
