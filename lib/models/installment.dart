import '../utils/money_utils.dart';

/// S2-12: installment plans on credit invoices.
abstract final class InstallmentFrequency {
  static const String monthly = 'monthly';
  static const String weekly = 'weekly';
  static const List<String> values = [monthly, weekly];
}

/// Effective (derived) status of one installment.
abstract final class InstallmentStatus {
  static const String pending = 'pending';
  static const String partial = 'partial';
  static const String paid = 'paid';
  static const String overdue = 'overdue';
  static const String cancelled = 'cancelled';
}

class InstallmentException implements Exception {
  static const String notEligible = 'not_eligible';
  static const String alreadyHasPlan = 'already_has_plan';
  static const String invalidCount = 'invalid_count';
  static const String invalidDate = 'invalid_date';
  static const String invalidFrequency = 'invalid_frequency';
  static const String notFound = 'not_found';
  static const String notActive = 'not_active';
  static const String planBlocksEdit = 'plan_blocks_edit'; // S2-R6

  final String code;
  const InstallmentException(this.code);

  @override
  String toString() => 'InstallmentException($code)';
}

/// One scheduled installment (stored).
class Installment {
  final int? id;
  final int planId;
  final int seq;
  final DateTime dueDate;
  final double amount;
  final String status; // stored: pending | cancelled

  const Installment({
    this.id,
    required this.planId,
    required this.seq,
    required this.dueDate,
    required this.amount,
    this.status = InstallmentStatus.pending,
  });

  factory Installment.fromMap(Map<String, Object?> m) => Installment(
    id: m['id'] as int?,
    planId: m['plan_id'] as int,
    seq: m['seq'] as int,
    dueDate: DateTime.parse(m['due_date'] as String),
    amount: (m['amount'] as num).toDouble(),
    status: m['status'] as String? ?? InstallmentStatus.pending,
  );
}

class InstallmentPlan {
  final int id;
  final int documentId;
  final int? contactId;
  final double totalAmount;
  final int count;
  final String frequency;
  final DateTime firstDueDate;
  final String status; // active | cancelled
  final String? note;
  final DateTime createdAt;

  const InstallmentPlan({
    required this.id,
    required this.documentId,
    this.contactId,
    required this.totalAmount,
    required this.count,
    required this.frequency,
    required this.firstDueDate,
    required this.status,
    this.note,
    required this.createdAt,
  });

  bool get isActive => status == 'active';

  factory InstallmentPlan.fromMap(Map<String, Object?> m) => InstallmentPlan(
    id: m['id'] as int,
    documentId: m['document_id'] as int,
    contactId: m['contact_id'] as int?,
    totalAmount: (m['total_amount'] as num).toDouble(),
    count: m['installment_count'] as int,
    frequency: m['frequency'] as String? ?? InstallmentFrequency.monthly,
    firstDueDate: DateTime.parse(m['first_due_date'] as String),
    status: m['status'] as String? ?? 'active',
    note: m['note'] as String?,
    createdAt: DateTime.parse(m['created_at'] as String),
  );
}

/// An installment with what has been paid on it (derived) and its
/// effective status.
class InstallmentView {
  final Installment installment;
  final double paid;
  final String status;

  const InstallmentView(this.installment, this.paid, this.status);

  double get outstanding => installment.amount - paid;
}

/// Pure schedule and allocation rules (unit-tested).
abstract final class InstallmentScheduler {
  static const int maxCount = 120;

  /// Due date of installment [index] (0-based). Monthly keeps the day of
  /// [first], clamped to the month's last day (31 Jan -> 28/29 Feb).
  static DateTime dueDate(DateTime first, String frequency, int index) {
    final f = DateTime(first.year, first.month, first.day);
    if (frequency == InstallmentFrequency.weekly) {
      return DateTime(f.year, f.month, f.day + 7 * index);
    }
    final lastDay = DateTime(f.year, f.month + index + 1, 0).day;
    return DateTime(f.year, f.month + index, f.day > lastDay ? lastDay : f.day);
  }

  /// Equal split in minor units; the last installment takes the remainder,
  /// so the amounts sum exactly to [total] (rounded to [digits]).
  static List<({DateTime due, double amount})> generate({
    required double total,
    required int count,
    required DateTime firstDue,
    required String frequency,
    int digits = 2,
  }) {
    if (count < 1 || count > maxCount) {
      throw const InstallmentException(InstallmentException.invalidCount);
    }
    if (!InstallmentFrequency.values.contains(frequency)) {
      throw const InstallmentException(InstallmentException.invalidFrequency);
    }
    final totalMinor = MoneyUtils.toMinorUnits(total, digits);
    if (totalMinor <= 0) {
      throw const InstallmentException(InstallmentException.notEligible);
    }
    final per = totalMinor ~/ count;
    if (per <= 0) {
      throw const InstallmentException(InstallmentException.invalidCount);
    }
    return [
      for (var i = 0; i < count; i++)
        (
          due: dueDate(firstDue, frequency, i),
          amount: MoneyUtils.fromMinorUnits(
            i == count - 1 ? totalMinor - per * (count - 1) : per,
            digits,
          ),
        ),
    ];
  }

  /// Settles installments oldest first with what was paid since the plan
  /// was made: plan total − the invoice's remaining balance now (clamped to
  /// 0..total). [invoiceCancelled] or a cancelled plan marks all cancelled.
  static List<InstallmentView> allocate({
    required InstallmentPlan plan,
    required List<Installment> installments,
    required double invoiceRemaining,
    required DateTime today,
    bool invoiceCancelled = false,
    int digits = 2,
  }) {
    final sorted = [...installments]..sort((a, b) => a.seq.compareTo(b.seq));
    if (!plan.isActive || invoiceCancelled) {
      return [
        for (final i in sorted)
          InstallmentView(i, 0, InstallmentStatus.cancelled),
      ];
    }
    final totalMinor = MoneyUtils.toMinorUnits(plan.totalAmount, digits);
    final remainingMinor = MoneyUtils.toMinorUnits(invoiceRemaining, digits);
    var left = (totalMinor - remainingMinor).clamp(0, totalMinor);
    final day = DateTime(today.year, today.month, today.day);
    final out = <InstallmentView>[];
    for (final i in sorted) {
      final amt = MoneyUtils.toMinorUnits(i.amount, digits);
      final paid = left < amt ? left : amt;
      left -= paid;
      final String status;
      if (paid >= amt) {
        status = InstallmentStatus.paid;
      } else if (i.dueDate.isBefore(day)) {
        status = InstallmentStatus.overdue;
      } else if (paid > 0) {
        status = InstallmentStatus.partial;
      } else {
        status = InstallmentStatus.pending;
      }
      out.add(
        InstallmentView(i, MoneyUtils.fromMinorUnits(paid, digits), status),
      );
    }
    return out;
  }
}
