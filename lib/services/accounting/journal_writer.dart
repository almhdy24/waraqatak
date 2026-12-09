import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import '../../database/database_helper.dart';
import '../access/access_context.dart';
import '../../models/document.dart';
import '../../models/document_item.dart';
import '../../models/document_status.dart';
import '../../models/journal_entry_entity.dart';
import '../../models/journal_line_entity.dart';
import '../../models/product.dart';
import 'journal_draft.dart';
import 'payment_account_service.dart';
import 'posting_service.dart';

/// Exception thrown when an attempt is made to post or modify records in a closed period.
class PeriodClosedException implements Exception {
  final DateTime date;
  final DateTime lockDate;
  final String message;

  PeriodClosedException({
    required this.date,
    required this.lockDate,
    String? message,
  }) : message =
           message ??
           'Cannot record transactions on or before closed period date (${lockDate.toIso8601String().substring(0, 10)})';

  @override
  String toString() => message;
}

/// The sole authoritative writer for persisted double-entry journal entries and lines.
/// Enforces immutability, period lock, and exact debit-credit balance in minor units.
class JournalWriter {
  JournalWriter._();

  /// Writes a balanced [JournalEntryDraft] to the database inside the caller's transaction.
  /// Throws [PeriodClosedException] if the entry date falls within a closed accounting period.
  /// Throws [StateError] if the entry lines are unbalanced or empty.
  static Future<int> write(
    DatabaseExecutor txn,
    JournalEntryDraft draft, {
    DateTime? lockDateOverride,
  }) async {
    // 1. Period lock validation
    if (draft.origin != 'legacy_backfill') {
      final DateTime? lockDate;
      if (lockDateOverride != null) {
        lockDate = lockDateOverride;
      } else {
        final lockStr = await DatabaseHelper.instance.getSetting(
          'books_closed_through',
          txn: txn,
        );
        lockDate = lockStr != null && lockStr.isNotEmpty
            ? DateTime.tryParse(lockStr)
            : null;
      }

      if (lockDate != null) {
        // Truncate to dates for comparison (inclusive check: <= lockDate)
        final entryDay = DateTime(
          draft.effectiveDate.year,
          draft.effectiveDate.month,
          draft.effectiveDate.day,
        );
        final lockDay = DateTime(lockDate.year, lockDate.month, lockDate.day);

        if (!entryDay.isAfter(lockDay)) {
          throw PeriodClosedException(
            date: draft.effectiveDate,
            lockDate: lockDate,
          );
        }
      }
    }

    // 2. Double-entry balance validation in integer minor units
    if (draft.lines.isEmpty) {
      throw StateError(
        'Cannot write journal entry with zero lines: ${draft.entryNo}',
      );
    }

    if (!draft.isBalanced) {
      throw StateError(
        'Unbalanced journal entry ${draft.entryNo}: debits=${draft.totalDebitMinor}, credits=${draft.totalCreditMinor}',
      );
    }

    // 3. Insert journal entry header
    final header = Map<String, dynamic>.from(draft.toHeaderMap());
    header['created_by'] ??= AccessContext.currentUserId;
    header['origin_device_id'] ??= AccessContext.currentDeviceId;
    final entryId = await txn.insert('journal_entries', header);

    // 4. Batch insert journal lines
    for (final line in draft.lines) {
      await txn.insert('journal_lines', line.toMap(entryId));
    }

    return entryId;
  }

  static int _spCounter = 0;

  static Future<T> _runIsolatedShadow<T>(
    DatabaseExecutor txn, {
    required Future<T> Function() action,
    required T fallback,
    required String operation,
  }) async {
    final shadowEnabled = await DatabaseHelper.instance
        .isJournalShadowWriteEnabled(txn: txn);
    if (!shadowEnabled) return fallback;

    final spName =
        'sp_shadow_${DateTime.now().microsecondsSinceEpoch}_${++_spCounter}';
    await txn.execute('SAVEPOINT $spName');

    try {
      final result = await action();
      await txn.execute('RELEASE SAVEPOINT $spName');
      return result;
    } catch (e) {
      debugPrint('[Waraqatak] journal posting failed during $operation: $e');
      // A document must never commit without its journal entries (F-02):
      // undo the partial writes of this posting and fail the whole
      // transaction so the caller's document write rolls back too.
      try {
        await txn.execute('ROLLBACK TO SAVEPOINT $spName');
        await txn.execute('RELEASE SAVEPOINT $spName');
      } catch (_) {}
      rethrow;
    }
  }

