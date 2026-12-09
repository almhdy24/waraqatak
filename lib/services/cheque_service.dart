import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import '../database/database_helper.dart';
import '../models/cheque.dart';
import '../models/currency.dart';
import '../models/document_status.dart';
import '../utils/money_utils.dart';
import 'access/access_context.dart';
import 'access/access_guard.dart';
import 'access/audit_service.dart';
import 'access/permission_registry.dart';
import 'payment_allocator.dart';

/// S2-14: post-dated cheques. A pending cheque is a memo (no journal, no
/// balance change). Clearing records a real payment through the normal
/// payment flow, inside one transaction with the status change: on the
/// linked invoice/purchase, or FIFO over the contact's open documents.
/// Method `bank` (cheques clear through the bank account), reference = the
/// cheque number. Bounce/cancel only apply to pending cheques and touch no
/// money; a cleared cheque that bounces later is handled by cancelling its
/// receipt/voucher (normal reversal).
class ChequeService {
  ChequeService._();
  static final ChequeService instance = ChequeService._();

  static const String clearingMethod = 'bank';

  static String _day(DateTime d) =>
      DateTime(d.year, d.month, d.day).toIso8601String().substring(0, 10);

  static String docTypeFor(String direction) =>
      direction == ChequeDirection.issued ? 'purchase' : 'invoice';

  /// Registers a pending cheque. Requires `cheques.manage`; audited.
  Future<int> addCheque({
    required String direction,
    required int contactId,
    required String chequeNumber,
    String? bankName,
    required double amount,
    required DateTime dueDate,
    int? documentId,
    String? notes,
  }) async {
    AccessGuard.require(PermissionRegistry.chequesManage);
    if (!ChequeDirection.values.contains(direction)) {
      throw const ChequeException(ChequeException.invalidData);
    }
    final number = chequeNumber.trim();
    if (number.isEmpty) {
      throw const ChequeException(ChequeException.invalidData);
    }
    MoneyUtils.requireValid(amount, 'Cheque amount');
    final db = await DatabaseHelper.instance.database;
    return db.transaction((txn) async {
      final biz = await DatabaseHelper.instance.getFirstBusiness(txn: txn);
      final digits = Currency.decimalDigitsForCode(biz?.currencyCode);
      final rounded = MoneyUtils.round(amount, digits);
      if (MoneyUtils.toMinorUnits(rounded, digits) <= 0) {
        throw const ChequeException(ChequeException.invalidAmount);
      }
      final contact = await txn.query(
        'contacts',
        columns: ['id'],
        where: 'id = ?',
        whereArgs: [contactId],
      );
      if (contact.isEmpty) {
        throw const ChequeException(ChequeException.invalidData);
      }
      if (documentId != null) {
        final d = await txn.query(
          'documents',
          columns: [
            'type',
            'contact_id',
            'status',
            'remaining',
            'currency_code',
          ],
          where: 'id = ?',
          whereArgs: [documentId],
        );
        final docCurrency = d.isEmpty
            ? null
            : d.first['currency_code'] as String?;
        if (d.isEmpty ||
            d.first['type'] != docTypeFor(direction) ||
            d.first['contact_id'] != contactId ||
            d.first['status'] == DocumentStatus.draft ||
            d.first['status'] == DocumentStatus.cancelled ||
            // S2-R6: nothing left to settle, or a foreign-currency document
            // (the cheque amount is in the base currency).
            MoneyUtils.toMinorUnits(
                  (d.first['remaining'] as num?)?.toDouble() ?? 0,
                  digits,
                ) <=
                0 ||
            (docCurrency != null &&
                docCurrency != (biz?.currencyCode ?? docCurrency))) {
          throw const ChequeException(ChequeException.invalidDocument);
        }
      }
      final trimmedBank = bankName?.trim();
      final trimmedNotes = notes?.trim();
      final id = await txn.insert('cheques', {
        'direction': direction,
        'contact_id': contactId,
        'cheque_number': number,
        'bank_name': (trimmedBank?.isEmpty ?? true) ? null : trimmedBank,
        'amount': rounded,
        'due_date': _day(dueDate),
        'status': ChequeStatus.pending,
        'document_id': documentId,
        'notes': (trimmedNotes?.isEmpty ?? true) ? null : trimmedNotes,
        'created_at': DateTime.now().toIso8601String(),
        'created_by': AccessContext.currentUserId,
      });
      await AuditService.instance.logEvent(
        txn,
        'cheque_registered',
        entityType: 'cheque',
        entityId: id,
        details:
            'direction=$direction number="$number" amount=$rounded '
            'due=${_day(dueDate)} contact=$contactId document=$documentId',
      );
      return id;
    });
  }

  Future<Map<String, Object?>> _pendingRow(DatabaseExecutor txn, int id) async {
    final rows = await txn.query('cheques', where: 'id = ?', whereArgs: [id]);
    if (rows.isEmpty) throw const ChequeException(ChequeException.notFound);
    final row = rows.first;
    if (row['status'] != ChequeStatus.pending) {
      throw const ChequeException(ChequeException.notPending);
    }
    return row;
  }

