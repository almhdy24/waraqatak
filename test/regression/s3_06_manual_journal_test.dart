// S3-06: manual journal entries (append-only, period lock, parity).
import 'dart:convert';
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
import 'package:warqatek/services/accounting/journal_writer.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
import 'package:warqatek/services/accounting/manual_journal_service.dart';
import 'package:warqatek/services/backup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s306');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_06');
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

  Future<double> derived(String code) async {
    final book = await LedgerService.load(forceDerived: true);
    final tb = AccountingReports.trialBalance(book.entries);
    return tb.rows
            .where((r) => r.account.code == code)
            .map((r) => r.debit - r.credit)
            .firstOrNull ??
        0;
  }

  Matcher mj(String c) =>
      throwsA(isA<ManualJournalException>().having((e) => e.code, 'code', c));

  final d = DateTime(2026, 3, 10);
  List<ManualLineInput> rent(double v) => [
    ManualLineInput('6200', debit: v),
    ManualLineInput('1110', credit: v),
  ];

  test('v55 migration on a seeded old DB is additive and idempotent', () async {
    final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await o.execute('CREATE TABLE accounts (code TEXT PRIMARY KEY)');
    await DatabaseHelper.ensureManualJournal(o);
    await DatabaseHelper.ensureManualJournal(o);
    expect(await o.query('manual_journal_entries'), isEmpty);
    expect(await o.query('manual_journal_lines'), isEmpty);
    expect(
      await ManualJournalService.loadEntries(o, decimalDigits: 2),
      isEmpty,
    );
    await o.close();
  });

  test('post: balanced, user account, journal + derived identical, parity, '
      'repair sees nothing, rebuild keeps it, audited', () async {
    final id = await ManualJournalService.post(
      date: d,
      memo: 'March rent',
      lines: rent(123.45),
    );
    final je = await db.query(
      'journal_entries',
      where: "source_type = 'manual' AND source_id = ?",
      whereArgs: [id],
    );
    expect(je, hasLength(1));
    expect(je.single['memo'], 'March rent');
    expect(await bal('6200'), 12345);
    expect(await bal('1110'), -12345);
    expect(await derived('6200'), closeTo(123.45, 1e-9));
    await JournalBackfillService.verifyParity(executor: db);
    final report = await JournalRepairService.dryRun(db);
    expect(report.diffs, isEmpty);
    expect(
      (await db.query(
        'audit_log',
        where: 'action = ?',
        whereArgs: ['manual_journal_posted'],
      )).single['details'],
      contains('6200:12345/0'),
    );

    // A full journal rebuild re-creates the manual entry from its table.
    await JournalBackfillService.rebuildJournal(dbOverride: db);
    expect(await bal('6200'), 12345);
    expect(
      await db.query('journal_entries', where: "source_type = 'manual'"),
      hasLength(1),
    );
    // Persisted book shows it as a manual entry.
    final book = await LedgerService.load(forcePersisted: true);
    expect(
      book.entries.where((e) => e.source == EntrySource.manual),
      hasLength(1),
    );
  });

  test(
    'validation: memo, lines, balance, accounts, control accounts',
    () async {
      await expectLater(
        ManualJournalService.post(date: d, memo: ' ', lines: rent(1)),
        mj(ManualJournalException.memoRequired),
      );
      await expectLater(
        ManualJournalService.post(
          date: d,
          memo: 'm',
          lines: [const ManualLineInput('6200', debit: 1)],
        ),
        mj(ManualJournalException.tooFewLines),
      );
      await expectLater(
        ManualJournalService.post(
          date: d,
          memo: 'm',
          lines: const [
            ManualLineInput('6200', debit: 1),
            ManualLineInput('1110', credit: 1.01),
          ],
        ),
        mj(ManualJournalException.unbalanced),
      );
      await expectLater(
        ManualJournalService.post(
          date: d,
          memo: 'm',
          lines: const [
            ManualLineInput('6200', debit: 1, credit: 1),
            ManualLineInput('1110', credit: 1),
          ],
        ),
        mj(ManualJournalException.invalidLine),
      );
      await expectLater(
        ManualJournalService.post(
          date: d,
          memo: 'm',
          lines: const [
            ManualLineInput('6200', debit: double.nan),
            ManualLineInput('1110', credit: 1),
          ],
        ),
        mj(ManualJournalException.invalidLine),
      );
      await expectLater(
        ManualJournalService.post(
          date: d,
          memo: 'm',
          lines: const [
            ManualLineInput('1130', debit: 1),
            ManualLineInput('1110', credit: 1),
          ],
        ),
        mj(ManualJournalException.controlAccount),
      );
      await expectLater(
        ManualJournalService.post(
          date: d,
          memo: 'm',
          lines: const [
            ManualLineInput('9999', debit: 1),
            ManualLineInput('1110', credit: 1),
          ],
        ),
        mj(ManualJournalException.invalidAccount),
      );
      await ChartOfAccountsService.setAccountActive('6200', active: false);
      await expectLater(
        ManualJournalService.post(date: d, memo: 'm', lines: rent(1)),
        mj(ManualJournalException.invalidAccount),
      );
      expect(await db.query('manual_journal_entries'), isEmpty);
      expect(await db.query('journal_entries'), isEmpty);
    },
  );

  test('reverse: append-only, original date, once, period lock', () async {
    final id = await ManualJournalService.post(
      date: d,
      memo: 'wrong',
      lines: rent(50),
    );
    final rid = await ManualJournalService.reverse(id);
    expect(await bal('6200'), 0);
    expect(await derived('6200'), 0);
    final rev = (await db.query(
      'journal_entries',
      where: "source_type = 'manual' AND source_id = ?",
      whereArgs: [rid],
    )).single;
    final orig = (await db.query(
      'journal_entries',
      where: "source_type = 'manual' AND source_id = ?",
      whereArgs: [id],
    )).single;
    expect(rev['reverses_entry_id'], orig['id']);
    expect(rev['effective_date'], orig['effective_date']);
    await expectLater(
      ManualJournalService.reverse(id),
      mj(ManualJournalException.alreadyReversed),
    );
    await expectLater(
      ManualJournalService.reverse(rid),
      mj(ManualJournalException.isReversal),
    );
    await JournalBackfillService.verifyParity(executor: db);

    final id2 = await ManualJournalService.post(
      date: d,
      memo: 'ok',
      lines: rent(10),
    );
    await helper.setBooksClosedThrough(DateTime(2026, 3, 31));
    final before = (await db.query('journal_entries')).length;
    await expectLater(
      ManualJournalService.post(date: d, memo: 'late', lines: rent(5)),
      throwsA(isA<PeriodClosedException>()),
    );
    await expectLater(
      ManualJournalService.reverse(id2),
      throwsA(isA<PeriodClosedException>()),
    );
    expect((await db.query('journal_entries')).length, before);
    expect(await db.query('manual_journal_entries'), hasLength(3));
    await ManualJournalService.post(
      date: DateTime(2026, 4, 2),
      memo: 'april',
      lines: rent(5),
    );
    await JournalBackfillService.verifyParity(executor: db);
  });

  test('permission: owner/accountant template only; denied otherwise; '
      'backup round-trip keeps manual entries', () async {
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateAccountant,
      ),
      contains(PermissionRegistry.journalManual),
    );
    expect(
      AccessSeeder.getPermissionsForTemplate(AccessSeeder.roleTemplateManager),
      isNot(contains(PermissionRegistry.journalManual)),
    );
    await ManualJournalService.post(date: d, memo: 'r', lines: rent(7));
    final jsonMap =
        jsonDecode(await BackupService.buildBackupJsonForTest())
            as Map<String, dynamic>;
    // An older backup without journal tables: backfill rebuilds the
    // manual entry from its table.
    final data = jsonMap['data'] as Map<String, dynamic>
      ..remove('journal_entries')
      ..remove('journal_lines');
    data['app_settings'] = [
      for (final r in (data['app_settings'] as List).cast<Map>())
        if (r['key'] != JournalBackfillService.settingKeyBackfilledAt) r,
    ];
    expect(
      await BackupService.restoreFromJsonMap(
        jsonMap,
        createSafetyBackup: false,
      ),
      isTrue,
    );
    db = await helper.database;
    expect(await db.query('manual_journal_entries'), hasLength(1));
    expect(await bal('6200'), 700);
    await JournalBackfillService.verifyParity(executor: db);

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
      permissions: {PermissionRegistry.accountingPeriodLock},
    );
    await expectLater(
      ManualJournalService.post(date: d, memo: 'x', lines: rent(1)),
      throwsA(isA<PermissionDeniedException>()),
    );
  });
}
