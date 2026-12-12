import '../database/database_helper.dart';
import '../utils/money_utils.dart';
import 'access/access_context.dart';
import 'access/access_guard.dart';
import 'access/audit_service.dart';
import 'access/permission_registry.dart';

/// Coded batch error (localized by `batchErrorMessage`).
class BatchException implements Exception {
  const BatchException(this.code);
  final String code;
  static const invalidBatch = 'invalid_batch';
  static const invalidQuantity = 'invalid_quantity';
  static const notStocked = 'not_stocked';
  static const notFound = 'not_found';
  @override
  String toString() => 'BatchException($code)';
}

class StockBatch {
  const StockBatch({
    required this.id,
    required this.productId,
    required this.batchNo,
    required this.expiryDate,
    required this.quantity,
    required this.receivedDate,
    this.productName,
  });
  final int id;
  final int productId;
  final String batchNo;
  final DateTime? expiryDate;
  final double quantity;
  final DateTime receivedDate;
  final String? productName;

  factory StockBatch.fromMap(Map<String, Object?> m) => StockBatch(
    id: m['id'] as int,
    productId: m['product_id'] as int,
    batchNo: m['batch_no'] as String? ?? '',
    expiryDate: m['expiry_date'] == null
        ? null
        : DateTime.tryParse(m['expiry_date'] as String),
    quantity: (m['quantity'] as num?)?.toDouble() ?? 0,
    receivedDate:
        DateTime.tryParse(m['received_date'] as String? ?? '') ??
        DateTime(1970),
    productName: m['product_name'] as String?,
  );
}

/// One batch with its derived remaining quantity.
class BatchBalance {
  const BatchBalance(this.batch, this.remaining);
  final StockBatch batch;
  final double remaining;
}

/// Derived FEFO split of a product's on-hand stock over its batches.
class BatchSplit {
  const BatchSplit(this.balances, this.unbatched);
  final List<BatchBalance> balances;

  /// On-hand stock not covered by any batch label (older/unlabelled).
  final double unbatched;
}

/// S4-04: batch/lot numbers with expiry dates, optional per product.
///
/// Batches are labels on received quantities; they never write stock or
/// cost (StockLedger stays the only stock writer, INV-16) and never post.
/// What is left of each batch is derived: outgoing stock is assumed to leave
/// first-expiry-first-out (unlabelled stock first, then the earliest
/// expiry), so today's on-hand is spread from the latest-expiring batch
/// backwards. Choosing a batch on a sale line is not supported yet.
class BatchService {
  BatchService._();

