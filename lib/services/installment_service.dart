import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import '../database/database_helper.dart';
import '../models/currency.dart';
import '../models/document.dart';
import '../models/document_status.dart';
import '../models/installment.dart';
import '../utils/money_utils.dart';
import 'access/access_context.dart';
import 'access/access_guard.dart';
import 'access/audit_service.dart';
import 'access/permission_registry.dart';

/// A plan with its derived installment states.
class InstallmentPlanDetails {
  final InstallmentPlan plan;
  final List<InstallmentView> installments;
  const InstallmentPlanDetails(this.plan, this.installments);

  double get outstanding => installments.fold(
    0.0,
    (s, v) => s + (v.outstanding > 0 ? v.outstanding : 0),
  );
}

/// An unpaid installment with its invoice, for the installments list.
class DueInstallment {
  final InstallmentView view;
  final int documentId;
  final String documentNumber;
  final String? partyName;
  final String currencyCode;
  const DueInstallment({
    required this.view,
    required this.documentId,
    required this.documentNumber,
    required this.partyName,
    required this.currencyCode,
  });
}

/// S2-12: installment schedules on credit invoices. Schedules only: money is
/// still recorded through the normal payment flow (receipts, FIFO, deposits,
/// returns), and what each installment has received is derived from the
/// invoice's remaining balance, oldest installment first. No journal entry,
/// no stock, no period-lock impact.
class InstallmentService {
  InstallmentService._();
  static final InstallmentService instance = InstallmentService._();

  static bool _isOpenInvoice(Document d, int digits) =>
      d.type == DocumentTypes.invoice &&
      d.status != DocumentStatus.draft &&
      d.status != DocumentStatus.cancelled &&
      MoneyUtils.toMinorUnits(d.remaining, digits) > 0;

  /// Whether [doc] can receive a new plan (issued credit invoice with an
  /// open balance). Does not check for an existing plan.
  static bool isEligible(Document doc) =>
      _isOpenInvoice(doc, Currency.decimalDigitsForCode(doc.currencyCode));

  static String _day(DateTime d) =>
      DateTime(d.year, d.month, d.day).toIso8601String().substring(0, 10);