  /// Writes a draft isolated in a savepoint, protecting caller from shadow posting failures.
  static Future<int?> postDraftIsolated(
    DatabaseExecutor txn,
    JournalEntryDraft draft, {
    required String operation,
    DateTime? lockDateOverride,
  }) async {
    return await _runIsolatedShadow(
      txn,
      fallback: null,
      operation: operation,
      action: () async {
        return await write(txn, draft, lockDateOverride: lockDateOverride);
      },
    );
  }

  /// Builds (does not write) the journal drafts a document produces under the
  /// live posting rules. Used by [postDocumentIssued] and by the journal
  /// repair tool so both always agree.
  static Future<List<JournalEntryDraft>> buildDocumentDrafts(
    DatabaseExecutor txn,
    Document doc,
    List<DocumentItem> items, {
    Document? parentDoc,
    DateTime? now,
    String origin = 'live',
    double? upfrontPaid,
  }) async {
    if (doc.status == DocumentStatus.draft ||
        doc.status == DocumentStatus.cancelled ||
        doc.type == 'quotation') {
      return const <JournalEntryDraft>[];
    }

    double? effectiveUpfrontPaid = upfrontPaid;
    if (effectiveUpfrontPaid == null &&
        doc.id != null &&
        (doc.type == 'invoice' || doc.type == 'purchase')) {
      final rows = await txn.rawQuery(
        '''
        SELECT 
          COALESCE(SUM(CASE 
            WHEN receipt_document_id IS NOT NULL 
              OR payment_origin = 'receipt' 
            THEN amount ELSE 0 END), 0.0) AS linked_amount,
          COALESCE(SUM(CASE 
            WHEN receipt_document_id IS NULL 
              AND payment_origin != 'upfront' 
              AND payment_origin != 'reversal'
            THEN amount ELSE 0 END), 0.0) AS standalone_amount
        FROM document_payments
        WHERE document_id = ?
      ''',
        [doc.id],
      );
      // NOTE: reversal rows (negative amounts of cancelled receipts) must
      // stay in linked_amount so cancelled receipts net to zero; excluding
      // them subtracted cancelled receipts from `paid` and dropped the
      // upfront settlement when the document was re-posted after an edit.
      // `standalone_amount` still ignores reversal rows explicitly.

      if (rows.isNotEmpty) {
        final linkedAmount =
            (rows.first['linked_amount'] as num?)?.toDouble() ?? 0.0;
        final standaloneAmount =
            (rows.first['standalone_amount'] as num?)?.toDouble() ?? 0.0;
        final nonUpfront = linkedAmount + standaloneAmount;
        effectiveUpfrontPaid = (doc.paid - nonUpfront).clamp(0.0, doc.paid);
      }
    }

    final productIds = items.map((i) => i.productId).whereType<int>().toSet();
    final products = <int, Product>{};
    if (productIds.isNotEmpty) {
      final placeholders = List.filled(productIds.length, '?').join(',');
      final pRows = await txn.query(
        'products',
        where: 'id IN ($placeholders)',
        whereArgs: productIds.toList(),
      );
      for (final r in pRows) {
        final p = Product.fromMap(r);
        if (p.id != null) products[p.id!] = p;
      }
    }

    Document? effectiveParentDoc = parentDoc;
    if (effectiveParentDoc == null && doc.relatedDocumentId != null) {
      final pDocRows = await txn.query(
        'documents',
        where: 'id = ?',
        whereArgs: [doc.relatedDocumentId],
      );
      if (pDocRows.isNotEmpty) {
        effectiveParentDoc = Document.fromMap(pDocRows.first);
      }
    }

    bool isAllocated = false;
    if (effectiveParentDoc != null) {
      isAllocated = true;
    } else if (doc.id != null &&
        (doc.type == 'payment_receipt' || doc.type == 'expense_voucher')) {
      final allocRows = await txn.rawQuery(
        '''
        SELECT 1 FROM document_payments
        WHERE receipt_document_id = ?
          AND (payment_origin IS NULL OR payment_origin != 'reversal')
          AND amount > 0
        LIMIT 1
      ''',
        [doc.id],
      );
      if (allocRows.isNotEmpty) {
        isAllocated = true;
      }
    }

    // S3-03: account of the payment method in force when [doc] was
    // recorded (same rule as the derived ledger).
    final moneyAccount = await PaymentAccountService.resolveForDocument(
      txn,
      doc.paymentMethod,
      doc.id,
    );

    var entrySeq = 1;
    final drafts = PostingService.postDocumentIssued(
      moneyAccount: moneyAccount,
      doc: doc,
      items: items,
      products: products,
      parentDoc: effectiveParentDoc,
      isAllocated: isAllocated,
      upfrontPaid: effectiveUpfrontPaid,
      nextEntryNo: (prefix) =>
          '$prefix-${doc.id ?? 0}-${DateTime.now().microsecondsSinceEpoch}-${entrySeq++}',
      now: now,
      origin: origin,
    );
    return drafts;
  }

