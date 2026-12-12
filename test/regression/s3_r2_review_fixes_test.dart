// S3-R2: review fixes (manual/equity/reconciliation/reports).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/business_reporting_service.dart';
import 'package:warqatek/services/accounting/bank_reconciliation_service.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/services/access/access_error.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/chart_of_accounts_service.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/accounting/ledger.dart';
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
    AuditService.instance.setTestingDeviceId('test-device-s3r2');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_r2');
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

  Future<Business> biz() async => (await helper.getFirstBusiness())!;

  test(
    'P1-1: manual reversal after a journal rebuild links the rebuilt '
    'entry (no dangling reverses_entry_id); rebuild keeps the link',
    () async {
      final id = await entry(DateTime(2026, 3, 1), '6200', '1110', 12);
      await JournalBackfillService.rebuildJournal(dbOverride: db);
      final rev = await ManualJournalService.reverse(id);
      Future<void> linked() async {
        final r = await db.rawQuery(
          "SELECT e.reverses_entry_id, o.source_id FROM journal_entries e "
          "LEFT JOIN journal_entries o ON o.id = e.reverses_entry_id "
          "WHERE e.source_type = 'manual' AND e.source_id = ?",
          [rev],
        );
        expect(r.single['reverses_entry_id'], isNotNull);
        expect(r.single['source_id'], id);
      }

      await linked();
      await JournalBackfillService.rebuildJournal(dbOverride: db);
      await linked();
      final m = await db.query(
        'manual_journal_entries',
        where: 'id = ?',
        whereArgs: [id],
      );
      final j = await db.query(
        'journal_entries',
        where: 'id = ?',
        whereArgs: [m.single['journal_entry_id']],
      );
      expect(j.single['source_id'], id);
      await JournalBackfillService.verifyParity(executor: db);
    },
  );

  test('P1-2: income statement includes user revenue/expense accounts; '
      'net profit = balance sheet retained earnings', () async {
    await ChartOfAccountsService.addAccount(
      code: '4200',
      nameAr: 'عمولات',
      nameEn: 'Commissions',
      type: AccountType.revenue,
    );
    await entry(DateTime(2026, 3, 1), '1110', '4200', 30);
    await entry(DateTime(2026, 3, 2), '6200', '1110', 12);
    final book = await LedgerService.load(forceDerived: true);
    final is_ = AccountingReports.incomeStatement(book.entries);
    expect(is_.otherIncome, 30);
    expect(is_.operatingExpenses, 12);
    expect(
      is_.netProfit,
      AccountingReports.balanceSheet(book.entries).retainedEarnings,
    );
  });

  test(
    'P1-3: a user account 3200/3400 created before is never taken over',
    () async {
      final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await o.execute(
        'CREATE TABLE accounts (code TEXT PRIMARY KEY, name_ar TEXT, '
        'name_en TEXT, type TEXT, normal_side TEXT, is_system INTEGER)',
      );
      await o.execute(
        'CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT)',
      );
      for (final c in ['3200', '3400']) {
        await o.insert('accounts', {
          'code': c,
          'name_ar': 'خاص',
          'name_en': 'Mine $c',
          'type': 'equity',
          'normal_side': 'credit',
          'is_system': 0,
        });
      }
      await o.rawUpdate('UPDATE accounts SET name_en = name_en');
      await DatabaseHelper.ensureChartOfAccounts(o);
      await o.execute("UPDATE accounts SET is_active = 0 WHERE code = '3400'");
      await DatabaseHelper.ensureChartOfAccounts(o);
      final rows = {for (final r in await o.query('accounts')) r['code']: r};
      expect(rows['3200']!['is_system'], 0);
      expect(rows['3200']!['name_en'], 'Mine 3200');
      expect(rows['3400']!['is_system'], 0);
      expect(rows['3400']!['is_active'], 0); // user's choice kept
      expect(rows['3300']!['is_system'], 1);
      final s = await o.query(
        'app_settings',
        where: "key = 'system_account_conflicts'",
      );
      expect(s.single['value'], '3200,3400');
      await o.close();
    },
  );

  test('P2: equity voucher cancel needs equity.record; edit refused with a '
      'coded error; daily closing shows drawings/contributions', () async {
    final dr = await DocumentService.createDocument(
      type: 'expense_voucher',
      business: await biz(),
      items: const [],
      paid: 40,
      paymentMethod: 'cash',
      equityKind: 'drawing',
    );
    await DocumentService.createDocument(
      type: 'payment_receipt',
      business: await biz(),
      items: const [],
      paid: 100,
      paymentMethod: 'cash',
      equityKind: 'contribution',
    );
    final now = DateTime.now();
    final dc = await BusinessReportingService.instance.getDailyClosingSummary(
      from: DateTime(now.year, now.month, now.day),
      to: DateTime(now.year, now.month, now.day, 23, 59, 59),
    );
    expect(dc.ownerDrawings, 40);
    expect(dc.ownerContributions, 100);
    expect(dc.expenseVouchers, 0);
    await expectLater(
      DocumentService.updateDocument(
        documentId: dr,
        type: 'expense_voucher',
        business: await biz(),
        items: const [],
        paid: 50,
        paymentMethod: 'cash',
      ),
      throwsA(
        isA<EquityDocumentException>().having(
          (e) => e.code,
          'code',
          EquityDocumentException.notEditable,
        ),
      ),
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
      permissions: {
        PermissionRegistry.vouchersCreate,
        PermissionRegistry.salesCancel,
        PermissionRegistry.purchasesCancel,
      },
    );
    await expectLater(
      DocumentService.cancelDocument(dr),
      throwsA(isA<PermissionDeniedException>()),
    );
    expect((await helper.getDocumentById(dr))!.status, 'issued');
  });

  test('P2: reconciliation nets manual entry + reversal; an item cancelled '
      'after a finalized reconciliation is offered again', () async {
    final e1 = await entry(DateTime(2026, 3, 1), '1110', '4900', 10);
    await ManualJournalService.reverse(e1);
    final rcp = await DocumentService.createDocument(
      type: 'payment_receipt',
      business: await biz(),
      items: const [],
      paid: 25,
      paymentMethod: 'cash',
      date: DateTime(2026, 3, 2),
    );
    final s1 = await BankReconciliationService.startSession(
      accountCode: '1110',
      statementDate: DateTime(2026, 3, 31),
      statementBalance: 25,
    );
    var v = await BankReconciliationService.load(s1);
    expect(v.transactions.map((t) => t.amountMinor).toList(), [2500]);
    await BankReconciliationService.setReconciled(
      s1,
      v.transactions.single,
      reconciled: true,
    );
    await BankReconciliationService.finalize(s1);

    await DocumentService.cancelDocument(rcp);
    final s2 = await BankReconciliationService.startSession(
      accountCode: '1110',
      statementDate: DateTime(2026, 4, 30),
      statementBalance: 0,
    );
    v = await BankReconciliationService.load(s2);
    expect(v.transactions.map((t) => t.amountMinor).toList(), [-2500]);
    await BankReconciliationService.setReconciled(
      s2,
      v.transactions.single,
      reconciled: true,
    );
    await BankReconciliationService.finalize(s2);
  });
}
