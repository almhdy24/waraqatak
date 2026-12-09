// S3-02: chart of accounts management (user accounts, accounts.manage).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/access/access_error.dart';
import 'package:warqatek/services/access/access_seeder.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/screen_access_policy.dart';
import 'package:warqatek/screens/chart_of_accounts_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/chart_of_accounts_service.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/utils/error_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s302');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_02');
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

  Matcher coa(String c) =>
      throwsA(isA<ChartOfAccountsException>().having((e) => e.code, 'code', c));

  Future<List<String>> audits(String action) async => [
    for (final r in await db.query(
      'audit_log',
      where: 'action = ?',
      whereArgs: [action],
    ))
      r['details'] as String,
  ];

  test('add / rename / deactivate / delete user accounts with validation '
      'and audit', () async {
    await ChartOfAccountsService.addAccount(
      code: '1125',
      nameAr: 'بنكك',
      nameEn: 'Bankak',
      type: AccountType.asset,
    );
    final row = (await db.query(
      'accounts',
      where: 'code = ?',
      whereArgs: ['1125'],
    )).single;
    expect(row['is_system'], 0);
    expect(row['is_active'], 1);
    expect(row['normal_side'], 'debit');
    expect(Accounts.tryByCode('1125')?.type, AccountType.asset);
    expect(await audits('account_created'), [contains('code=1125')]);

    // Validation.
    final svc = ChartOfAccountsService.addAccount;
    await expectLater(
      svc(code: '12a5', nameAr: 'x', nameEn: 'x', type: AccountType.asset),
      coa(ChartOfAccountsException.invalidCode),
    );
    await expectLater(
      svc(code: '4500', nameAr: 'x', nameEn: 'x', type: AccountType.asset),
      coa(ChartOfAccountsException.codeOutOfRange),
    );
    await expectLater(
      svc(code: '1125', nameAr: 'x', nameEn: 'x', type: AccountType.asset),
      coa(ChartOfAccountsException.duplicateCode),
    );
    await expectLater(
      svc(code: '1110', nameAr: 'x', nameEn: 'x', type: AccountType.asset),
      coa(ChartOfAccountsException.duplicateCode),
    );
    await expectLater(
      svc(code: '1126', nameAr: ' ', nameEn: '', type: AccountType.asset),
      coa(ChartOfAccountsException.nameRequired),
    );
    await expectLater(
      svc(
        code: '1127',
        nameAr: 'x',
        nameEn: 'x',
        type: AccountType.asset,
        parent: '4100',
      ),
      coa(ChartOfAccountsException.invalidParent),
    );

    // System accounts: no rename / deactivate / delete.
    await expectLater(
      ChartOfAccountsService.renameAccount('1110', nameAr: 'a', nameEn: 'b'),
      coa(ChartOfAccountsException.systemAccount),
    );
    await expectLater(
      ChartOfAccountsService.setAccountActive('1120', active: false),
      coa(ChartOfAccountsException.systemAccount),
    );
    await expectLater(
      ChartOfAccountsService.deleteAccount('6100'),
      coa(ChartOfAccountsException.systemAccount),
    );

    await ChartOfAccountsService.renameAccount(
      '1125',
      nameAr: 'محفظة بنكك',
      nameEn: 'Bankak wallet',
    );
    expect(AppLocalizations('en').accountName('1125'), 'Bankak wallet');
    expect(await audits('account_renamed'), [contains('Bankak wallet')]);

    // An account with journal lines can only be deactivated.
    final id = await db.insert('journal_entries', {
      'entry_no': 'JE-S302',
      'effective_date': '2026-03-01',
      'posted_at': DateTime.now().toIso8601String(),
      'source_type': 'manual',
      'revision': 1,
      'origin': 'live',
    });
    await db.insert('journal_lines', {
      'entry_id': id,
      'account_code': '1125',
      'debit_minor': 100,
      'credit_minor': 0,
    });
    await db.insert('journal_lines', {
      'entry_id': id,
      'account_code': '3100',
      'debit_minor': 0,
      'credit_minor': 100,
    });
    await expectLater(
      ChartOfAccountsService.deleteAccount('1125'),
      coa(ChartOfAccountsException.hasJournalLines),
    );
    await ChartOfAccountsService.setAccountActive('1125', active: false);
    expect(Accounts.chartRow('1125')!.isActive, isFalse);
    expect(await audits('account_active_changed'), [contains('active=false')]);

    // Unused user account can be deleted; children block deletion.
    await svc(
      code: '6200',
      nameAr: 'ن',
      nameEn: 'Fuel',
      type: AccountType.expense,
    );
    await svc(
      code: '6201',
      nameAr: 'ن2',
      nameEn: 'Fuel car',
      type: AccountType.expense,
      parent: '6200',
    );
    await expectLater(
      ChartOfAccountsService.deleteAccount('6200'),
      coa(ChartOfAccountsException.inUse),
    );
    await ChartOfAccountsService.deleteAccount('6201');
    await ChartOfAccountsService.deleteAccount('6200');
    expect(await db.query('accounts', where: "code LIKE '62%'"), isEmpty);
    expect(await audits('account_deleted'), hasLength(2));
    expect(
      ErrorUtils.getFriendlyErrorMessage(
        const ChartOfAccountsException(ChartOfAccountsException.inUse),
        l10n: AppLocalizations('en'),
      ),
      contains('in use'),
    );
  });

  test('accounts.manage enforced in the service; screen registered; '
      'least-privilege grant migration', () async {
    AppUser user(String id) => AppUser(
      id: id,
      workspaceId: AccessDao.defaultWorkspaceId,
      username: id,
      displayName: id,
      roleId: 'r',
      isOwner: false,
      isActive: true,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    SessionManager.instance.setSessionForTesting(
      user('a'),
      permissions: {PermissionRegistry.reportsViewFinancials},
    );
    await expectLater(
      ChartOfAccountsService.addAccount(
        code: '1131',
        nameAr: 'x',
        nameEn: 'x',
        type: AccountType.asset,
      ),
      throwsA(isA<PermissionDeniedException>()),
    );
    expect(await db.query('accounts', where: "code = '1131'"), isEmpty);
    SessionManager.instance.resetForTesting();

    expect(ScreenAccessPolicy.manifest[ChartOfAccountsScreen], isNotNull);
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateSalesperson,
      ),
      isNot(contains(PermissionRegistry.accountsManage)),
    );
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateAccountant,
      ),
      contains(PermissionRegistry.accountsManage),
    );

    final dir = Directory.systemTemp.createTempSync('s3_02_mig');
    final old = await databaseFactoryFfi.openDatabase('${dir.path}/o.db');
    await old.execute(
      'CREATE TABLE role_permissions (role_id TEXT, permission_key TEXT, '
      'PRIMARY KEY (role_id, permission_key))',
    );
    await old.execute(
      'CREATE TABLE user_permission_overrides (user_id TEXT, '
      'permission_key TEXT, effect TEXT, PRIMARY KEY (user_id, permission_key))',
    );
    await old.insert('role_permissions', {
      'role_id': 'acc',
      'permission_key': PermissionRegistry.accountingPeriodLock,
    });
    await old.insert('role_permissions', {
      'role_id': 'sp',
      'permission_key': PermissionRegistry.reportsViewFinancials,
    });
    await old.insert('user_permission_overrides', {
      'user_id': 'u1',
      'permission_key': PermissionRegistry.accountingPeriodLock,
      'effect': 'deny',
    });
    for (var i = 0; i < 2; i++) {
      await helper.upgradeTablesForTest(old, 50, 51);
    }
    expect(
      (await old.query(
        'role_permissions',
        where: 'permission_key = ?',
        whereArgs: [PermissionRegistry.accountsManage],
      )).map((r) => r['role_id']),
      ['acc'],
    );
    expect(
      (await old.query(
        'user_permission_overrides',
        where: 'permission_key = ?',
        whereArgs: [PermissionRegistry.accountsManage],
      )).single['effect'],
      'deny',
    );
    await old.close();
    dir.deleteSync(recursive: true);
  });
}