  /// Generates and persists journal entries for an issued document (invoice, purchase, receipt, voucher).
  static Future<List<int>> postDocumentIssued(
    DatabaseExecutor txn,
    Document doc,
    List<DocumentItem> items, {
    Document? parentDoc,
    DateTime? now,
    String origin = 'live',
    double? upfrontPaid,
  }) async {
    return await _runIsolatedShadow(
      txn,
      fallback: const <int>[],
      operation: 'document_issued',
      action: () async {
        final drafts = await buildDocumentDrafts(
          txn,
          doc,
          items,
          parentDoc: parentDoc,
          now: now,
          origin: origin,
          upfrontPaid: upfrontPaid,
        );
        final ids = <int>[];
        for (final draft in drafts) {
          final id = await write(txn, draft);
          ids.add(id);
        }
        return ids;
      },
    );
  }

  /// Authoritatively reverses all active journal entries for a document (D3).
  /// Reversals are effective-dated at the original entry's effective_date.
  /// When [reverseLinkedPayments] is false (e.g. document item edits), standalone
  /// payments linked via document_payments are preserved.
  static Future<List<int>> reverseDocument(
    DatabaseExecutor txn,
    int documentId, {
    DateTime? now,
    String? memo,
    bool reverseLinkedPayments = true,
  }) async {
    return await _runIsolatedShadow(
      txn,
      fallback: const <int>[],
      operation: 'document_reversed',
      action: () async {
        final timestamp = now ?? DateTime.now();

        // Ownership rules. Entries are keyed by `source_id`, but the key space
        // differs per `source_type`, so a bare `source_id = ?` match reverses
        // an unrelated document's entries whenever ids collide:
        //  - invoice/purchase/receipt/voucher/cogs: keyed by DOCUMENT id.
        //  - payment, settlement_kind 'upfront': keyed by DOCUMENT id.
        //  - payment, settlement_kind 'standalone': keyed by the
        //    document_payments ROW id (no longer written; legacy only).
        //  Rows predating the marker (NULL) fall back to the old memo/origin
        //  rule until the idempotent backfill has stamped them.
        //  - deposit_application (S2-06): keyed by the document_payments ROW
        //    id and deliberately NOT matched here (an edit must keep it);
        //    reversed only through [reverseSourceEntries].
        final linkedPaymentsClause = reverseLinkedPayments
            ? """
          OR (e.source_type = 'payment'
              AND (e.settlement_kind = 'standalone'
                   OR (e.settlement_kind IS NULL AND e.memo LIKE 'Payment on %'))
              AND e.source_id IN (
                SELECT id FROM document_payments WHERE document_id = ?
              ))"""
            : '';
        final sql =
            """
      SELECT e.* FROM journal_entries e
      WHERE e.reverses_entry_id IS NULL
        AND (
          (e.source_id = ?
            AND e.source_type IN ('invoice', 'purchase', 'receipt', 'voucher', 'cogs', 'repair',
                                  'sales_return', 'purchase_return', 'return_cogs'))
          OR (e.source_id = ?
            AND e.source_type = 'payment'
            AND (e.settlement_kind = 'upfront'
                 OR (e.settlement_kind IS NULL
                     AND (e.origin = 'legacy_backfill' OR e.memo LIKE 'Settlement for %'))))
          $linkedPaymentsClause
        )
      ORDER BY e.id ASC
    """;

        final entryRows = await txn.rawQuery(
          sql,
          reverseLinkedPayments
              ? [documentId, documentId, documentId]
              : [documentId, documentId],
        );

        return _reverseEntryRows(txn, entryRows, timestamp, memo);
      },
    );
  }

