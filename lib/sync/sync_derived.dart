import 'dart:math' as math;

import 'package:sqflite/sqflite.dart';

import '../database/database_helper.dart';
import '../models/currency.dart';
import '../models/document_status.dart';
import '../services/accounting/journal_backfill_service.dart';
import '../utils/money_utils.dart';

/// Derived values recomputed on every device from synced facts (contract
/// 1.4). Never sent; recomputed from all facts so arrival order does not
/// matter.
abstract final class SyncDerived {
  /// Types whose `paid` is the sum of their payment rows (contract 1.4).
  static const _paymentDriven = {'invoice', 'purchase'};

  /// Vouchers carry their own amount: the app writes total = paid = amount
  /// (see WINDOWS_SYNC_NOTES.md, "paid of vouchers").
  static const _vouchers = {'payment_receipt', 'expense_voucher'};

  static const _paymentStatuses = {
    DocumentStatus.issued,
    DocumentStatus.partiallyPaid,
    DocumentStatus.paid,
  };

  /// Paid, remaining and payment-driven status of [documents].
  static Future<void> documents(
    DatabaseExecutor txn,
    Iterable<int> documents,
  ) async {
    for (final id in documents.toSet()) {
      final rows = await txn.rawQuery(
        'SELECT type, status, total, currency_code FROM documents WHERE id = ?',
        [id],
      );
      if (rows.isEmpty) continue;
      final d = rows.first;
      final type = d['type'] as String? ?? '';
      final total = (d['total'] as num?)?.toDouble() ?? 0.0;
      final digits = Currency.decimalDigitsForCode(
        d['currency_code'] as String? ?? 'SDG',
      );
      double paid;
      if (_vouchers.contains(type)) {
        paid = total;
      } else {
        final sum = await txn.rawQuery(
          'SELECT COUNT(*) AS n, COALESCE(SUM(amount), 0) AS s '
          'FROM document_payments WHERE document_id = ?',
          [id],
        );
        final n = (sum.first['n'] as num?)?.toInt() ?? 0;
        if (n == 0 && !_paymentDriven.contains(type)) continue;
        paid = math.max(0.0, (sum.first['s'] as num?)?.toDouble() ?? 0.0);
      }
      paid = MoneyUtils.round(paid, digits);
      final status = d['status'] as String?;
      await txn.update(
        'documents',
        {
          'paid': paid,
          'remaining': MoneyUtils.calculateRemaining(total, paid, digits),
          if (status != null && _paymentStatuses.contains(status))
            'status': DocumentStatus.fromPayment(
              paid,
              total,
              decimalDigits: digits,
            ),
        },
        where: 'id = ?',
        whereArgs: [id],
      );
    }
  }

  /// `payment_methods.account_code` from the latest history row, through
  /// the app's own re-sync (S3-03).
  static Future<void> paymentMethods(DatabaseExecutor txn) =>
      DatabaseHelper.ensurePaymentMethodAccounts(txn);

  /// Rebuilds the journal and checks parity; throws on a mismatch.
  static Future<void> journal(DatabaseExecutor txn) =>
      JournalBackfillService.rebuildInTransaction(txn);

  /// Documents whose stored `paid` differs from the payment rows, among
  /// invoices and purchases (founding readiness, contract 1.4).
  static Future<int> paidMismatches(DatabaseExecutor txn) async {
    final rows = await txn.rawQuery(
      "SELECT d.id, d.paid, d.currency_code, "
      "(SELECT COALESCE(SUM(amount), 0) FROM document_payments p "
      "WHERE p.document_id = d.id) AS s FROM documents d "
      "WHERE d.type IN ('invoice', 'purchase')",
    );
    var n = 0;
    for (final r in rows) {
      final digits = Currency.decimalDigitsForCode(
        r['currency_code'] as String? ?? 'SDG',
      );
      final stored = MoneyUtils.toMinorUnits(
        (r['paid'] as num?)?.toDouble() ?? 0.0,
        digits,
      );
      final derived = MoneyUtils.toMinorUnits(
        math.max(0.0, (r['s'] as num?)?.toDouble() ?? 0.0),
        digits,
      );
      if (stored != derived) n++;
    }
    return n;
  }
}
