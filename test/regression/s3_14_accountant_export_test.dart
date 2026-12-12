// S3-14: accountant export pack.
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
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/accountant_export_service.dart';
import 'package:warqatek/services/accounting/opening_balance_service.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/contact.dart';
import 'dart:convert';
import 'package:warqatek/services/accounting/manual_journal_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s314');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_14');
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

  test('pack: 8 CSV files, balanced journal and trial balance, contact '
      'names, customer balance; audited; needs export permission', () async {
    final c = await helper.insertContact(
      const Contact(name: 'Ali', type: 'customer'),
    );
    await OpeningBalanceService.post(
      date: DateTime(2026, 1, 1),
      receivables: {c: 70},
      money: {'1110': 30},
    );
    await ManualJournalService.post(
      date: DateTime(2026, 2, 1),
      memo: 'rent',
      lines: const [
        ManualLineInput('6200', debit: 12.5),
        ManualLineInput('1110', credit: 12.5),
      ],
    );
    // S3-R3 (P1-2): a VAT amount with thousands must stay a raw number.
    await ManualJournalService.post(
      date: DateTime(2026, 3, 1),
      memo: 'vat',
      lines: const [
        ManualLineInput('1110', debit: 1234.5),
        ManualLineInput('2120', credit: 1234.5),
      ],
    );
    final l10n = AppLocalizations('en');
    final files = await AccountantExportService.build(
      from: DateTime(2026, 1, 1),
      to: DateTime(2026, 12, 31),
      l10n: l10n,
    );
    expect(files.keys.toSet(), {
      'chart_of_accounts.csv',
      'journal.csv',
      'trial_balance.csv',
      'income_statement.csv',
      'balance_sheet.csv',
      'customer_balances.csv',
      'supplier_balances.csv',
      'vat_return.csv',
    });
    List<List<String>> rows(String f) => const LineSplitter()
        .convert(utf8.decode(files[f]!).replaceFirst('\uFEFF', ''))
        .skip(1)
        .map((l) => l.split(','))
        .toList();
    final j = rows('journal.csv');
    double sum(int col) => j.fold(0, (s, r) => s + double.parse(r[col]));
    expect(sum(6), sum(7));
    expect(sum(6), 70 + 30 + 12.5 + 1234.5);
    expect(j.any((r) => r.last == 'Ali'), isTrue);
    final tb = rows('trial_balance.csv');
    expect(
      tb.fold<double>(0, (s, r) => s + double.parse(r[2])),
      tb.fold<double>(0, (s, r) => s + double.parse(r[3])),
    );
    expect(rows('customer_balances.csv').single, ['Ali', '70.0']);
    final vat = rows('vat_return.csv');
    expect(vat.every((r) => r.length == 2), isTrue, reason: '$vat');
    for (final r in vat) {
      expect(double.tryParse(r[1]), isNotNull, reason: '$r');
    }
    expect(vat.map((r) => double.parse(r[1])), contains(1234.5));
    expect(rows('chart_of_accounts.csv').map((r) => r.first), contains('6200'));
    expect(
      await db.query('audit_log', where: "action = 'accountant_export'"),
      hasLength(1),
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
    await expectLater(
      AccountantExportService.build(
        from: DateTime(2026, 1, 1),
        to: DateTime(2026, 12, 31),
        l10n: l10n,
      ),
      throwsA(isA<PermissionDeniedException>()),
    );
  });
}