  /// S2-06: reverses (append-only, at the original effective date) every
  /// active entry with [sourceType]/[sourceId], e.g. a cancelled deposit
  /// application (`deposit_application`, keyed by its payment row id).
  /// These entries are never matched by [reverseDocument]'s ownership rules.
  static Future<List<int>> reverseSourceEntries(
    DatabaseExecutor txn, {
    required String sourceType,
    required int sourceId,
    DateTime? now,
    String? memo,
  }) async {
    return await _runIsolatedShadow(
      txn,
      fallback: const <int>[],
      operation: 'source_reversed',
      action: () async {
        final entryRows = await txn.rawQuery(
          'SELECT e.* FROM journal_entries e '
          'WHERE e.reverses_entry_id IS NULL AND e.source_type = ? '
          'AND e.source_id = ? ORDER BY e.id ASC',
          [sourceType, sourceId],
        );
        return _reverseEntryRows(txn, entryRows, now ?? DateTime.now(), memo);
      },
    );
  }

  static Future<List<int>> _reverseEntryRows(
    DatabaseExecutor txn,
    List<Map<String, Object?>> entryRows,
    DateTime timestamp,
    String? memo,
  ) async {
    if (entryRows.isEmpty) return const <int>[];

    // Reversals already posted against the matched originals.
    final originalIds = entryRows.map((r) => r['id'] as int).toList();
    final reversedRows = await txn.rawQuery(
      'SELECT reverses_entry_id AS rid FROM journal_entries '
      'WHERE reverses_entry_id IN '
      '(${List.filled(originalIds.length, '?').join(',')})',
      originalIds,
    );
    final alreadyReversed = reversedRows.map((r) => r['rid'] as int).toSet();

    final existingEntries = <JournalEntryEntity>[];
    for (final r in entryRows) {
      final eId = r['id'] as int;
      final lineRows = await txn.query(
        'journal_lines',
        where: 'entry_id = ?',
        whereArgs: [eId],
        orderBy: 'id ASC',
      );
      final lines = lineRows
          .map((lr) => JournalLineEntity.fromMap(lr))
          .toList();
      existingEntries.add(JournalEntryEntity.fromMap(r, lines: lines));
    }

    final reversalIds = <int>[];
    var seq = 1;
    for (final e in existingEntries) {
      if (alreadyReversed.contains(e.id)) continue;

      final revLines = e.lines
          .map(
            (l) => JournalLineDraft(
              accountCode: l.accountCode,
              debitMinor: l.creditMinor,
              creditMinor: l.debitMinor,
              productId: l.productId,
              contactId: l.contactId,
            ),
          )
          .toList();

      final revDraft = JournalEntryDraft(
        entryNo: 'JE-REV-${e.id}-${timestamp.microsecondsSinceEpoch}-${seq++}',
        effectiveDate:
            e.effectiveDate, // D3: dated at original entry's effective date
        postedAt: timestamp,
        sourceType: e.sourceType,
        sourceId: e.sourceId,
        revision: e.revision + 1,
        memo: memo ?? 'Reversal of entry ${e.entryNo}',
        reversesEntryId: e.id,
        origin: 'live',
        settlementKind: e.settlementKind,
        lines: revLines,
      );

      final revId = await write(txn, revDraft);
      reversalIds.add(revId);
    }

    return reversalIds;
  }
}
