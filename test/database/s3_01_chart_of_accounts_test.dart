// S3-01: table-driven chart of accounts (v50, additive + idempotent).
import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/accounting/chart_of_accounts_service.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
import 'package:warqatek/services/backup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test(
    'v50 migration on a seeded v49 accounts table is additive and idempotent',
    () async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await DatabaseHelper.ensureChartOfAccounts(db); // no table: no-op
      await db.execute('''CREATE TABLE accounts (code TEXT PRIMARY KEY,
      name_ar TEXT NOT NULL, name_en TEXT NOT NULL, type TEXT NOT NULL,
      normal_side TEXT NOT NULL, is_system INTEGER NOT NULL DEFAULT 1)''');
      await db.insert('accounts', {
        'code': '1110',
        'name_ar': 'خزنة',
        'name_en': 'Till',
        'type': 'asset',
        'normal_side': 'debit',
        'is_system': 1,
      });
      await db.insert('accounts', {
        'code': '7001',
        'name_ar': 'م',
        'name_en': 'User',
        'type': 'expense',
        'normal_side': 'debit',
        'is_system': 0,
      });
      await DatabaseHelper.ensureChartOfAccounts(db);
      await DatabaseHelper.ensureChartOfAccounts(db);
      final cols = (await db.rawQuery(
        'PRAGMA table_info(accounts)',
      )).map((c) => c['name']).toSet();
      expect(cols.containsAll({'parent', 'is_active'}), isTrue);
      final rows = {
        for (final r in await db.query('accounts')) r['code'] as String: r,
      };
      for (final a in Accounts.all) {
        expect(rows[a.code], isNotNull, reason: a.code);
        expect(rows[a.code]!['is_system'], 1);
        expect(rows[a.code]!['is_active'], 1);
        expect(rows[a.code]!['type'], a.type.name, reason: a.code);
      }
      expect(
        rows['1110']!['name_en'],
        'Till',
        reason: 'names never overwritten',
      );
      expect(rows['7001']!['is_system'], 0);
      expect(rows['7001']!['is_active'], 1);
      expect(rows.length, Accounts.all.length + 1);
      await db.close();
    },
  );

  group('with app database', () {
    late Directory tempDir;
    final helper = DatabaseHelper.instance;

    setUpAll(() {
      databaseFactory = databaseFactoryFfi;
    });

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      await helper.closeDatabase();
      tempDir = Directory.systemTemp.createTempSync('s3_01');
      await databaseFactory.setDatabasesPath(tempDir.path);
      await helper.database;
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
      Accounts.setChart(const []);
    });

    tearDown(() async {
      Accounts.setChart(const []);
      await helper.closeDatabase();
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('fresh database: table matches the constants', () async {
      final rows = await ChartOfAccountsService.load();
      expect(
        rows.where((r) => r.isSystem).map((r) => r.code).toSet(),
        // S3-12: fixed-asset system rows live in the table only.
        {...Accounts.all.map((a) => a.code), '1500', '1590', '6300'},
      );
      for (final r in rows) {
        expect(r.type, Accounts.byCode(r.code).type);
        expect(r.isActive, isTrue);
      }
    });

    test('user account lines keep their own account (no 6100 fallback), '
        'names come from the table, trial balance lists them', () async {
      final raw = await helper.database;
      await raw.insert('accounts', {
        'code': '7001',
        'name_ar': 'مصروف خاص',
        'name_en': 'Special expense',
        'type': 'expense',
        'normal_side': 'debit',
        'is_system': 0,
      });
      final id = await raw.insert('journal_entries', {
        'entry_no': 'JE-S301',
        'effective_date': '2026-03-01',
        'posted_at': DateTime.now().toIso8601String(),
        'source_type': 'manual',
        'revision': 1,
        'origin': 'live',
      });
      await raw.insert('journal_lines', {
        'entry_id': id,
        'account_code': '7001',
        'debit_minor': 1500,
        'credit_minor': 0,
      });
      await raw.insert('journal_lines', {
        'entry_id': id,
        'account_code': '1110',
        'debit_minor': 0,
        'credit_minor': 1500,
      });
      final book = await LedgerService.load(forcePersisted: true);
      final tb = AccountingReports.trialBalance(book.entries);
      final user = tb.rows.where((r) => r.account.code == '7001').single;
      expect(user.account.type, AccountType.expense);
      expect(user.balance, 15.0);
      expect(
        tb.rows.where((r) => r.account.code == '6100'),
        isEmpty,
        reason: 'user account no longer folded into operating expenses',
      );
      expect(Accounts.chart.map((a) => a.code), contains('7001'));
      final en = AppLocalizations('en');
      final ar = AppLocalizations('ar');
      expect(en.accountName('7001'), 'Special expense');
      expect(ar.accountName('7001'), 'مصروف خاص');
      // System names unchanged (const l10n).
      expect(en.accountName('1110'), 'Cash on Hand');
      final inc = AccountingReports.incomeStatement(book.entries);
      // S3-R2 (P1-2): user expense accounts count in operating expenses.
      expect(inc.operatingExpenses, 15.0);
    });

    test('backup round-trip keeps user accounts and flags; old backup '
        'without the new columns restores with defaults', () async {
      final raw = await helper.database;
      await raw.insert('accounts', {
        'code': '7002',
        'name_ar': 'ب',
        'name_en': 'B',
        'type': 'asset',
        'normal_side': 'debit',
        'is_system': 0,
        'is_active': 0,
        'parent': '1100',
      });
      final jsonMap =
          jsonDecode(await BackupService.buildBackupJsonForTest())
              as Map<String, dynamic>;
      await raw.delete('accounts', where: 'code = ?', whereArgs: ['7002']);
      expect(
        await BackupService.restoreFromJsonMap(
          jsonMap,
          createSafetyBackup: false,
        ),
        isTrue,
      );
      final r = (await (await helper.database).query(
        'accounts',
        where: 'code = ?',
        whereArgs: ['7002'],
      )).single;
      expect(r['is_active'], 0);
      expect(r['parent'], '1100');

      // Old backup: strip new columns and a system row.
      final data = jsonMap['data'] as Map<String, dynamic>;
      data['accounts'] = [
        for (final a in (data['accounts'] as List).cast<Map>())
          if (a['code'] != '5900')
            {
              for (final e in a.entries)
                if (e.key != 'is_active' && e.key != 'parent') e.key: e.value,
            },
      ];
      expect(
        await BackupService.restoreFromJsonMap(
          jsonMap,
          createSafetyBackup: false,
        ),
        isTrue,
      );
      final rows = await (await helper.database).query('accounts');
      final codes = rows.map((r) => r['code']).toSet();
      expect(codes.containsAll(Accounts.all.map((a) => a.code)), isTrue);
      expect(
        rows.firstWhere((r) => r['code'] == '7002')['is_active'],
        1,
        reason: 'missing column -> default active',
      );
    });
  });
}
