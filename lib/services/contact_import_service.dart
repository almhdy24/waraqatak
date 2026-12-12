import 'dart:typed_data';

import '../database/database_helper.dart';
import '../models/contact.dart';
import 'access/access_context.dart';
import 'access/access_guard.dart';
import 'access/audit_service.dart';
import 'access/permission_registry.dart';
import 'csv_service.dart';

/// One parsed CSV row and why it would be skipped (null = imported).
class ContactImportRow {
  const ContactImportRow(this.line, this.contact, this.issue);
  final int line;
  final Contact? contact;

  /// 'missing_name', 'invalid_type', 'duplicate' or null.
  final String? issue;
}

/// S4-12: import helper for customers/suppliers from a CSV (migration from
/// another app or a spreadsheet). Columns by header (Arabic or English):
/// name, phone, type (customer/supplier, عميل/مورد), address, email, notes.
/// Preview first (nothing written), then apply in one transaction; rows
/// whose name+type or phone+type already exist (in the file or the
/// database) are skipped, never overwritten. Balances are entered with the
/// opening-balances wizard (S3-08), not here. `contacts.manage` +
/// `data.import_csv`; audited.
class ContactImportService {
  ContactImportService._();

  static const _aliases = {
    'name': ['name', 'الاسم', 'اسم'],
    'phone': ['phone', 'mobile', 'الهاتف', 'الجوال', 'رقم الهاتف'],
    'type': ['type', 'النوع'],
    'address': ['address', 'العنوان'],
    'email': ['email', 'البريد'],
    'notes': ['notes', 'ملاحظات'],
  };

  static String? _type(String v) {
    final t = v.trim().toLowerCase();
    if (t.isEmpty || t == 'customer' || t == 'عميل') return 'customer';
    if (t == 'supplier' || t == 'مورد') return 'supplier';
    return null;
  }

  static Future<List<ContactImportRow>> preview(Uint8List bytes) async {
    // UTF-8, else Windows-1256 (Arabic Excel "CSV"), like the products
    // import; a lenient UTF-8 decode turned such names into '\uFFFD'.
    final text = CsvService.decodeCsvBytes(bytes).replaceFirst('\uFEFF', '');
    final rows = CsvService.parseCsv(text);
    if (rows.isEmpty) return const [];
    final header = [for (final h in rows.first) h.trim().toLowerCase()];
    int? col(String key) {
      for (var i = 0; i < header.length; i++) {
        if (_aliases[key]!.contains(header[i])) return i;
      }
      return null;
    }

    final idx = {for (final k in _aliases.keys) k: col(k)};
    String cell(List<String> r, String k) {
      final i = idx[k];
      return i == null || i >= r.length
          ? ''
          : CsvService.unescapeFormulaPrefix(r[i].trim());
    }

    final db = await DatabaseHelper.instance.database;
    final existing = await db.query(
      'contacts',
      columns: ['name', 'phone', 'type'],
    );
    final seen = <String>{
      for (final e in existing) ...[
        'n|${e['type']}|${(e['name'] as String? ?? '').trim().toLowerCase()}',
        if ((e['phone'] as String? ?? '').trim().isNotEmpty)
          'p|${e['type']}|${(e['phone'] as String).trim()}',
      ],
    };
    final out = <ContactImportRow>[];
    for (var i = 1; i < rows.length; i++) {
      final r = rows[i];
      if (r.every((c) => c.trim().isEmpty)) continue;
      final name = cell(r, 'name');
      final type = _type(cell(r, 'type'));
      if (name.isEmpty) {
        out.add(ContactImportRow(i + 1, null, 'missing_name'));
        continue;
      }
      if (type == null) {
        out.add(ContactImportRow(i + 1, null, 'invalid_type'));
        continue;
      }
      final phone = cell(r, 'phone');
      final keys = [
        'n|$type|${name.toLowerCase()}',
        if (phone.isNotEmpty) 'p|$type|$phone',
      ];
      if (keys.any(seen.contains)) {
        out.add(ContactImportRow(i + 1, null, 'duplicate'));
        continue;
      }
      seen.addAll(keys);
      String? opt(String k) => cell(r, k).isEmpty ? null : cell(r, k);
      out.add(
        ContactImportRow(
          i + 1,
          Contact(
            name: name,
            type: type,
            phone: opt('phone'),
            address: opt('address'),
            email: opt('email'),
            notes: opt('notes'),
          ),
          null,
        ),
      );
    }
    return out;
  }

  /// Writes the importable rows of [preview] in one transaction.
  static Future<int> apply(List<ContactImportRow> preview) async {
    AccessGuard.require(PermissionRegistry.contactsManage);
    AccessGuard.require(PermissionRegistry.dataImportCsv);
    final ok = preview.where((r) => r.contact != null).toList();
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final now = DateTime.now().toIso8601String();
      for (final r in ok) {
        final m = r.contact!.toMap();
        m['created_at'] ??= now;
        m['updated_at'] ??= now;
        m['created_by'] ??= AccessContext.currentUserId;
        m['updated_by'] ??= AccessContext.currentUserId;
        m['origin_device_id'] ??= AccessContext.currentDeviceId;
        await txn.insert('contacts', m);
      }
      await AuditService.instance.logEvent(
        txn,
        'contacts_imported',
        entityType: 'contact',
        details: 'imported=${ok.length} skipped=${preview.length - ok.length}',
      );
    });
    return ok.length;
  }
}
