import 'package:sqflite/sqflite.dart';
import '../database/database_helper.dart';
import '../models/stock_movement.dart';
import '../utils/money_utils.dart';
import 'access/access_context.dart';
import 'access/access_guard.dart';
import 'access/audit_service.dart';
import 'access/permission_registry.dart';
import 'accounting/stock_ledger.dart';

/// Coded warehouse error (localized by `warehouseErrorMessage`).
class WarehouseException implements Exception {
  const WarehouseException(this.code);
  final String code;
  static const disabled = 'disabled';
  static const invalidName = 'invalid_name';
  static const invalidWarehouse = 'invalid_warehouse';
  static const sameWarehouse = 'same_warehouse';
  static const invalidQuantity = 'invalid_quantity';
  static const insufficient = 'insufficient';
  static const notStocked = 'not_stocked';
  static const defaultLocked = 'default_locked';
  static const hasStock = 'has_stock';
  @override
  String toString() => 'WarehouseException($code)';
}

class Warehouse {
  const Warehouse({
    required this.id,
    required this.name,
    required this.isDefault,
    required this.isActive,
  });
  final int id;
  final String name;
  final bool isDefault;
  final bool isActive;
  factory Warehouse.fromMap(Map<String, Object?> m) => Warehouse(
    id: m['id'] as int,
    name: m['name'] as String? ?? '',
    isDefault: (m['is_default'] as int? ?? 0) == 1,
    isActive: (m['is_active'] as int? ?? 1) == 1,
  );
}

/// S4-03: warehouses and stock transfers. A transfer is a pair of
/// `transfer` movements (out of the source, into the target) written through
/// [StockLedger] in one transaction: product totals, average cost and the
/// journal are unchanged (same goods, same cost), only the location moves.
class WarehouseService {
  WarehouseService._();

  static Future<Database> get _db => DatabaseHelper.instance.database;

  static Future<List<Warehouse>> list({bool activeOnly = false}) async {
    final db = await _db;
    final rows = await db.query(
      'warehouses',
      where: activeOnly ? 'is_active = 1' : null,
      orderBy: 'is_default DESC, id ASC',
    );
    return rows.map(Warehouse.fromMap).toList();
  }

  static String _name(String name) {
    final n = name.trim();
    if (n.isEmpty || n.length > 80) {
      throw const WarehouseException(WarehouseException.invalidName);
    }
    return n;
  }

  static Future<int> add(String name) async {
    AccessGuard.require(PermissionRegistry.warehousesManage);
    final n = _name(name);
    final db = await _db;
    return db.transaction((txn) async {
      final id = await txn.insert('warehouses', {
        'name': n,
        'is_default': 0,
        'is_active': 1,
        'created_at': DateTime.now().toIso8601String(),
      });
      await AuditService.instance.logEvent(
        txn,
        'warehouse_added',
        entityType: 'warehouse',
        entityId: id,
        details: n,
      );
      return id;
    });
  }

  static Future<void> rename(int id, String name) async {
    AccessGuard.require(PermissionRegistry.warehousesManage);
    final n = _name(name);
    final db = await _db;
    await db.transaction((txn) async {
      final c = await txn.update(
        'warehouses',
        {'name': n},
        where: 'id = ?',
        whereArgs: [id],
      );
      if (c == 0) {
        throw const WarehouseException(WarehouseException.invalidWarehouse);
      }
      await AuditService.instance.logEvent(
        txn,
        'warehouse_renamed',
        entityType: 'warehouse',
        entityId: id,
        details: n,
      );
    });
  }

  /// Deactivating needs an empty warehouse; the default one stays active.
  static Future<void> setActive(int id, bool active) async {
    AccessGuard.require(PermissionRegistry.warehousesManage);
    if (id == DatabaseHelper.defaultWarehouseId) {
      throw const WarehouseException(WarehouseException.defaultLocked);
    }
    final db = await _db;
    await db.transaction((txn) async {
      if (!active) {
        final r = await txn.rawQuery(
          'SELECT product_id FROM stock_movements WHERE warehouse_id = ? '
          'GROUP BY product_id HAVING ABS(SUM(quantity)) > 1e-9 LIMIT 1',
          [id],
        );
        if (r.isNotEmpty) {
          throw const WarehouseException(WarehouseException.hasStock);
        }
      }
      final c = await txn.update(
        'warehouses',
        {'is_active': active ? 1 : 0},
        where: 'id = ?',
        whereArgs: [id],
      );
      if (c == 0) {
        throw const WarehouseException(WarehouseException.invalidWarehouse);
      }
      await AuditService.instance.logEvent(
        txn,
        'warehouse_active_changed',
        entityType: 'warehouse',
        entityId: id,
        details: 'active=$active',
      );
    });
  }

