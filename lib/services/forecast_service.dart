import '../database/database_helper.dart';
import '../models/stock_movement.dart';

/// Days-of-stock estimate for one product.
class StockForecast {
  const StockForecast({
    required this.productId,
    required this.name,
    required this.onHand,
    required this.avgDailyOut,
    required this.daysOfStock,
    required this.suggestedOrder,
  });
  final int productId;
  final String name;
  final double onHand;
  final double avgDailyOut;

  /// null = no sales in the window (cannot estimate).
  final double? daysOfStock;
  final double suggestedOrder;
}

/// S4-13: forecasting-lite. Average daily net sales (sale movements minus
/// their cancellations/returns, base units) over the last [windowDays];
/// days of stock = on hand / average; suggested order = quantity to cover
/// [coverDays] beyond today's stock. Read-only, offline.
class ForecastService {
  ForecastService._();

  static StockForecast compute({
    required int productId,
    required String name,
    required double onHand,
    required double netOut,
    required int windowDays,
    required int coverDays,
  }) {
    final avg = windowDays <= 0 || netOut <= 0 ? 0.0 : netOut / windowDays;
    final need = avg * coverDays - (onHand > 0 ? onHand : 0);
    return StockForecast(
      productId: productId,
      name: name,
      onHand: onHand,
      avgDailyOut: avg,
      daysOfStock: avg == 0 ? null : (onHand > 0 ? onHand : 0) / avg,
      suggestedOrder: need > 0 ? need : 0,
    );
  }

  static Future<List<StockForecast>> forecast({
    int windowDays = 30,
    int coverDays = 30,
    DateTime? asOf,
  }) async {
    final now = asOf ?? DateTime.now();
    final from = DateTime(now.year, now.month, now.day - windowDays);
    final db = await DatabaseHelper.instance.database;
    final out = await db.rawQuery(
      '''
      SELECT sm.product_id AS pid, -SUM(sm.quantity) AS q
      FROM stock_movements sm JOIN documents d ON d.id = sm.reference_document_id
      WHERE d.type IN ('invoice', 'sales_return') AND sm.type IN (?, ?, ?)
        AND sm.date >= ?
      GROUP BY sm.product_id
      ''',
      [
        StockMovement.typeSale,
        StockMovement.typeCancellation,
        StockMovement.typeSaleReturn,
        from.toIso8601String(),
      ],
    );
    final net = {
      for (final r in out) r['pid'] as int: (r['q'] as num?)?.toDouble() ?? 0,
    };
    final products = await db.query(
      'products',
      columns: ['id', 'name', 'stock_quantity'],
      where: "type = 'product'",
    );
    final list = [
      for (final p in products)
        compute(
          productId: p['id'] as int,
          name: p['name'] as String? ?? '',
          onHand: (p['stock_quantity'] as num?)?.toDouble() ?? 0,
          netOut: net[p['id']] ?? 0,
          windowDays: windowDays,
          coverDays: coverDays,
        ),
    ];
    list.sort(
      (a, b) => (a.daysOfStock ?? double.infinity).compareTo(
        b.daysOfStock ?? double.infinity,
      ),
    );
    return list;
  }
}
