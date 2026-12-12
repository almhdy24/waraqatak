import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../database/database_helper.dart';
import 'access/access_context.dart';
import 'access/access_guard.dart';
import 'access/audit_service.dart';
import 'access/permission_registry.dart';

class AttachmentException implements Exception {
  const AttachmentException(this.code);
  final String code;
  static const tooLarge = 'too_large';
  static const empty = 'empty';
  static const notFound = 'not_found';
  @override
  String toString() => 'AttachmentException($code)';
}

class DocumentAttachment {
  const DocumentAttachment({
    required this.id,
    required this.documentId,
    required this.fileName,
    required this.storedPath,
    required this.sizeBytes,
    required this.createdAt,
  });
  final int id;
  final int documentId;
  final String fileName;
  final String storedPath;
  final int sizeBytes;
  final DateTime createdAt;
  factory DocumentAttachment.fromMap(Map<String, Object?> m) =>
      DocumentAttachment(
        id: m['id'] as int,
        documentId: m['document_id'] as int,
        fileName: m['file_name'] as String,
        storedPath: m['stored_path'] as String,
        sizeBytes: m['size_bytes'] as int,
        createdAt: DateTime.parse(m['created_at'] as String),
      );
}

/// S4-07: files attached to a document (receipt photo, supplier bill,
/// contract). Files are copied into `<app documents>/attachments/<doc id>/`;
/// they never change figures, so the period lock does not apply. Adding or
/// removing needs the permission that creates that kind of document;
/// listing needs its view permission. Removal is a soft delete (row kept,
/// audited; the file is deleted). Backups carry the rows, not the files.
class AttachmentService {
  AttachmentService._();

  static const int maxBytes = 10 * 1024 * 1024;

  /// Test hook: storage root instead of the app documents folder.
  static Directory? rootOverride;

  static Future<Directory> _root() async =>
      rootOverride ?? await getApplicationDocumentsDirectory();

  static Future<String> _type(int documentId) async {
    final db = await DatabaseHelper.instance.database;
    final r = await db.query(
      'documents',
      columns: ['type'],
      where: 'id = ?',
      whereArgs: [documentId],
    );
    if (r.isEmpty) {
      throw const AttachmentException(AttachmentException.notFound);
    }
    return r.first['type'] as String? ?? '';
  }

  static String _createPermission(String type) => switch (type) {
    'purchase' ||
    'purchase_order' ||
    'goods_receipt' ||
    'purchase_return' => PermissionRegistry.purchasesCreate,
    'payment_receipt' || 'expense_voucher' => PermissionRegistry.vouchersCreate,
    _ => PermissionRegistry.salesCreate,
  };

  static String _viewPermission(String type) => switch (type) {
    'purchase' ||
    'purchase_order' ||
    'goods_receipt' ||
    'purchase_return' => PermissionRegistry.purchasesView,
    'payment_receipt' || 'expense_voucher' => PermissionRegistry.expensesView,
    _ => PermissionRegistry.salesView,
  };

  static String _safeName(String name) {
    final base = name.split(RegExp(r'[\\/]')).last.trim();
    final cleaned = base.replaceAll(RegExp(r'[^\w.\- ]', unicode: true), '_');
    return cleaned.isEmpty ? 'file' : cleaned;
  }

  static Future<int> add(
    int documentId,
    String fileName,
    Uint8List bytes,
  ) async {
    AccessGuard.require(_createPermission(await _type(documentId)));
    if (bytes.isEmpty) {
      throw const AttachmentException(AttachmentException.empty);
    }
    if (bytes.length > maxBytes) {
      throw const AttachmentException(AttachmentException.tooLarge);
    }
    final name = _safeName(fileName);
    final dir = Directory('${(await _root()).path}/attachments/$documentId');
    await dir.create(recursive: true);
    final file = File(
      '${dir.path}/${DateTime.now().microsecondsSinceEpoch}_$name',
    );
    await file.writeAsBytes(bytes, flush: true);
    final db = await DatabaseHelper.instance.database;
    try {
      return await db.transaction((txn) async {
        final id = await txn.insert('document_attachments', {
          'document_id': documentId,
          'file_name': name,
          'stored_path': file.path,
          'size_bytes': bytes.length,
          'created_at': DateTime.now().toIso8601String(),
          'created_by': AccessContext.currentUserId,
        });
        await AuditService.instance.logEvent(
          txn,
          'attachment_added',
          entityType: 'document',
          entityId: documentId,
          details: '$name (${bytes.length} bytes)',
        );
        return id;
      });
    } catch (_) {
      // no orphan file when the row could not be written
      if (await file.exists()) {
        await file.delete();
      }
      rethrow;
    }
  }

  /// The stored file of [a], only when it lies inside this document's
  /// attachments folder (`<root>/attachments/<document id>/`). Rows come
  /// from backups too (another device, or an edited file), so a stored path
  /// is never trusted: anything outside that folder (e.g. the database
  /// file) is neither shared nor deleted. Null = missing or outside.
  static Future<File?> fileOf(DocumentAttachment a) async {
    final dir = p.canonicalize(
      p.join((await _root()).path, 'attachments', '${a.documentId}'),
    );
    final path = p.canonicalize(a.storedPath);
    if (!p.isWithin(dir, path)) return null;
    final f = File(path);
    if (!await f.exists()) return null;
    // symlinks: compare the real locations as well
    final realDir = p.canonicalize(await Directory(dir).resolveSymbolicLinks());
    final realPath = p.canonicalize(await f.resolveSymbolicLinks());
    return p.isWithin(realDir, realPath) ? f : null;
  }

  static Future<List<DocumentAttachment>> list(int documentId) async {
    AccessGuard.require(_viewPermission(await _type(documentId)));
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'document_attachments',
      where: 'document_id = ? AND is_deleted = 0',
      whereArgs: [documentId],
      orderBy: 'id',
    );
    return rows.map(DocumentAttachment.fromMap).toList();
  }

  static Future<void> remove(int attachmentId) async {
    final db = await DatabaseHelper.instance.database;
    final r = await db.query(
      'document_attachments',
      where: 'id = ? AND is_deleted = 0',
      whereArgs: [attachmentId],
    );
    if (r.isEmpty) {
      throw const AttachmentException(AttachmentException.notFound);
    }
    final a = DocumentAttachment.fromMap(r.first);
    AccessGuard.require(_createPermission(await _type(a.documentId)));
    await db.transaction((txn) async {
      await txn.update(
        'document_attachments',
        {'is_deleted': 1},
        where: 'id = ?',
        whereArgs: [attachmentId],
      );
      await AuditService.instance.logEvent(
        txn,
        'attachment_removed',
        entityType: 'document',
        entityId: a.documentId,
        details: a.fileName,
      );
    });
    final f = await fileOf(a);
    if (f != null) {
      await f.delete();
    }
  }
}
