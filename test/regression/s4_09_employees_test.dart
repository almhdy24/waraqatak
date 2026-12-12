// S4-09: employees light (v66): payments are standard expense vouchers
// linked to the employee (journal/parity through the normal path).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/access/access_seeder.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/employee_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s409');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s4_09');
    await databaseFactory.setDatabasesPath(tempDir.path);
    db = await helper.database;
    await helper.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '0912345678',
        address: 'a',
        taxRate: 0,
        currencyCode: 'SDG',
      ),
    );
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('v66 idempotent; accountant template', () async {
    final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await DatabaseHelper.ensureEmployees(o);
    await DatabaseHelper.ensureEmployees(o);
    expect(await o.query('employees'), isEmpty);
    await o.close();
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateAccountant,
      ),
      contains(PermissionRegistry.employeesManage),
    );
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateSalesperson,
      ),
      isNot(contains(PermissionRegistry.employeesManage)),
    );
  });

  test('pay salary = expense voucher linked; totals exclude cancelled; '
      'inactive refused; parity holds', () async {
    final e = await EmployeeService.add(name: 'Omar', monthlySalary: 500);
    final v1 = await EmployeeService.recordPayment(
      e,
      amount: 500,
      kind: 'salary',
      period: '2026-11',
    );
    final v2 = await EmployeeService.recordPayment(
      e,
      amount: 50,
      kind: 'advance',
    );
    final d = (await helper.getDocumentById(v1))!;
    expect(d.type, 'expense_voucher');
    expect(d.paid, 500);
    expect((await EmployeeService.totalsPaid())[e], 550);
    await DocumentService.cancelDocument(v2);
    expect((await EmployeeService.totalsPaid())[e], 500);
    await JournalBackfillService.verifyParity();
    await expectLater(
      EmployeeService.recordPayment(e, amount: 0, kind: 'salary'),
      throwsA(isA<EmployeeException>()),
    );
    await EmployeeService.setActive(e, false);
    await expectLater(
      EmployeeService.recordPayment(e, amount: 5, kind: 'salary'),
      throwsA(isA<EmployeeException>()),
    );
    expect(
      await db.query('audit_log', where: "action = 'employee_paid'"),
      hasLength(2),
    );
  });
}
