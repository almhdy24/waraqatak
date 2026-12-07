import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import '../database/database_helper.dart';
import 'access/access_context.dart';
import 'access/access_guard.dart';
import 'access/permission_registry.dart';

/// S2-13: one recorded change of a product price or average cost.
class PriceHistoryEntry {
  final int id;
  final int productId;
  final String
  field; // sale_price | purchase_price | wholesale_price | average_cost
  final double? oldValue;
  final double? newValue;
  final DateTime changedAt;
  final String? source;
  final String? reason;
  final String? userId;

  const PriceHistoryEntry({
    required this.id,
    required this.productId,
    required this.field,
    required this.oldValue,
    required this.newValue,
    required this.changedAt,
    this.source,
    this.reason,
    this.userId,
  });

  factory PriceHistoryEntry.fromMap(Map<String, Object?> m) =>
      PriceHistoryEntry(
        id: m['id'] as int,
        productId: m['product_id'] as int,
        field: m['field'] as String,
        oldValue: (m['old_value'] as num?)?.toDouble(),
        newValue: (m['new_value'] as num?)?.toDouble(),
        changedAt: DateTime.parse(m['changed_at'] as String),
        source: m['source'] as String?,
        reason: m['reason'] as String?,
        userId: m['user_id'] as String?,
      );
}

abstract final class PriceHistorySources {
  static const String productEdit = 'product_edit';
  static const String bulkPricing = 'bulk_pricing';
  static const String bulkPricingUndo = 'bulk_pricing_undo';
  static const String referencePricing = 'reference_pricing';
  static const String restore = 'restore';
}

/// S2-13: price/cost history. Rows are written by SQLite triggers on
/// `products` (see `DatabaseHelper.ensurePriceHistory`), so every writer is
/// covered and the row is part of the same transaction as the change.
/// Writers that know why a price changed set a context (source, reason,
/// user) for the duration of their update. The table is append-only
/// (triggers refuse UPDATE, and DELETE outside a backup restore).
class PriceHistoryService {
  PriceHistoryService._();

  /// Runs [body] with the history context set to [source]/[reason] and the
  /// current user, then restores the previous context (contexts nest).
  /// Must be called inside the transaction that performs the change.
  static Future<T> withContext<T>(
    DatabaseExecutor txn, {
    required String source,
    String? reason,
    required Future<T> Function() body,
  }) async {
    final prev = await txn.query('price_history_context', where: 'id = 1');
    final trimmed = reason?.trim();
    await txn.rawInsert(
      'INSERT OR REPLACE INTO price_history_context (id, source, reason, user_id) '
      'VALUES (1, ?, ?, ?)',
      [
        source,
        (trimmed == null || trimmed.isEmpty) ? null : trimmed,
        AccessContext.currentUserId,
      ],
    );
    try {
      return await body();
    } finally {
      if (prev.isEmpty) {
        await txn.delete('price_history_context', where: 'id = 1');
      } else {
        await txn.rawInsert(
          'INSERT OR REPLACE INTO price_history_context (id, source, reason, user_id) '
          'VALUES (1, ?, ?, ?)',
          [prev.first['source'], prev.first['reason'], prev.first['user_id']],
        );
      }
    }
  }

  /// Fields the current user may see: sale/wholesale prices need
  /// `products.view`; purchase price and average cost `products.view_cost`.
  static List<String> visibleFields() => [
    if (AccessGuard.can(PermissionRegistry.productsView)) ...[
      'sale_price',
      'wholesale_price',
    ],
    if (AccessGuard.can(PermissionRegistry.productsViewCost)) ...[
      'purchase_price',
      'average_cost',
    ],
  ];

  /// History of [productId] the current user may see, newest first.
  static Future<List<PriceHistoryEntry>> getHistory(
    int productId, {
    int limit = 500,
  }) async {
    final fields = visibleFields();
    if (fields.isEmpty) return const [];
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'price_history',
      where:
          'product_id = ? AND field IN (${List.filled(fields.length, '?').join(', ')})',
      whereArgs: [productId, ...fields],
      orderBy: 'id DESC',
      limit: limit,
    );
    return rows.map(PriceHistoryEntry.fromMap).toList();
  }
}
