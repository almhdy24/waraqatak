// S3-08: opening-balances wizard (AR/AP documents + money manual entry).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/services/access/access_error.dart';
import 'package:warqatek/services/access/access_seeder.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/accounting/journal_writer.dart'
    show PeriodClosedException;
import 'package:warqatek/services/accounting/journal_repair_service.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
import 'package:warqatek/services/accounting/opening_balance_service.dart';
import 'package:warqatek/services/business_reporting_service.dart';
import 'package:warqatek/services/customer_statement_service.dart';
import 'package:warqatek/services/document_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s308');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_08');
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

  test(
    'v57 schema on a seeded old DB: manual_journal_entries.kind added, '
    'idempotent; accountant template has the permission, manager not',
    () async {
      final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await o.execute(
        'CREATE TABLE manual_journal_entries (id INTEGER PRIMARY KEY '
        'AUTOINCREMENT, entry_date TEXT NOT NULL, memo TEXT NOT NULL, '
        'reverses_manual_id INTEGER, journal_entry_id INTEGER, '
        'created_at TEXT NOT NULL, created_by TEXT)',
      );
      await o.insert('manual_journal_entries', {
        'entry_date': '2026-01-01T00:00:00.000',
        'memo': 'old',
        'created_at': 'x',
      });
      await DatabaseHelper.ensureManualJournal(o);
      await DatabaseHelper.ensureManualJournal(o);
      final cols = await o.rawQuery(
        'PRAGMA table_info(manual_journal_entries)',
      );
      expect(cols.where((c) => c['name'] == 'kind'), hasLength(1));
      expect((await o.query('manual_journal_entries')).single['memo'], 'old');
      await o.close();
      expect(
        AccessSeeder.getPermissionsForTemplate(
          AccessSeeder.roleTemplateAccountant,
        ),
        contains(PermissionRegistry.accountsOpeningBalances),
      );
      expect(
        AccessSeeder.getPermissionsForTemplate(
          AccessSeeder.roleTemplateManager,
        ),
        isNot(contains(PermissionRegistry.accountsOpeningBalances)),
      );
    },
  );

  test('wizard posts AR/AP documents + one money entry against 3100; '
      'balances, statement, aging see them; sales totals do not; parity; '
      'payments settle them; audit', () async {
    final a = await helper.insertContact(
      const Contact(name: 'A', type: 'customer'),
    );
    final b = await helper.insertContact(
      const Contact(name: 'B', type: 'customer'),
    );
    final s = await helper.insertContact(
      const Contact(name: 'S', type: 'supplier'),
    );
    final day = DateTime(2026, 1, 1);
    final r = await OpeningBalanceService.post(
      date: day,
      receivables: {a: 100, b: 50},
      payables: {s: 30},
      money: {'1110': 200, '1120': -20},
    );
    expect(r.documentIds, hasLength(3));
    expect(r.manualEntryId, isNotNull);
    expect(await bal('1130'), 15000);
    expect(await bal('2110'), -3000);
    expect(await bal('1110'), 20000);
    expect(await bal('1120'), -2000);
    expect(await bal('3100'), -(15000 - 3000 + 18000));
    expect(await bal('4100'), 0);
    expect(await bal('6100'), 0);
    await noDrift();

    final docA = (await helper.getDocumentById(r.documentIds.first))!;
    expect(docA.type, 'invoice');
    expect(docA.equityKind, 'opening');
    expect(docA.documentNumber, startsWith('OB-C-'));
    expect(docA.remaining, 100);

    // Contact balances / aging / statement include them.
    final balances = await helper.getContactBalances(
      'customer',
      'invoice',
      currencyCode: 'SDG',
    );
    final byId = {for (final x in balances) x['contact_id']: x};
    expect((byId[a]!['outstanding'] as num).toDouble(), 100);
    final aging = await BusinessReportingService.instance.getAgingReport(
      documentType: 'invoice',
      asOf: DateTime(2026, 3, 1),
    );
    expect(aging.overall.total, 150);
    final st = await CustomerStatementService.getStatementForContact(
      contactId: a,
      from: DateTime(2025, 1, 1),
      to: DateTime(2026, 12, 31),
    );
    expect(st.closingBalance, 100);

    // Sales/purchase totals leave them out (not trade).
    final summary = await helper.getPeriodSummary(
      from: DateTime(2025, 1, 1),
      to: DateTime(2026, 12, 31),
      currencyCode: 'SDG',
    );
    expect((summary['sales'] as num).toDouble(), 0);
    expect((summary['purchases'] as num).toDouble(), 0);
    final book = await LedgerService.load(forceDerived: true);
    expect(AccountingReports.incomeStatement(book.entries).salesRevenue, 0);
    expect(AccountingReports.balanceSheet(book.entries).isBalanced, isTrue);

    // A customer payment settles the opening balance (FIFO).
    await DocumentService.recordFifoPayment(
      contactId: a,
      isCustomer: true,
      amount: 40,
      paymentMethod: 'cash',
    );
    expect((await helper.getDocumentById(docA.id!))!.remaining, 60);
    expect(await bal('1130'), 11000);
    await noDrift();

    final audit = await db.query(
      'audit_log',
      where: 'action = ?',
      whereArgs: ['opening_balances_posted'],
    );
    expect(audit, hasLength(1));
    expect(
      audit.single['details'] as String,
      contains('receivables_minor=15000'),
    );

    // Edit refused (append-only), cancel = reversal, then re-post allowed.
    await expectLater(
      DocumentService.updateDocument(
        documentId: r.documentIds[1],
        type: 'invoice',
        business: (await helper.getFirstBusiness())!,
        items: const [],
      ),
      throwsA(anything),
    );
    await DocumentService.cancelDocument(r.documentIds[1]);
    expect(await bal('1130'), 6000);
    await OpeningBalanceService.post(date: day, receivables: {b: 55});
    expect(await bal('1130'), 11500);
    await noDrift();
  });

  test(
    'idempotent per party/account, atomic, period lock, permission',
    () async {
      final a = await helper.insertContact(
        const Contact(name: 'A', type: 'customer'),
      );
      final c = await helper.insertContact(
        const Contact(name: 'C', type: 'customer'),
      );
      final s = await helper.insertContact(
        const Contact(name: 'S', type: 'supplier'),
      );
      final day = DateTime(2026, 1, 1);
      await OpeningBalanceService.post(
        date: day,
        receivables: {a: 10},
        money: {'1110': 5},
      );
      final journalCount = (await db.query('journal_entries')).length;
      final docCount = (await db.query('documents')).length;

      Future<void> refused(Future<Object?> f, Matcher m) async {
        await expectLater(f, throwsA(m));
        expect((await db.query('journal_entries')).length, journalCount);
        expect((await db.query('documents')).length, docCount);
      }

      final dup = isA<OpeningBalanceException>().having(
        (e) => e.code,
        'code',
        OpeningBalanceException.alreadyHasOpening,
      );
      // C is valid but A is a duplicate: nothing is written.
      await refused(
        OpeningBalanceService.post(date: day, receivables: {c: 7, a: 3}),
        dup,
      );
      await refused(
        OpeningBalanceService.post(
          date: day,
          receivables: {c: 7},
          money: {'1110': 1},
        ),
        dup,
      );
      // Wrong side / control account / nothing.
      await refused(
        OpeningBalanceService.post(date: day, payables: {c: 7}),
        isA<OpeningBalanceException>(),
      );
      await refused(
        OpeningBalanceService.post(date: day, money: {'1130': 7}),
        isA<OpeningBalanceException>(),
      );
      await refused(
        OpeningBalanceService.post(date: day),
        isA<OpeningBalanceException>(),
      );

      await helper.setBooksClosedThrough(DateTime(2026, 1, 31));
      await refused(
        OpeningBalanceService.post(date: day, payables: {s: 9}),
        isA<StateError>(),
      );
      await helper.setBooksClosedThrough(null);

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
          PermissionRegistry.salesCreate,
          PermissionRegistry.purchasesCreate,
        },
      );
      await refused(
        OpeningBalanceService.post(date: day, payables: {s: 9}),
        isA<PermissionDeniedException>(),
      );
    },
  );
}
