import '../database/database_helper.dart';
import '../utils/money_utils.dart';
import 'access/access_context.dart';
import 'access/access_guard.dart';
import 'access/audit_service.dart';
import 'access/permission_registry.dart';
import 'document_service.dart';

class OrderDocumentException implements Exception {
  const OrderDocumentException(this.code);
  final String code;
  static const invalidKind = 'invalid_kind';
  static const noLines = 'no_lines';
  static const invalidLine = 'invalid_line';
  static const notOpen = 'not_open';
  static const notFound = 'not_found';
  @override
  String toString() => 'OrderDocumentException($code)';
}

/// Kinds of non-posting order documents (S4-08).
class OrderKinds {
  static const salesOrder = 'sales_order';
  static const deliveryNote = 'delivery_note';
  static const purchaseOrder = 'purchase_order';
  static const goodsReceipt = 'goods_receipt';
  static const all = [salesOrder, deliveryNote, purchaseOrder, goodsReceipt];
  static bool isPurchase(String k) => k == purchaseOrder || k == goodsReceipt;

  /// Posting document a kind converts into.
  static String target(String k) => isPurchase(k) ? 'purchase' : 'invoice';
  static String prefix(String k) => switch (k) {
    salesOrder => 'SO',
    deliveryNote => 'DN',
    purchaseOrder => 'PO',
    _ => 'GRN',
  };
}

class OrderDocument {
  const OrderDocument({
    required this.id,
    required this.kind,
    required this.number,
    required this.date,
    required this.status,
    this.contactId,
    this.recipientName,
    this.notes,
    this.convertedDocumentId,
    this.items = const [],
  });
  final int id;
  final String kind;
  final String number;
  final DateTime date;
  final String status;
  final int? contactId;
  final String? recipientName;
  final String? notes;
  final int? convertedDocumentId;
  final List<DocumentItemInput> items;
  double get total => items.fold(0.0, (s, i) => s + i.quantity * i.price);
}

/// S4-08: sales orders, delivery notes, purchase orders and goods receipts.
///
/// They live in `order_documents` (not `documents`), so they never move
/// stock, never post and never reach a report: no invariant path sees them.
/// [convert] creates a DRAFT invoice (sales order / delivery note) or
/// purchase (PO / goods receipt) through [DocumentService.createDocument]
/// with the stored line snapshots (unit, factor, base quantity, pricing
/// category), so pricing, stock and posting happen only when the user
/// issues that draft. Create/convert/cancel need the sales or purchases
/// create permission of the kind; audited.
class OrderDocumentService {
  OrderDocumentService._();

  static String _perm(String kind) => OrderKinds.isPurchase(kind)
      ? PermissionRegistry.purchasesCreate
      : PermissionRegistry.salesCreate;

  static Future<int> create({
    required String kind,
    required List<DocumentItemInput> items,
    DateTime? date,
    int? contactId,
    String? recipientName,
    String? notes,
    int? sourceOrderId,
  }) async {
    if (!OrderKinds.all.contains(kind)) {
      throw const OrderDocumentException(OrderDocumentException.invalidKind);
    }
    AccessGuard.require(_perm(kind));
    if (items.isEmpty) {
      throw const OrderDocumentException(OrderDocumentException.noLines);
    }
    for (final i in items) {
      if (i.description.trim().isEmpty ||
          !MoneyUtils.isValidAmount(i.quantity) ||
          i.quantity <= 0 ||
          !MoneyUtils.isValidAmount(i.price) ||
          i.price < 0) {
        throw const OrderDocumentException(OrderDocumentException.invalidLine);
      }
    }
    final db = await DatabaseHelper.instance.database;
    return db.transaction((txn) async {
      final n = await txn.rawQuery(
        'SELECT COUNT(*) AS c FROM order_documents WHERE kind = ?',
        [kind],
      );
      final number =
          '${OrderKinds.prefix(kind)}-${((n.first['c'] as int) + 1).toString().padLeft(4, '0')}';
      final id = await txn.insert('order_documents', {
        'kind': kind,
        'number': number,
        'date': (date ?? DateTime.now()).toIso8601String(),
        'contact_id': contactId,
        'recipient_name': recipientName,
        'notes': notes,
        'status': 'open',
        'source_order_id': sourceOrderId,
        'created_at': DateTime.now().toIso8601String(),
        'created_by': AccessContext.currentUserId,
      });
      for (final i in items) {
        await txn.insert('order_document_items', {
          'order_id': id,
          'product_id': i.productId,
          'description': i.description.trim(),
          'quantity': i.quantity,
          'price': i.price,
          'taxable': i.taxable ? 1 : 0,
          'pricing_category': i.pricingCategory,
          'sale_unit': i.saleUnit,
          'unit_conversion_factor': i.unitConversionFactor,
          'base_quantity': i.baseQuantity,
        });
      }
      await AuditService.instance.logEvent(
        txn,
        'order_document_created',
        entityType: kind,
        entityId: id,
        details: number,
      );
      return id;
    });
  }