  /// Pure FEFO split ([batches] in any order).
  static BatchSplit split(double onHand, List<StockBatch> batches) {
    final order = [...batches]
      ..sort((a, b) {
        final ea = a.expiryDate, eb = b.expiryDate;
        if (ea == null && eb == null) return a.id.compareTo(b.id);
        if (ea == null) return 1; // no expiry: kept longest
        if (eb == null) return -1;
        final c = ea.compareTo(eb);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
    var left = onHand < 0 ? 0.0 : onHand;
    final rem = <int, double>{};
    for (final b in order.reversed) {
      final take = b.quantity < left ? b.quantity : left;
      rem[b.id] = take;
      left -= take;
    }
    return BatchSplit([
      for (final b in order) BatchBalance(b, rem[b.id] ?? 0),
    ], left);
  }

  static Future<int> add({
    required int productId,
    required String batchNo,
    required double quantity,
    DateTime? expiryDate,
    DateTime? receivedDate,
    int? documentId,
    String? notes,
  }) async {
    AccessGuard.require(PermissionRegistry.stockAdjust);
    final no = batchNo.trim();
    if (no.isEmpty || no.length > 60) {
      throw const BatchException(BatchException.invalidBatch);
    }
    if (!MoneyUtils.isValidAmount(quantity) || quantity <= 0) {
      throw const BatchException(BatchException.invalidQuantity);
    }
    final db = await DatabaseHelper.instance.database;
    return db.transaction((txn) async {
      final p = await txn.query(
        'products',
        columns: ['type'],
        where: 'id = ?',
        whereArgs: [productId],
      );
      if (p.isEmpty || (p.first['type'] as String? ?? 'product') != 'product') {
        throw const BatchException(BatchException.notStocked);
      }
      String? day(DateTime? d) => d == null
          ? null
          : DateTime(d.year, d.month, d.day).toIso8601String().substring(0, 10);
      final id = await txn.insert('stock_batches', {
        'product_id': productId,
        'batch_no': no,
        'expiry_date': day(expiryDate),
        'quantity': quantity,
        'received_date': day(receivedDate ?? DateTime.now()),
        'document_id': documentId,
        'notes': notes,
        'created_at': DateTime.now().toIso8601String(),
        'created_by': AccessContext.currentUserId,
      });
      await AuditService.instance.logEvent(
        txn,
        'batch_added',
        entityType: 'product',
        entityId: productId,
        details: 'batch=$no qty=$quantity expiry=${day(expiryDate)}',
      );
      return id;
    });
  }

  /// Voids a mistaken label (kept for audit, excluded everywhere).
  static Future<void> voidBatch(int id) async {
    AccessGuard.require(PermissionRegistry.stockAdjust);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final c = await txn.update(
        'stock_batches',
        {'is_voided': 1},
        where: 'id = ? AND is_voided = 0',
        whereArgs: [id],
      );
      if (c == 0) throw const BatchException(BatchException.notFound);
      await AuditService.instance.logEvent(
        txn,
        'batch_voided',
        entityType: 'stock_batch',
        entityId: id,
      );
    });
  }

  static Future<List<StockBatch>> _batches({int? productId}) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.rawQuery(
      'SELECT b.*, p.name AS product_name FROM stock_batches b '
      'JOIN products p ON p.id = b.product_id '
      'WHERE b.is_voided = 0 ${productId == null ? '' : 'AND b.product_id = ?'} '
      'ORDER BY b.id',
      [?productId],
    );
    return rows.map(StockBatch.fromMap).toList();
  }

  static Future<BatchSplit> forProduct(int productId) async {
    final db = await DatabaseHelper.instance.database;
    final p = await db.query(
      'products',
      columns: ['stock_quantity'],
      where: 'id = ?',
      whereArgs: [productId],
    );
    final onHand = p.isEmpty
        ? 0.0
        : (p.first['stock_quantity'] as num?)?.toDouble() ?? 0.0;
    return split(onHand, await _batches(productId: productId));
  }

  /// Batches with stock left that expire on or before [asOf] + [withinDays]
  /// (already expired included), earliest first.
  static Future<List<BatchBalance>> expiring({
    int withinDays = 30,
    DateTime? asOf,
  }) async {
    final now = asOf ?? DateTime.now();
    final limit = DateTime(now.year, now.month, now.day + withinDays);
    final all = await _batches();
    final byProduct = <int, List<StockBatch>>{};
    for (final b in all) {
      byProduct.putIfAbsent(b.productId, () => []).add(b);
    }
    final db = await DatabaseHelper.instance.database;
    final out = <BatchBalance>[];
    for (final e in byProduct.entries) {
      final p = await db.query(
        'products',
        columns: ['stock_quantity'],
        where: 'id = ?',
        whereArgs: [e.key],
      );
      final onHand = p.isEmpty
          ? 0.0
          : (p.first['stock_quantity'] as num?)?.toDouble() ?? 0.0;
      for (final bb in split(onHand, e.value).balances) {
        final x = bb.batch.expiryDate;
        if (bb.remaining > 1e-9 && x != null && !x.isAfter(limit)) {
          out.add(bb);
        }
      }
    }
    out.sort((a, b) => a.batch.expiryDate!.compareTo(b.batch.expiryDate!));
    return out;
  }
}
