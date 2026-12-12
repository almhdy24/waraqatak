// S3-12: fixed assets & straight-line depreciation.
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
import 'package:warqatek/services/access/access_error.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/chart_of_accounts_service.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/access/access_seeder.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/cash_flow_service.dart';
import 'package:warqatek/services/accounting/fixed_asset_service.dart';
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
    AuditService.instance.setTestingDeviceId('test-device-s312');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_12');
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

  Future<void> parity() => JournalBackfillService.verifyParity(executor: db);

  test('schedule sums exactly; v59 tables + accounts on an old DB keep a '
      'user row; template permission', () async {
    expect(FixedAssetService.schedule(1000, 0, 3), [333, 333, 334]);
    expect(
      FixedAssetService.schedule(1000, 100, 7).fold(0, (s, v) => s + v),
      900,
    );
    final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await o.execute(
      'CREATE TABLE accounts (code TEXT PRIMARY KEY, name_ar TEXT, '
      'name_en TEXT, type TEXT, normal_side TEXT, is_system INTEGER, '
      'is_active INTEGER NOT NULL DEFAULT 1)',
    );
    await o.insert('accounts', {
      'code': '1500',
      'name_ar': 'x',
      'name_en': 'Mine',
      'type': 'asset',
      'normal_side': 'debit',
      'is_system': 0,
    });
    await DatabaseHelper.ensureFixedAssets(o);
    await DatabaseHelper.ensureFixedAssets(o);
    final rows = {for (final r in await o.query('accounts')) r['code']: r};
    expect(rows['1500']!['is_system'], 0);
    expect(rows['1500']!['name_en'], 'Mine');
    expect(rows['1590']!['is_system'], 1);
    expect(rows['6300']!['type'], 'expense');
    expect(await o.query('fixed_assets'), isEmpty);
    await o.close();
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateAccountant,
      ),
      contains(PermissionRegistry.assetsManage),
    );
  });

  test('register, monthly depreciation (idempotent, closed month caught up '
      'on first open day), disposal gain, void; parity incl. rebuild; '
      'register entries not reversible from the manual journal', () async {
    final id = await FixedAssetService.register(
      name: 'Laptop',
      acquisitionDate: DateTime(2026, 1, 15),
      cost: 1200,
      usefulLifeMonths: 12,
      fundingAccount: '1110',
    );
    expect(await bal('1500'), 120000);
    expect(await bal('1110'), -120000);
    var r = await FixedAssetService.depreciate(through: DateTime(2026, 3, 31));
    expect((r.entries, r.totalMinor), (3, 30000));
    r = await FixedAssetService.depreciate(through: DateTime(2026, 3, 31));
    expect(r.entries, 0);
    expect(await bal('6300'), 30000);
    expect(await bal('1590'), -30000);

    await helper.setBooksClosedThrough(DateTime(2026, 4, 30));
    r = await FixedAssetService.depreciate(through: DateTime(2026, 5, 31));
    expect(r.entries, 2);
    final dates = await db.rawQuery(
      'SELECT entry_date FROM fixed_asset_depreciation ORDER BY id',
    );
    expect(dates[3]['entry_date'], startsWith('2026-05-01'));
    await helper.setBooksClosedThrough(null);
    await parity();

    await FixedAssetService.dispose(
      id,
      date: DateTime(2026, 6, 15),
      proceeds: 1000,
      proceedsAccount: '1110',
    );
    expect(await bal('1500'), 0);
    expect(await bal('1590'), 0);
    expect(await bal('4900'), -30000); // gain 1000 + 500 - 1200
    final asset = (await FixedAssetService.list()).single;
    expect(asset.status, FixedAssetService.statusDisposed);
    await expectLater(
      FixedAssetService.depreciate(
        through: DateTime(2026, 12, 31),
        assetId: id,
      ),
      throwsA(isA<FixedAssetException>()),
    );

    final id2 = await FixedAssetService.register(
      name: 'Desk',
      acquisitionDate: DateTime(2026, 7, 1),
      cost: 300,
      salvage: 30,
      usefulLifeMonths: 24,
      fundingAccount: '1110',
    );
    final purchase =
        (await db.query(
              'fixed_assets',
              where: 'id = ?',
              whereArgs: [id2],
            )).single['purchase_manual_id']
            as int;
    await expectLater(
      ManualJournalService.reverse(purchase),
      throwsA(
        isA<ManualJournalException>().having(
          (e) => e.code,
          'code',
          ManualJournalException.assetEntry,
        ),
      ),
    );
    await FixedAssetService.voidAsset(id2);
    expect(await bal('1500'), 0);
    await parity();
    await JournalBackfillService.rebuildJournal(dbOverride: db);
    await parity();
    expect(await bal('6300'), 50000);

    // Cash flow: the purchase is investing, depreciation is non-cash.
    final cf = await CashFlowService.load(
      from: DateTime(2026, 1, 1),
      to: DateTime(2026, 12, 31),
    );
    expect(cf.investingMinor, -120000 + 100000);
    expect(cf.isReconciled, isTrue);
  });

  test('validation and permission', () async {
    Future<int> reg({double cost = 100, String acc = '1110', int life = 12}) =>
        FixedAssetService.register(
          name: 'x',
          acquisitionDate: DateTime(2026, 1, 1),
          cost: cost,
          usefulLifeMonths: life,
          fundingAccount: acc,
        );
    await expectLater(reg(cost: 0), throwsA(isA<FixedAssetException>()));
    await expectLater(reg(life: 0), throwsA(isA<FixedAssetException>()));
    await expectLater(reg(acc: '1130'), throwsA(isA<FixedAssetException>()));
    await expectLater(reg(acc: '4100'), throwsA(isA<FixedAssetException>()));
    expect(await db.query('fixed_assets'), isEmpty);
    expect(await db.query('journal_entries'), isEmpty);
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
    await expectLater(reg(), throwsA(isA<PermissionDeniedException>()));
  });
}