  /// Creates a plan covering the invoice's current remaining balance in
  /// [count] equal installments (last takes the minor-unit remainder).
  /// Requires `installments.manage`; audited.
  Future<int> createPlan({
    required int documentId,
    required int count,
    required DateTime firstDueDate,
    String frequency = InstallmentFrequency.monthly,
    String? note,
  }) async {
    AccessGuard.require(PermissionRegistry.installmentsManage);
    final db = await DatabaseHelper.instance.database;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'documents',
        where: 'id = ?',
        whereArgs: [documentId],
      );
      if (rows.isEmpty) {
        throw const InstallmentException(InstallmentException.notFound);
      }
      final doc = Document.fromMap(rows.first);
      final digits = Currency.decimalDigitsForCode(doc.currencyCode);
      if (!_isOpenInvoice(doc, digits)) {
        throw const InstallmentException(InstallmentException.notEligible);
      }
      final first = DateTime(
        firstDueDate.year,
        firstDueDate.month,
        firstDueDate.day,
      );
      final docDay = DateTime(doc.date.year, doc.date.month, doc.date.day);
      if (first.isBefore(docDay)) {
        throw const InstallmentException(InstallmentException.invalidDate);
      }
      final existing = await txn.query(
        'installment_plans',
        columns: ['id'],
        where: "document_id = ? AND status = 'active'",
        whereArgs: [documentId],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        throw const InstallmentException(InstallmentException.alreadyHasPlan);
      }
      final schedule = InstallmentScheduler.generate(
        total: doc.remaining,
        count: count,
        firstDue: first,
        frequency: frequency,
        digits: digits,
      );
      final total = MoneyUtils.fromMinorUnits(
        schedule.fold<int>(
          0,
          (s, e) => s + MoneyUtils.toMinorUnits(e.amount, digits),
        ),
        digits,
      );
      final trimmedNote = note?.trim();
      final planId = await txn.insert('installment_plans', {
        'document_id': documentId,
        'contact_id': doc.contactId,
        'total_amount': total,
        'installment_count': count,
        'frequency': frequency,
        'first_due_date': _day(first),
        'status': 'active',
        'note': (trimmedNote == null || trimmedNote.isEmpty)
            ? null
            : trimmedNote,
        'created_at': DateTime.now().toIso8601String(),
        'created_by': AccessContext.currentUserId,
      });
      for (var i = 0; i < schedule.length; i++) {
        await txn.insert('installments', {
          'plan_id': planId,
          'seq': i + 1,
          'due_date': _day(schedule[i].due),
          'amount': schedule[i].amount,
          'status': InstallmentStatus.pending,
        });
      }
      await AuditService.instance.logEvent(
        txn,
        'installment_plan_created',
        entityType: 'document',
        entityId: documentId,
        details:
            'plan=$planId count=$count frequency=$frequency '
            'first_due=${_day(first)} total=$total',
      );
      return planId;
    });
  }

  /// Cancels an active plan (schedule only; payments untouched).
  /// Requires `installments.manage`; audited.
  Future<void> cancelPlan(int planId) async {
    AccessGuard.require(PermissionRegistry.installmentsManage);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'installment_plans',
        where: 'id = ?',
        whereArgs: [planId],
      );
      if (rows.isEmpty) {
        throw const InstallmentException(InstallmentException.notFound);
      }
      if (rows.first['status'] != 'active') {
        throw const InstallmentException(InstallmentException.notActive);
      }
      await txn.update(
        'installment_plans',
        {
          'status': 'cancelled',
          'cancelled_at': DateTime.now().toIso8601String(),
          'cancelled_by': AccessContext.currentUserId,
        },
        where: 'id = ?',
        whereArgs: [planId],
      );
      await txn.update(
        'installments',
        {'status': InstallmentStatus.cancelled},
        where: 'plan_id = ?',
        whereArgs: [planId],
      );
      await AuditService.instance.logEvent(
        txn,
        'installment_plan_cancelled',
        entityType: 'document',
        entityId: rows.first['document_id'] as int,
        details: 'plan=$planId',
      );
    });
  }

  Future<List<Installment>> _installments(
    DatabaseExecutor db,
    int planId,
  ) async => (await db.query(
    'installments',
    where: 'plan_id = ?',
    whereArgs: [planId],
    orderBy: 'seq',
  )).map(Installment.fromMap).toList();

  /// The active plan of [documentId] (else the latest one), with derived
  /// installment states; null when the invoice never had a plan.
  Future<InstallmentPlanDetails?> getPlanForDocument(
    int documentId, {
    DateTime? now,
  }) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'installment_plans',
      where: 'document_id = ?',
      whereArgs: [documentId],
      orderBy: "CASE status WHEN 'active' THEN 0 ELSE 1 END, id DESC",
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final plan = InstallmentPlan.fromMap(rows.first);
    final docRows = await db.query(
      'documents',
      where: 'id = ?',
      whereArgs: [documentId],
    );
    if (docRows.isEmpty) return null;
    final doc = Document.fromMap(docRows.first);
    return InstallmentPlanDetails(
      plan,
      InstallmentScheduler.allocate(
        plan: plan,
        installments: await _installments(db, plan.id),
        invoiceRemaining: doc.remaining,
        today: now ?? DateTime.now(),
        invoiceCancelled: doc.status == DocumentStatus.cancelled,
        digits: Currency.decimalDigitsForCode(doc.currencyCode),
      ),
    );
  }

  /// Unpaid installments of active plans on open invoices, overdue first
  /// then by due date.
  Future<List<DueInstallment>> getDueInstallments({DateTime? now}) async {
    final today = now ?? DateTime.now();
    final db = await DatabaseHelper.instance.database;
    final plans = await db.rawQuery('''
      SELECT p.*, d.document_number AS doc_number, d.remaining AS doc_remaining,
             d.currency_code AS doc_currency, d.status AS doc_status,
             COALESCE(c.name, d.recipient_name) AS party_name
      FROM installment_plans p
      JOIN documents d ON d.id = p.document_id
      LEFT JOIN contacts c ON c.id = d.contact_id
      WHERE p.status = 'active' AND d.type = 'invoice'
        AND d.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
    ''');
    final out = <DueInstallment>[];
    for (final r in plans) {
      final plan = InstallmentPlan.fromMap(r);
      final currency = r['doc_currency'] as String? ?? 'SDG';
      final views = InstallmentScheduler.allocate(
        plan: plan,
        installments: await _installments(db, plan.id),
        invoiceRemaining: (r['doc_remaining'] as num?)?.toDouble() ?? 0,
        today: today,
        digits: Currency.decimalDigitsForCode(currency),
      );
      for (final v in views) {
        if (v.status == InstallmentStatus.paid) continue;
        out.add(
          DueInstallment(
            view: v,
            documentId: plan.documentId,
            documentNumber: r['doc_number'] as String,
            partyName: r['party_name'] as String?,
            currencyCode: currency,
          ),
        );
      }
    }
    out.sort((a, b) {
      final ao = a.view.status == InstallmentStatus.overdue ? 0 : 1;
      final bo = b.view.status == InstallmentStatus.overdue ? 0 : 1;
      if (ao != bo) return ao - bo;
      return a.view.installment.dueDate.compareTo(b.view.installment.dueDate);
    });
    return out;
  }

  /// Number of overdue installments (set-based; same rule as
  /// [InstallmentScheduler.allocate]: an installment is unpaid while the
  /// cumulative amount through it exceeds plan total − invoice remaining).
  Future<int> countOverdue({DateTime? now, DatabaseExecutor? txn}) async {
    final today = _day(now ?? DateTime.now());
    final db = txn ?? await DatabaseHelper.instance.database;
    final r = await db.rawQuery(
      '''
      SELECT COUNT(*) AS n
      FROM installments i
      JOIN installment_plans p ON p.id = i.plan_id
      JOIN documents d ON d.id = p.document_id
      WHERE p.status = 'active' AND d.type = 'invoice'
        AND d.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
        AND i.due_date < ?
        AND (SELECT SUM(j.amount) FROM installments j
             WHERE j.plan_id = i.plan_id AND j.seq <= i.seq)
            > MAX(p.total_amount - MAX(d.remaining, 0), 0) + 0.0001
      ''',
      [today],
    );
    return (r.first['n'] as num?)?.toInt() ?? 0;
  }
}