  /// Clears a pending cheque on/after its due date by recording the
  /// payment. Requires `cheques.manage` and `payments.record`; period lock
  /// applies (payment dated now); audited. Returns the receipt/voucher ids.
  Future<List<int>> clearCheque(int id, {DateTime? now}) async {
    AccessGuard.require(PermissionRegistry.chequesManage);
    AccessGuard.require(PermissionRegistry.paymentsRecord);
    final at = now ?? DateTime.now();
    final helper = DatabaseHelper.instance;
    final db = await helper.database;
    return db.transaction((txn) async {
      final row = await _pendingRow(txn, id);
      final due = DateTime.parse(row['due_date'] as String);
      if (DateTime(at.year, at.month, at.day).isBefore(due)) {
        throw const ChequeException(ChequeException.notDueYet);
      }
      final amount = (row['amount'] as num).toDouble();
      final direction = row['direction'] as String;
      final number = row['cheque_number'] as String;
      final docId = row['document_id'] as int?;
      final List<int> paymentDocs;
      try {
        if (docId != null) {
          paymentDocs = [
            await helper.recordPaymentInTxn(
              txn,
              documentId: docId,
              amount: amount,
              paymentMethod: clearingMethod,
              reference: number,
            ),
          ];
        } else {
          paymentDocs = await helper.recordFifoPaymentInTxn(
            txn,
            contactId: row['contact_id'] as int,
            documentType: docTypeFor(direction),
            amount: amount,
            paymentMethod: clearingMethod,
            reference: number,
          );
        }
      } on PaymentAllocationException {
        throw const ChequeException(ChequeException.exceedsBalance);
      } on ArgumentError catch (e) {
        // S2-R6: only "exceeds remaining" is a balance problem.
        throw ChequeException(
          '${e.message}'.contains('exceed')
              ? ChequeException.exceedsBalance
              : ChequeException.invalidAmount,
        );
      } on StateError catch (e) {
        // S2-R6: linked document fully paid meanwhile, or cancelled/draft.
        // Anything else (period lock...) keeps its own message.
        if (e.message.contains('fully paid')) {
          throw const ChequeException(ChequeException.exceedsBalance);
        }
        if (e.message.contains('cancelled document') ||
            e.message.contains('draft document') ||
            e.message.contains('Document not found')) {
          throw const ChequeException(ChequeException.invalidDocument);
        }
        rethrow;
      }
      await txn.update(
        'cheques',
        {
          'status': ChequeStatus.cleared,
          'cleared_at': at.toIso8601String(),
          'cleared_by': AccessContext.currentUserId,
          'payment_document_ids': paymentDocs.join(','),
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      await AuditService.instance.logEvent(
        txn,
        'cheque_cleared',
        entityType: 'cheque',
        entityId: id,
        details: 'amount=$amount payments=${paymentDocs.join(",")}',
      );
      return paymentDocs;
    });
  }

  /// Marks a pending cheque bounced (no money moves). Audited.
  Future<void> bounceCheque(int id, {String? reason}) =>
      _close(id, ChequeStatus.bounced, 'cheque_bounced', reason);

  /// Cancels a pending cheque (returned/void). Audited.
  Future<void> cancelCheque(int id, {String? reason}) =>
      _close(id, ChequeStatus.cancelled, 'cheque_cancelled', reason);

  Future<void> _close(
    int id,
    String status,
    String action,
    String? reason,
  ) async {
    AccessGuard.require(PermissionRegistry.chequesManage);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      await _pendingRow(txn, id);
      final prefix = status == ChequeStatus.bounced ? 'bounced' : 'cancelled';
      await txn.update(
        'cheques',
        {
          'status': status,
          '${prefix}_at': DateTime.now().toIso8601String(),
          '${prefix}_by': AccessContext.currentUserId,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      final r = reason?.trim() ?? '';
      await AuditService.instance.logEvent(
        txn,
        action,
        entityType: 'cheque',
        entityId: id,
        details: r.isEmpty ? null : 'reason="$r"',
      );
    });
  }

  /// Cheques (newest due first), optionally filtered by [status].
  Future<List<Cheque>> list({String? status}) async {
    AccessGuard.require(PermissionRegistry.chequesManage);
    final db = await DatabaseHelper.instance.database;
    final rows = await db.rawQuery(
      '''
      SELECT q.*, c.name AS contact_name, d.document_number AS document_number
      FROM cheques q
      LEFT JOIN contacts c ON c.id = q.contact_id
      LEFT JOIN documents d ON d.id = q.document_id
      ${status == null ? '' : 'WHERE q.status = ?'}
      ORDER BY q.due_date DESC, q.id DESC
    ''',
      [?status],
    );
    return rows.map(Cheque.fromMap).toList();
  }

  /// Pending cheques due on or before [now] + [withinDays].
  Future<int> countDue({DateTime? now, int withinDays = 0}) async {
    final at = now ?? DateTime.now();
    final limit = _day(DateTime(at.year, at.month, at.day + withinDays));
    final db = await DatabaseHelper.instance.database;
    final r = await db.rawQuery(
      "SELECT COUNT(*) AS n FROM cheques WHERE status = 'pending' AND due_date <= ?",
      [limit],
    );
    return (r.first['n'] as num?)?.toInt() ?? 0;
  }
}
