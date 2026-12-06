import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../../database/database_helper.dart';
import '../../models/document.dart';
import '../../models/document_item.dart';
import '../../models/document_status.dart';
import '../access/access_guard.dart';
import '../access/permission_registry.dart';
import 'journal_draft.dart';
import 'journal_writer.dart';

/// One document whose persisted journal differs from what the live posting
/// rules would produce today.
class JournalRepairDiff {
  final int documentId;
  final String documentNumber;
  final String documentType;
  final DateTime date;

  /// `account|contactId` -> (expected - actual) net debit minor units.
  final Map<String, int> deltaMinor;

  /// True when only cost accounts (1140/5100/5200/3100) differ. Informational:
  /// provisional costs legitimately drift with the product average, so these
  /// are reported but never auto-corrected.
  final bool costOnly;

  const JournalRepairDiff({
    required this.documentId,
    required this.documentNumber,
    required this.documentType,
    required this.date,
    required this.deltaMinor,
    required this.costOnly,
  });
}

class JournalRepairReport {
  final int documentsChecked;
  final List<JournalRepairDiff> diffs;

  /// Documents corrected (apply mode only).
  final List<int> appliedDocumentIds;

  /// Documents that could not be corrected because their date is inside a
  /// closed accounting period (apply mode only).
  final List<int> blockedByPeriodLock;

  const JournalRepairReport({
    required this.documentsChecked,
    required this.diffs,
    this.appliedDocumentIds = const [],
    this.blockedByPeriodLock = const [],
  });

  List<JournalRepairDiff> get correctable =>
      diffs.where((d) => !d.costOnly).toList();
  bool get isClean => diffs.every((d) => d.costOnly);
}

/// "Rebuild journal from documents": compares, per document, the net effect of
/// the persisted journal with the entries the live posting rules would create,
/// and (in apply mode) appends ONE balanced correcting entry per drifted
/// document (source_type 'repair'). Nothing is ever updated or deleted
/// (INV-15). Safe to re-run: a second run finds no differences.
class JournalRepairService {
  JournalRepairService._();

  static const _costAccounts = {'1140', '5100', '5200', '3100'};
  static const _docTypes = {
    'invoice',
    'purchase',
    'payment_receipt',
    'expense_voucher',
    'sales_return',
    'purchase_return',
  };

  /// Read-only diff report.
  static Future<JournalRepairReport> dryRun(Database db) async {
    return _run(db, apply: false);
  }

  /// Appends correcting entries. Requires the `system.repair` permission.
  static Future<JournalRepairReport> apply(Database db) async {
    AccessGuard.require(PermissionRegistry.systemRepair);
    return _run(db, apply: true);
  }

  static Future<JournalRepairReport> _run(
    Database db, {
    required bool apply,
  }) async {
    final business = await db.query('businesses', limit: 1);
    final base = business.isNotEmpty
        ? (business.first['currency_code'] as String? ?? 'SDG')
        : 'SDG';
    // Legacy documents in another currency are never posted to the (base
    // currency) journal; they are out of scope.
    final docRows = await db.query(
      'documents',
      where:
          "type IN ('invoice','purchase','payment_receipt','expense_voucher',"
          "'sales_return','purchase_return') "
          "AND status != 'draft' "
          "AND (currency_code IS NULL OR currency_code = '' OR currency_code = ?)",
      whereArgs: [base],
      orderBy: 'id ASC',
    );
    final diffs = <JournalRepairDiff>[];
    final applied = <int>[];
    final blocked = <int>[];

    for (final row in docRows) {
      final doc = Document.fromMap(row);
      if (doc.id == null || !_docTypes.contains(doc.type)) continue;
      final diff = await db.transaction((txn) => _diffFor(txn, doc));
      if (diff == null) continue;
      diffs.add(diff);
      if (apply && !diff.costOnly) {
        try {
          await db.transaction((txn) async {
            await _writeCorrection(txn, doc, diff);
            await DatabaseHelper.instance.logAuditEvent(
              'journal_repair_applied',
              entityType: 'document',
              entityId: doc.id,
              details:
                  'doc=${doc.documentNumber} accounts=${diff.deltaMinor.length}',
              txn: txn,
            );
          });
          applied.add(doc.id!);
        } on PeriodClosedException {
          blocked.add(doc.id!);
        }
      }
    }
    if (apply) {
      await DatabaseHelper.instance.logAuditEvent(
        'journal_repair_run',
        details:
            'checked=${docRows.length} corrected=${applied.length} blocked=${blocked.length}',
      );
    }
    return JournalRepairReport(
      documentsChecked: docRows.length,
      diffs: diffs,
      appliedDocumentIds: applied,
      blockedByPeriodLock: blocked,
    );
  }

