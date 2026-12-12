import '../database/database_helper.dart';
import '../models/product.dart';
import '../utils/money_utils.dart';
import 'access/access_guard.dart';
import 'access/audit_service.dart';
import 'access/permission_registry.dart';
import 'product_service.dart';

/// Coded error (localized by `variantBundleErrorMessage`).
class VariantBundleException implements Exception {
  const VariantBundleException(this.code);
  final String code;
  static const invalidParent = 'invalid_parent';
  static const invalidLabel = 'invalid_label';
  static const invalidComponent = 'invalid_component';
  static const invalidQuantity = 'invalid_quantity';
  @override
  String toString() => 'VariantBundleException($code)';
}

/// S4-06: variants and bundles (definitions only).
///
/// A variant (size/colour...) is an ordinary product with its own price,
/// stock and barcode, linked to a parent product for grouping, so every
/// stock/pricing/posting rule applies unchanged. A bundle is a product with
/// a component list; [availableBundles] tells how many could be made from
/// component stock. Selling a bundle does NOT yet deduct its components
/// (that needs component movements through StockLedger and COGS rules).
class VariantBundleService {
  VariantBundleService._();

  static Future<int> createVariant({
    required int parentId,
    required String label,
    double? salePrice,
    String? barcode,
  }) async {
    AccessGuard.require(PermissionRegistry.productsManage);
    final l = label.trim();
    if (l.isEmpty || l.length > 60) {
      throw const VariantBundleException(VariantBundleException.invalidLabel);
    }
    final parent = await DatabaseHelper.instance.getProductById(parentId);
    if (parent == null) {
      throw const VariantBundleException(VariantBundleException.invalidParent);
    }
    final db = await DatabaseHelper.instance.database;
    final pp = await db.query(
      'products',
      columns: ['parent_product_id'],
      where: 'id = ?',
      whereArgs: [parentId],
    );
    if (pp.first['parent_product_id'] != null) {
      // one level only: a variant cannot have variants
      throw const VariantBundleException(VariantBundleException.invalidParent);
    }
    final id = await ProductService.createProduct(
      name: '${parent.name} - $l',
      type: parent.type,
      unit: parent.unit,
      barcode: barcode,
      salePrice: salePrice ?? parent.salePrice,
      purchasePrice: parent.purchasePrice,
      isTaxable: parent.isTaxable,
      category: parent.category,
    );
    await db.transaction((txn) async {
      await txn.update(
        'products',
        {'parent_product_id': parentId, 'variant_label': l},
        where: 'id = ?',
        whereArgs: [id],
      );
      await AuditService.instance.logEvent(
        txn,
        'variant_created',
        entityType: 'product',
        entityId: id,
        details: 'parent=$parentId label=$l',
      );
    });
    return id;
  }

  static Future<List<Product>> variantsOf(int parentId) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'products',
      where: 'parent_product_id = ?',
      whereArgs: [parentId],
      orderBy: 'variant_label, id',
    );
    return rows.map(Product.fromMap).toList();
  }

  /// Replaces the component list of [bundleId] (empty = not a bundle).
  static Future<void> setComponents(
    int bundleId,
    Map<int, double> components,
  ) async {
    AccessGuard.require(PermissionRegistry.productsManage);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final b = await txn.query(
        'products',
        where: 'id = ?',
        whereArgs: [bundleId],
      );
      if (b.isEmpty) {
        throw const VariantBundleException(
          VariantBundleException.invalidParent,
        );
      }
      for (final e in components.entries) {
        if (!MoneyUtils.isValidAmount(e.value) || e.value <= 0) {
          throw const VariantBundleException(
            VariantBundleException.invalidQuantity,
          );
        }
        final c = await txn.query(
          'products',
          columns: ['type'],
          where: 'id = ?',
          whereArgs: [e.key],
        );
        if (e.key == bundleId ||
            c.isEmpty ||
            c.first['type'] != Product.typeProduct) {
          throw const VariantBundleException(
            VariantBundleException.invalidComponent,
          );
        }
        final nested = await txn.query(
          'product_bundle_items',
          where: 'bundle_product_id = ?',
          whereArgs: [e.key],
          limit: 1,
        );
        if (nested.isNotEmpty) {
          throw const VariantBundleException(
            VariantBundleException.invalidComponent,
          );
        }
      }
      await txn.delete(
        'product_bundle_items',
        where: 'bundle_product_id = ?',
        whereArgs: [bundleId],
      );
      for (final e in components.entries) {
        await txn.insert('product_bundle_items', {
          'bundle_product_id': bundleId,
          'component_product_id': e.key,
          'quantity': e.value,
        });
      }
      await AuditService.instance.logEvent(
        txn,
        'bundle_components_set',
        entityType: 'product',
        entityId: bundleId,
        details: components.entries.map((e) => '${e.key}x${e.value}').join(','),
      );
    });
  }

  static Future<Map<int, double>> components(int bundleId) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'product_bundle_items',
      where: 'bundle_product_id = ?',
      whereArgs: [bundleId],
      orderBy: 'id',
    );
    return {
      for (final r in rows)
        r['component_product_id'] as int: (r['quantity'] as num).toDouble(),
    };
  }

  /// Whole bundles that component stock could make (null = not a bundle).
  static Future<int?> availableBundles(int bundleId) async {
    final comps = await components(bundleId);
    if (comps.isEmpty) return null;
    final db = await DatabaseHelper.instance.database;
    int? best;
    for (final e in comps.entries) {
      final r = await db.query(
        'products',
        columns: ['stock_quantity'],
        where: 'id = ?',
        whereArgs: [e.key],
      );
      final q = r.isEmpty
          ? 0.0
          : (r.first['stock_quantity'] as num?)?.toDouble() ?? 0.0;
      final n = q <= 0 ? 0 : (q / e.value + 1e-9).floor();
      best = best == null || n < best ? n : best;
    }
    return best;
  }
}
