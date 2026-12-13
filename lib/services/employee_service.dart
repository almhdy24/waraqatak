import '../database/database_helper.dart';
import '../utils/money_utils.dart';
import 'access/access_guard.dart';
import 'access/audit_service.dart';
import 'access/permission_registry.dart';
import 'document_service.dart';

class EmployeeException implements Exception {
  const EmployeeException(this.code);
  final String code;
  static const invalidName = 'invalid_name';
  static const invalidAmount = 'invalid_amount';
  static const inactive = 'inactive';
  static const notFound = 'not_found';
  @override
  String toString() => 'EmployeeException($code)';
}

class Employee {
  const Employee({
    required this.id,
    required this.name,
    required this.monthlySalary,
    required this.isActive,
    this.phone,
    this.jobTitle,
  });
  final int id;
  final String name;
  final double monthlySalary;
  final bool isActive;
  final String? phone;
  final String? jobTitle;
  factory Employee.fromMap(Map<String, Object?> m) => Employee(
    id: m['id'] as int,
    name: m['name'] as String,
    monthlySalary: (m['monthly_salary'] as num?)?.toDouble() ?? 0,
    isActive: (m['is_active'] as int? ?? 1) == 1,
    phone: m['phone'] as String?,
    jobTitle: m['job_title'] as String?,
  );
}

/// S4-09: employees (light). A salary/advance/commission payment is an
/// ordinary standalone expense voucher created through
/// [DocumentService.createDocument] (journal, cash, period lock, shifts and
/// reports unchanged: it books to 6100 like any expense voucher) plus a
/// link row to the employee. Advances are therefore expensed, not carried
/// as a receivable (no employee subledger yet). `employees.manage`
/// (sensitive; accountant), audited.
class EmployeeService {
  EmployeeService._();

  static const kinds = ['salary', 'advance', 'commission'];

  static Future<int> add({
    required String name,
    double monthlySalary = 0,
    String? phone,
    String? jobTitle,
  }) async {
    AccessGuard.require(PermissionRegistry.employeesManage);
    final n = name.trim();
    if (n.isEmpty || n.length > 120) {
      throw const EmployeeException(EmployeeException.invalidName);
    }
    if (!MoneyUtils.isValidAmount(monthlySalary) || monthlySalary < 0) {
      throw const EmployeeException(EmployeeException.invalidAmount);
    }
    final db = await DatabaseHelper.instance.database;
    return db.transaction((txn) async {
      final id = await txn.insert('employees', {
        'name': n,
        'phone': phone,
        'job_title': jobTitle,
        'monthly_salary': monthlySalary,
        'created_at': DateTime.now().toIso8601String(),
      });
      await AuditService.instance.logEvent(
        txn,
        'employee_added',
        entityType: 'employee',
        entityId: id,
        details: n,
      );
      return id;
    });
  }

  static Future<List<Employee>> list() async {
    AccessGuard.require(PermissionRegistry.employeesManage);
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query('employees', orderBy: 'is_active DESC, name');
    return rows.map(Employee.fromMap).toList();
  }

  static Future<void> setActive(int id, bool active) async {
    AccessGuard.require(PermissionRegistry.employeesManage);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final c = await txn.update(
        'employees',
        {'is_active': active ? 1 : 0},
        where: 'id = ?',
        whereArgs: [id],
      );
      if (c == 0) throw const EmployeeException(EmployeeException.notFound);
      await AuditService.instance.logEvent(
        txn,
        'employee_active_changed',
        entityType: 'employee',
        entityId: id,
        details: 'active=$active',
      );
    });
  }

  /// Pays [amount] to employee [id] as an expense voucher; returns its id.
  static Future<int> recordPayment(
    int id, {
    required double amount,
    required String kind,
    String paymentMethod = 'cash',
    DateTime? date,
    String? period,
    String? kindLabel,
  }) async {
    AccessGuard.require(PermissionRegistry.employeesManage);
    if (!kinds.contains(kind) ||
        !MoneyUtils.isValidAmount(amount) ||
        amount <= 0) {
      throw const EmployeeException(EmployeeException.invalidAmount);
    }
    final helper = DatabaseHelper.instance;
    final db = await helper.database;
    final e = await db.query('employees', where: 'id = ?', whereArgs: [id]);
    if (e.isEmpty) throw const EmployeeException(EmployeeException.notFound);
    final emp = Employee.fromMap(e.first);
    if (!emp.isActive) {
      throw const EmployeeException(EmployeeException.inactive);
    }
    final business = await helper.getFirstBusiness();
    if (business == null) {
      throw const EmployeeException(EmployeeException.notFound);
    }
    final docId = await DocumentService.createDocument(
      type: 'expense_voucher',
      business: business,
      items: const [],
      paid: amount,
      paymentMethod: paymentMethod,
      date: date,
      recipientName: emp.name,
      // UX-1: the caller passes the kind in the app language (display
      // text only; employee_payments.kind keeps the key).
      notes: '${kindLabel ?? kind}${period == null ? '' : ' $period'}',
    );
    await db.transaction((txn) async {
      await txn.insert('employee_payments', {
        'employee_id': id,
        'document_id': docId,
        'kind': kind,
        'period': period,
        'created_at': DateTime.now().toIso8601String(),
      });
      await AuditService.instance.logEvent(
        txn,
        'employee_paid',
        entityType: 'employee',
        entityId: id,
        details: 'kind=$kind document=$docId amount=$amount',
      );
    });
    return docId;
  }

  /// Total paid per employee (cancelled vouchers excluded).
  static Future<Map<int, double>> totalsPaid() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.rawQuery(
      'SELECT ep.employee_id AS e, COALESCE(SUM(d.paid), 0) AS t '
      'FROM employee_payments ep JOIN documents d ON d.id = ep.document_id '
      "WHERE d.status != 'cancelled' GROUP BY ep.employee_id",
    );
    return {for (final r in rows) r['e'] as int: (r['t'] as num).toDouble()};
  }
}