  static Future<OrderDocument?> get(int id) async {
    final db = await DatabaseHelper.instance.database;
    final r = await db.query(
      'order_documents',
      where: 'id = ?',
      whereArgs: [id],
    );
    if (r.isEmpty) return null;
    final m = r.first;
    final items = await db.query(
      'order_document_items',
      where: 'order_id = ?',
      whereArgs: [id],
      orderBy: 'id',
    );
    return OrderDocument(
      id: id,
      kind: m['kind'] as String,
      number: m['number'] as String,
      date: DateTime.parse(m['date'] as String),
      status: m['status'] as String,
      contactId: m['contact_id'] as int?,
      recipientName: m['recipient_name'] as String?,
      notes: m['notes'] as String?,
      convertedDocumentId: m['converted_document_id'] as int?,
      items: [
        for (final i in items)
          DocumentItemInput(
            description: i['description'] as String,
            quantity: (i['quantity'] as num).toDouble(),
            price: (i['price'] as num).toDouble(),
            taxable: (i['taxable'] as int? ?? 1) == 1,
            productId: i['product_id'] as int?,
            pricingCategory: i['pricing_category'] as String?,
            saleUnit: i['sale_unit'] as String?,
            unitConversionFactor:
                (i['unit_conversion_factor'] as num?)?.toDouble() ?? 1.0,
            baseQuantity: (i['base_quantity'] as num?)?.toDouble(),
          ),
      ],
    );
  }

  static String _viewPerm(String kind) => OrderKinds.isPurchase(kind)
      ? PermissionRegistry.purchasesView
      : PermissionRegistry.salesView;

  /// Order documents of the kinds the user may view (sales kinds need
  /// `sales.view`, purchase kinds `purchases.view`: lines carry prices).
  static Future<List<OrderDocument>> list({String? kind}) async {
    final kinds = [
      for (final k in OrderKinds.all)
        if ((kind == null || k == kind) && AccessGuard.can(_viewPerm(k))) k,
    ];
    if (kinds.isEmpty) return const [];
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'order_documents',
      columns: ['id'],
      where: 'kind IN (${List.filled(kinds.length, '?').join(',')})',
      whereArgs: kinds,
      orderBy: 'date DESC, id DESC',
    );
    return [for (final r in rows) (await get(r['id'] as int))!];
  }

  static Future<void> _setStatus(
    int id,
    String status,
    String action, {
    int? convertedId,
  }) async {
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final c = await txn.update(
        'order_documents',
        {'status': status, 'converted_document_id': ?convertedId},
        where: "id = ? AND status = 'open'",
        whereArgs: [id],
      );
      if (c == 0) {
        throw const OrderDocumentException(OrderDocumentException.notOpen);
      }
      await AuditService.instance.logEvent(
        txn,
        action,
        entityType: 'order_document',
        entityId: id,
        details: convertedId == null ? null : 'document=$convertedId',
      );
    });
  }

  static Future<void> cancel(int id) async {
    final o = await get(id);
    if (o == null) {
      throw const OrderDocumentException(OrderDocumentException.notFound);
    }
    AccessGuard.require(_perm(o.kind));
    await _setStatus(id, 'cancelled', 'order_document_cancelled');
  }

  /// Sales order -> delivery note, purchase order -> goods receipt (copy of
  /// the lines; the source is marked converted).
  static Future<int> toFulfilment(int id) async {
    final o = await get(id);
    if (o == null) {
      throw const OrderDocumentException(OrderDocumentException.notFound);
    }
    final next = switch (o.kind) {
      OrderKinds.salesOrder => OrderKinds.deliveryNote,
      OrderKinds.purchaseOrder => OrderKinds.goodsReceipt,
      _ => throw const OrderDocumentException(
        OrderDocumentException.invalidKind,
      ),
    };
    if (o.status != 'open') {
      throw const OrderDocumentException(OrderDocumentException.notOpen);
    }
    final newId = await create(
      kind: next,
      items: o.items,
      contactId: o.contactId,
      recipientName: o.recipientName,
      notes: o.notes,
      sourceOrderId: o.id,
    );
    await _setStatus(id, 'converted', 'order_document_fulfilled');
    return newId;
  }

  /// Creates the DRAFT invoice / purchase of an open order document.
  static Future<int> convert(int id) async {
    final o = await get(id);
    if (o == null) {
      throw const OrderDocumentException(OrderDocumentException.notFound);
    }
    AccessGuard.require(_perm(o.kind));
    if (o.status != 'open') {
      throw const OrderDocumentException(OrderDocumentException.notOpen);
    }
    final helper = DatabaseHelper.instance;
    final business = await helper.getFirstBusiness();
    if (business == null) {
      throw const OrderDocumentException(OrderDocumentException.notFound);
    }
    final contact = o.contactId == null
        ? null
        : await helper.getContactById(o.contactId!);
    final docId = await DocumentService.createDocument(
      type: OrderKinds.target(o.kind),
      business: business,
      contact: contact,
      recipientName: o.recipientName,
      items: o.items,
      // order number kept in the notes (reference is for payments only)
      notes: [
        o.number,
        if ((o.notes ?? '').trim().isNotEmpty) o.notes!,
      ].join(' · '),
      isDraft: true,
    );
    await _setStatus(
      id,
      'converted',
      'order_document_converted',
      convertedId: docId,
    );
    return docId;
  }
}