  /// On-hand per active-or-holding warehouse for [productId].
  static Future<Map<int, double>> stockByWarehouse(int productId) async {
    final db = await _db;
    final out = <int, double>{};
    for (final w in await list()) {
      final q = await DatabaseHelper.instance.warehouseOnHand(
        db,
        productId,
        w.id,
      );
      if (w.isActive || q.abs() > 1e-9) out[w.id] = q;
    }
    return out;
  }

  /// Moves [quantity] base units of [productId] between warehouses.
  /// Needs warehouses ON, `warehouses.manage`, an open period, a stocked
  /// product and enough on hand in the source. Returns the transfer id.
  static Future<int> transfer({
    required int productId,
    required int fromWarehouseId,
    required int toWarehouseId,
    required double quantity,
    DateTime? date,
    String? notes,
  }) async {
    AccessGuard.require(PermissionRegistry.warehousesManage);
    if (!MoneyUtils.isValidAmount(quantity) || quantity <= 0) {
      throw const WarehouseException(WarehouseException.invalidQuantity);
    }
    if (fromWarehouseId == toWarehouseId) {
      throw const WarehouseException(WarehouseException.sameWarehouse);
    }
    final helper = DatabaseHelper.instance;
    final when = date ?? DateTime.now();
    final db = await _db;
    return db.transaction((txn) async {
      if (!await helper.isWarehousesEnabled(txn: txn)) {
        throw const WarehouseException(WarehouseException.disabled);
      }
      await helper.assertPeriodOpen(when, txn: txn);
      for (final id in [fromWarehouseId, toWarehouseId]) {
        final w = await txn.query(
          'warehouses',
          where: 'id = ? AND is_active = 1',
          whereArgs: [id],
        );
        if (w.isEmpty) {
          throw const WarehouseException(WarehouseException.invalidWarehouse);
        }
      }
      final p = await txn.query(
        'products',
        columns: ['type', 'average_cost'],
        where: 'id = ?',
        whereArgs: [productId],
      );
      if (p.isEmpty || (p.first['type'] as String? ?? 'product') != 'product') {
        throw const WarehouseException(WarehouseException.notStocked);
      }
      final onHand = await helper.warehouseOnHand(
        txn,
        productId,
        fromWarehouseId,
      );
      if (quantity - onHand > 1e-9) {
        throw const WarehouseException(WarehouseException.insufficient);
      }
      final avg = (p.first['average_cost'] as num?)?.toDouble();
      final status = avg == null
          ? StockMovement.costStatusUnknown
          : StockMovement.costStatusKnown;
      final outId = await StockLedger.record(
        txn,
        productId: productId,
        deltaQuantity: -quantity,
        type: StockMovement.typeTransfer,
        date: when,
        notes: notes,
        unitCost: avg,
        costStatus: status,
        warehouseId: fromWarehouseId,
      );
      final inId = await StockLedger.record(
        txn,
        productId: productId,
        deltaQuantity: quantity,
        type: StockMovement.typeTransfer,
        date: when,
        notes: notes,
        unitCost: avg,
        costStatus: status,
        targetMovementId: outId,
        warehouseId: toWarehouseId,
      );
      final id = await txn.insert('stock_transfers', {
        'product_id': productId,
        'from_warehouse_id': fromWarehouseId,
        'to_warehouse_id': toWarehouseId,
        'quantity': quantity,
        'transfer_date': when.toIso8601String(),
        'notes': notes,
        'out_movement_id': outId,
        'in_movement_id': inId,
        'created_at': DateTime.now().toIso8601String(),
        'created_by': AccessContext.currentUserId,
      });
      await AuditService.instance.logEvent(
        txn,
        'stock_transferred',
        entityType: 'product',
        entityId: productId,
        details: 'from=$fromWarehouseId to=$toWarehouseId qty=$quantity',
      );
      return id;
    });
  }
}