  static Future<JournalRepairDiff?> _diffFor(
    DatabaseExecutor txn,
    Document doc,
  ) async {
    final actual = await _actualNet(txn, doc.id!);
    final expected = <String, int>{};
    if (doc.status != DocumentStatus.cancelled) {
      final itemRows = await txn.query(
        'document_items',
        where: 'document_id = ?',
        whereArgs: [doc.id],
      );
      final items = itemRows.map(DocumentItem.fromMap).toList();
      final drafts = await JournalWriter.buildDocumentDrafts(txn, doc, items);
      for (final d in drafts) {
        for (final l in d.lines) {
          final key = '${l.accountCode}|${l.contactId ?? ''}';
          expected[key] = (expected[key] ?? 0) + l.debitMinor - l.creditMinor;
        }
      }
    }
    final delta = <String, int>{};
    for (final k in {...expected.keys, ...actual.keys}) {
      final d = (expected[k] ?? 0) - (actual[k] ?? 0);
      if (d != 0) delta[k] = d;
    }
    if (delta.isEmpty) return null;
    final costOnly = delta.keys.every(
      (k) => _costAccounts.contains(k.split('|').first),
    );
    return JournalRepairDiff(
      documentId: doc.id!,
      documentNumber: doc.documentNumber,
      documentType: doc.type,
      date: doc.date,
      deltaMinor: delta,
      costOnly: costOnly,
    );
  }

  /// Net (debit - credit) per `account|contact` of every entry the document
  /// owns, reversals included. Same ownership rules as
  /// [JournalWriter.reverseDocument], EXCEPT legacy standalone payment entries:
  /// the live rules never regenerate them (they are subtracted from the upfront
  /// amount), so they are left out of both sides and never touched by repair.
  static Future<Map<String, int>> _actualNet(
    DatabaseExecutor txn,
    int documentId,
  ) async {
    final originals = await txn.rawQuery(
      '''
      SELECT e.id FROM journal_entries e
      WHERE e.reverses_entry_id IS NULL
        AND (
          (e.source_id = ?
            AND e.source_type IN ('invoice','purchase','receipt','voucher','cogs','repair',
                                  'sales_return','purchase_return','return_cogs'))
          OR (e.source_id = ? AND e.source_type = 'payment'
              AND (e.settlement_kind = 'upfront'
                   OR (e.settlement_kind IS NULL
                       AND (e.origin = 'legacy_backfill' OR e.memo LIKE 'Settlement for %'))))
        )
      ''',
      [documentId, documentId],
    );
    if (originals.isEmpty) return {};
    final ids = originals.map((r) => r['id'] as int).toList();
    final ph = List.filled(ids.length, '?').join(',');
    final lines = await txn.rawQuery(
      '''
      SELECT l.account_code AS a, l.contact_id AS c,
             SUM(l.debit_minor - l.credit_minor) AS n
      FROM journal_lines l
      JOIN journal_entries e ON e.id = l.entry_id
      WHERE e.id IN ($ph) OR e.reverses_entry_id IN ($ph)
      GROUP BY l.account_code, l.contact_id
      ''',
      [...ids, ...ids],
    );
    final out = <String, int>{};
    for (final r in lines) {
      final n = (r['n'] as num?)?.toInt() ?? 0;
      if (n != 0) out['${r['a']}|${r['c'] ?? ''}'] = n;
    }
    return out;
  }

  static Future<void> _writeCorrection(
    DatabaseExecutor txn,
    Document doc,
    JournalRepairDiff diff,
  ) async {
    final lines = <JournalLineDraft>[];
    diff.deltaMinor.forEach((key, delta) {
      final parts = key.split('|');
      final contact = parts.length > 1 && parts[1].isNotEmpty
          ? int.tryParse(parts[1])
          : null;
      lines.add(
        JournalLineDraft(
          accountCode: parts[0],
          debitMinor: delta > 0 ? delta : 0,
          creditMinor: delta < 0 ? -delta : 0,
          contactId: contact,
        ),
      );
    });
    final now = DateTime.now();
    final draft = JournalEntryDraft(
      entryNo: 'JE-RPR-${doc.id}-${now.microsecondsSinceEpoch}',
      effectiveDate: doc.date,
      postedAt: now,
      sourceType: 'repair',
      sourceId: doc.id,
      memo: 'Journal repair for ${doc.documentNumber}',
      lines: lines,
    );
    if (!draft.isBalanced) {
      // Should not happen (expected and actual are both balanced); never
      // write an unbalanced correction.
      debugPrint(
        '[Waraqatak] journal repair skipped unbalanced correction '
        'for ${doc.documentNumber}',
      );
      throw StateError('Unbalanced journal repair for ${doc.documentNumber}');
    }
    await JournalWriter.write(txn, draft);
  }
}
