import 'package:sqflite/sqflite.dart';

import '../database/database_helper.dart';
import '../models/stock_movement.dart';
import 'access/access_guard.dart';
import 'access/audit_service.dart';
import 'access/permission_registry.dart';

/// FIFO view of one product next to the book (weighted-average) figures.
class FifoProductValuation {
  const FifoProductValuation({
    required this.productId,
    required this.name,
    required this.bookQuantity,
    required this.bookValue,
    required this.fifoQuantity,
    required this.fifoValue,
    required this.reliable,
  });
  final int productId;
  final String name;
  final double bookQuantity;
  final double bookValue;
  final double fifoQuantity;
  final double fifoValue;

  /// False when a layer has no known cost, the movements do not add up to
  /// the book quantity (legacy rows) or stock went negative on the way.
  final bool reliable;
  double get difference => fifoValue - bookValue;
}

/// S4-05: FIFO costing as an OPTION, default OFF (`fifo_costing_enabled`).
///
/// Weighted average stays the costing method of the books: StockLedger,
/// COGS postings, the journal and the derived ledger are untouched, so
/// journal/derived parity (INV-18) cannot move. When the flag is ON the app
/// shows a FIFO valuation of stock (layers rebuilt from `stock_movements`
/// at their recorded unit cost, outflows consuming the oldest layers) next
/// to the book value, so an owner can see what FIFO would give. Posting
/// FIFO COGS is not implemented (it needs layer consumption at posting time
/// mirrored in the derived ledger and device testing of every report).
class FifoValuationService {
  FifoValuationService._();

  static const String setting = 'fifo_costing_enabled';

  static Future<bool> isEnabled({DatabaseExecutor? txn}) async =>
      (await DatabaseHelper.instance.getSetting(setting, txn: txn)) == 'true';

  /// `settings.manage`; audited.
  static Future<void> setEnabled(bool enabled) async {
    AccessGuard.require(PermissionRegistry.settingsManage);
    final helper = DatabaseHelper.instance;
    final db = await helper.database;
    await db.transaction((txn) async {
      final old = await isEnabled(txn: txn);
      if (old == enabled) return;
      await helper.setSetting(setting, enabled ? 'true' : 'false', txn: txn);
      await AuditService.instance.logEvent(
        txn,
        'fifo_costing_changed',
        entityType: 'setting',
        details: 'enabled=$old->$enabled',
      );
    });
  }

  /// Pure FIFO replay of signed movements (in order). Returns remaining
  /// quantity, value and whether every consumed/remaining unit had a cost.
  static ({double quantity, double value, bool reliable}) replay(
    List<({double quantity, double? unitCost})> movements,
  ) {
    final layers = <List<double?>>[]; // [qty, unitCost]
    var reliable = true;
    var deficit = 0.0; // oversold units waiting for stock
    for (final m in movements) {
      if (m.quantity > 0) {
        var q = m.quantity;
        if (deficit > 0) {
          final fill = q < deficit ? q : deficit;
          deficit -= fill;
          q -= fill;
        }
        if (q > 1e-12) {
          if (m.unitCost == null) reliable = false;
          layers.add([q, m.unitCost]);
        }
      } else if (m.quantity < 0) {
        var need = -m.quantity;
        while (need > 1e-12 && layers.isNotEmpty) {
          final l = layers.first;
          final take = l[0]! < need ? l[0]! : need;
          l[0] = l[0]! - take;
          need -= take;
          if (l[0]! <= 1e-12) layers.removeAt(0);
        }
        if (need > 1e-12) {
          deficit += need;
          reliable = false;
        }
      }
    }
    var qty = 0.0, value = 0.0;
    for (final l in layers) {
      qty += l[0]!;
      value += l[0]! * (l[1] ?? 0);
    }
    return (quantity: qty - deficit, value: value, reliable: reliable);
  }

  /// FIFO vs book valuation of every stocked product (needs
  /// `stock.view_cost`).
  static Future<List<FifoProductValuation>> valuation() async {
    AccessGuard.require(PermissionRegistry.stockViewCost);
    final db = await DatabaseHelper.instance.database;
    final products = await db.query(
      'products',
      columns: ['id', 'name', 'stock_quantity', 'average_cost'],
      where: "type = 'product'",
      orderBy: 'name',
    );
    final rows = await db.rawQuery(
      'SELECT product_id, quantity, unit_cost, type FROM stock_movements '
      'ORDER BY product_id, date, id',
    );
    final byProduct = <int, List<({double quantity, double? unitCost})>>{};
    for (final r in rows) {
      if (r['type'] == StockMovement.typeTransfer) continue; // net zero
      byProduct.putIfAbsent(r['product_id'] as int, () => []).add((
        quantity: (r['quantity'] as num).toDouble(),
        unitCost: (r['unit_cost'] as num?)?.toDouble(),
      ));
    }
    return [
      for (final p in products)
        () {
          final id = p['id'] as int;
          final q = (p['stock_quantity'] as num?)?.toDouble() ?? 0;
          final avg = (p['average_cost'] as num?)?.toDouble();
          final f = replay(byProduct[id] ?? const []);
          return FifoProductValuation(
            productId: id,
            name: p['name'] as String? ?? '',
            bookQuantity: q,
            bookValue: q * (avg ?? 0),
            fifoQuantity: f.quantity,
            fifoValue: f.value,
            reliable:
                f.reliable && avg != null && (f.quantity - q).abs() < 1e-6,
          );
        }(),
    ];
  }
}
