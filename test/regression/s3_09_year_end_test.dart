// S3-09: year-end closing into 3400 retained earnings.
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
import 'package:warqatek/services/access/access_seeder.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/chart_of_accounts_service.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/accounting/journal_repair_service.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
import 'package:warqatek/services/accounting/manual_journal_service.dart';
import 'package:warqatek/services/accounting/year_end_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s309');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_09');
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

  Future<int> bal(String code) async {
    final r = await db.rawQuery(
      'SELECT COALESCE(SUM(debit_minor - credit_minor), 0) b '
      'FROM journal_lines WHERE account_code = ?',
      [code],
    );
    return (r.first['b'] as num).toInt();
  }

  Future<void> noDrift() async {
    await JournalBackfillService.verifyParity(executor: db);
    expect(
      (await JournalRepairService.dryRun(db)).diffs.where((d) => !d.costOnly),
      isEmpty,
    );
  }

  Future<int> entry(DateTime d, String dr, String cr, double amount) =>
      ManualJournalService.post(
        date: d,
        memo: 'm',
        lines: [
          ManualLineInput(dr, debit: amount),
          ManualLineInput(cr, credit: amount),
        ],
      );

  final y2025 = DateTime(2025, 12, 31);

  Future<void> seed2025() async {
    await entry(DateTime(2025, 5, 1), '1110', '4900', 100);
    await entry(DateTime(2025, 6, 1), '6100', '1110', 37);
    await entry(DateTime(2025, 7, 1), '6200', '1110', 10);
  }

  test('3400 seeded on an old DB (idempotent); template permissions', () async {
    final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await o.execute(
      'CREATE TABLE accounts (code TEXT PRIMARY KEY, name_ar TEXT, '
      'name_en TEXT, type TEXT, normal_side TEXT, is_system INTEGER)',
    );
    await DatabaseHelper.ensureChartOfAccounts(o);
    await DatabaseHelper.ensureChartOfAccounts(o);
    final r = await o.query('accounts', where: "code = '3400'");
    expect(r.single['type'], 'equity');
    expect(r.single['is_system'], 1);
    await o.close();
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateAccountant,
      ),
      contains(PermissionRegistry.accountingYearEnd),
    );
    expect(
      AccessSeeder.getPermissionsForTemplate(AccessSeeder.roleTemplateManager),
      isNot(contains(PermissionRegistry.accountingYearEnd)),
    );
  });

  test('preview, close: P&L accounts (incl. user 6200) to 3400, parity, '
      'closed year income statement unchanged, next year starts at zero, '
      'rebuild keeps it; audit', () async {
    await seed2025();
    await entry(DateTime(2026, 2, 1), '1110', '4900', 20);
    final p = await YearEndService.preview(y2025);
    expect(
      {for (final l in p.lines) l.accountCode: l.balanceMinor},
      {'4900': -10000, '6100': 3700, '6200': 1000},
    );
    expect(p.netProfitMinor, 5300);
    expect(await bal('3400'), 0); // dry run writes nothing

    final id = await YearEndService.close(y2025);
    expect(await bal('4900'), -2000); // 2026 income untouched
    expect(await bal('6100'), 0);
    expect(await bal('6200'), 0);
    expect(await bal('3400'), -5300);
    await noDrift();

    for (final forceDerived in [true, false]) {
      final book = await LedgerService.load(
        forceDerived: forceDerived,
        forcePersisted: !forceDerived,
      );
      final is25 = AccountingReports.incomeStatement(
        book.entries,
        from: DateTime(2025, 1, 1),
        to: y2025,
      );
      expect(is25.otherIncome, 100);
      expect(is25.operatingExpenses, 47); // S3-R2: user 6200 included
      final is26 = AccountingReports.incomeStatement(
        book.entries,
        from: DateTime(2026, 1, 1),
        to: DateTime(2026, 12, 31),
      );
      expect(is26.otherIncome, 20);
      expect(is26.operatingExpenses, 0);
      final bs = AccountingReports.balanceSheet(book.entries);
      expect(bs.equity[Accounts.retainedEarnings], 53);
      expect(bs.retainedEarnings, 20); // only the unclosed 2026 result
      expect(bs.isBalanced, isTrue);
    }

    // Closing entries are not manual entries for the manual screen.
    expect(
      (await ManualJournalService.list()).map((r) => r.id),
      isNot(contains(id)),
    );
    await expectLater(
      ManualJournalService.reverse(id),
      throwsA(isA<ManualJournalException>()),
    );

    await JournalBackfillService.rebuildJournal(dbOverride: db);
    expect(await bal('3400'), -5300);
    expect(
      (await db.query(
        'journal_entries',
        where: "source_type = 'closing'",
      )).length,
      1,
    );
    await noDrift();
    expect(
      await db.query(
        'audit_log',
        where: 'action = ?',
        whereArgs: ['year_end_closed'],
      ),
      hasLength(1),
    );
  });

  test('order, reversal only of latest, lock books, permission', () async {
    await seed2025();
    final first = await YearEndService.close(y2025);
    await expectLater(
      YearEndService.close(y2025),
      throwsA(
        isA<YearEndException>().having(
          (e) => e.code,
          'code',
          YearEndException.nothingToClose,
        ),
      ),
    );
    // S3-R3 (P1-1): the closing always locks the books through the year
    // end, so nothing can be posted into the closed year afterwards (and a
    // second closing of that year is refused by the lock as well).
    expect(await helper.getBooksClosedThrough(), y2025);
    await expectLater(
      entry(DateTime(2025, 12, 31), '1110', '4900', 5),
      throwsA(anything),
    );
    await expectLater(YearEndService.close(y2025), throwsA(anything));
    await entry(DateTime(2026, 3, 1), '1110', '4900', 8);
    final second = await YearEndService.close(DateTime(2026, 12, 31));
    expect(await bal('4900'), 0);
    expect(await bal('3400'), -(5300 + 800));
    await expectLater(
      YearEndService.reverse(first),
      throwsA(
        isA<YearEndException>().having(
          (e) => e.code,
          'code',
          YearEndException.notLatest,
        ),
      ),
    );
    // reversal needs the period reopened first (audited lock change)
    await expectLater(
      YearEndService.reverse(second),
      throwsA(isA<StateError>()),
    );
    await helper.setBooksClosedThrough(y2025);
    await YearEndService.reverse(second);
    expect(await bal('4900'), -800);
    expect(await bal('3400'), -5300);
    await expectLater(
      YearEndService.reverse(second),
      throwsA(isA<YearEndException>()),
    );
    await noDrift();

    // Close again with lock: books closed through the year end; the
    // closing can no longer be reversed.
    final third = await YearEndService.close(
      DateTime(2026, 12, 31),
      lockBooks: true,
    );
    expect(await helper.getBooksClosedThrough(), DateTime(2026, 12, 31));
    await expectLater(
      YearEndService.reverse(third),
      throwsA(isA<StateError>()),
    );
    expect((await YearEndService.list()).map((c) => c.id).toList(), [
      third,
      second,
      first,
    ]);
    await noDrift();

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
      permissions: {PermissionRegistry.journalManual},
    );
    await expectLater(
      YearEndService.preview(y2025),
      throwsA(isA<PermissionDeniedException>()),
    );
  });
}
