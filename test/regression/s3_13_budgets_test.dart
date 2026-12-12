// S3-13: budgets and budget vs actual.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/access/access_error.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/chart_of_accounts_service.dart';
import 'package:warqatek/services/access/access_seeder.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/budget_service.dart';
import 'package:warqatek/services/accounting/year_end_service.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
import 'package:warqatek/services/accounting/manual_journal_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s313');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_13');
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
    await ChartOfAccountsService.addAccount(
      code: '6200',
      nameAr: 'إيجار',
      nameEn: 'Rent',
      type: AccountType.expense,
    );
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    Accounts.setChart(const []);
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> entry(DateTime d, String dr, String cr, double amount) =>
      ManualJournalService.post(
        date: d,
        memo: 'm',
        lines: [
          ManualLineInput(dr, debit: amount),
          ManualLineInput(cr, credit: amount),
        ],
      );

  test('spread exact; v60 table idempotent on an old DB', () async {
    expect(BudgetService.spread(1000).fold(0, (s, v) => s + v), 1000);
    expect(BudgetService.spread(1000).last, 84);
    final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await DatabaseHelper.ensureBudgets(o);
    await DatabaseHelper.ensureBudgets(o);
    expect(await o.query('budget_lines'), isEmpty);
    await o.close();
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateAccountant,
      ),
      contains(PermissionRegistry.budgetsManage),
    );
  });

  test('set, replace, compare with actuals (closing ignored), audit, '
      'validation, permission', () async {
    await BudgetService.setMonthly(2026, '6200', List.filled(12, 10));
    await BudgetService.setMonthly(2026, '4900', [
      for (var i = 0; i < 12; i++) 100,
    ]);
    await BudgetService.setMonthly(2026, '6200', List.filled(12, 20));
    expect((await BudgetService.load(2026))['6200']!.first, 2000);
    expect(
      await db.query('audit_log', where: "action = 'budget_changed'"),
      hasLength(3),
    );
    await entry(DateTime(2026, 1, 10), '6200', '1110', 25);
    await entry(DateTime(2026, 2, 10), '1110', '4900', 150);
    await entry(DateTime(2026, 4, 10), '6200', '1110', 99); // outside range
    await YearEndService.close(DateTime(2026, 2, 28));
    final book = await LedgerService.load(forceDerived: true);
    final r = BudgetService.compare(
      book.entries,
      await BudgetService.load(2026),
      year: 2026,
      fromMonth: 1,
      toMonth: 3,
      decimalDigits: 2,
    );
    final rows = {for (final x in r.rows) x.accountCode: x};
    expect(rows['6200']!.budgetMinor, 6000);
    expect(rows['6200']!.actualMinor, 2500);
    expect(rows['6200']!.favourable, isTrue);
    expect(rows['4900']!.budgetMinor, 30000);
    expect(rows['4900']!.actualMinor, 15000);
    expect(rows['4900']!.favourable, isFalse);
    expect(r.budgetProfitMinor, 30000 - 6000);
    expect(r.actualProfitMinor, 15000 - 2500);
    final live = await BudgetService.report(2026, fromMonth: 1, toMonth: 3);
    expect(live.actualProfitMinor, r.actualProfitMinor);
    // Budgets never touch the journal (3 entries + 1 closing line).
    expect(
      await db.query('journal_lines', where: "account_code = '6200'"),
      hasLength(4 - 1),
    );

    await expectLater(
      BudgetService.setMonthly(2026, '1110', List.filled(12, 1)),
      throwsA(isA<BudgetException>()),
    );
    await expectLater(
      BudgetService.setMonthly(2026, '6200', List.filled(11, 1)),
      throwsA(isA<BudgetException>()),
    );
    await expectLater(
      BudgetService.setMonthly(2026, '6200', List.filled(12, -1)),
      throwsA(isA<BudgetException>()),
    );
    SessionManager.instance.setSessionForTesting(
      AppUser(
        id: 'u',
        workspaceId: AccessDao.defaultWorkspaceId,
        username: 'u',
        displayName: 'u',
        roleId: 'r',
        isOwner: false,
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      ),
      permissions: {PermissionRegistry.reportsViewFinancials},
    );
    await BudgetService.report(2026);
    await expectLater(
      BudgetService.setMonthly(2026, '6200', List.filled(12, 1)),
      throwsA(isA<PermissionDeniedException>()),
    );
  });
}
