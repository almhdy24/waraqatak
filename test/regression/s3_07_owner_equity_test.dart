// S3-07: owner drawings (3200) and capital contributions (3300).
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
import 'package:warqatek/models/document.dart';
import 'package:warqatek/services/access/access_error.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/accounting/journal_repair_service.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
import 'package:warqatek/services/document_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;
  late Business business;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s307');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_07');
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
    business = (await helper.getFirstBusiness())!;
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

  Future<int> voucher(
    String type,
    double amount, {
    String? kind,
    String method = 'cash',
    Contact? contact,
  }) => DocumentService.createDocument(
    type: type,
    business: business,
    contact: contact,
    items: const [],
    paid: amount,
    paymentMethod: method,
    equityKind: kind,
  );

  test('v56 migration on a seeded old DB: system 3200/3300 (existing user '
      'row kept, made system), equity_kind column, idempotent', () async {
    final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await o.execute(
      'CREATE TABLE accounts (code TEXT PRIMARY KEY, name_ar TEXT, '
      'name_en TEXT, type TEXT, normal_side TEXT, is_system INTEGER)',
    );
    await o.insert('accounts', {
      'code': '3200',
      'name_ar': 'خاص',
      'name_en': 'Mine',
      'type': 'equity',
      'normal_side': 'credit',
      'is_system': 0,
    });
    await o.execute(
      'CREATE TABLE documents (id INTEGER PRIMARY KEY, type TEXT)',
    );
    for (var i = 0; i < 2; i++) {
      await DatabaseHelper.ensureChartOfAccounts(o);
      await DatabaseHelper.ensureEquityKindColumn(o);
    }
    final rows = {for (final r in await o.query('accounts')) r['code']: r};
    // S3-R2: a user's own 3200 is never taken over (kept as user account).
    expect(rows['3200']!['is_system'], 0);
    expect(rows['3200']!['name_en'], 'Mine');
    expect(rows['3300']!['is_system'], 1);
    final cols = await o.rawQuery('PRAGMA table_info(documents)');
    expect(cols.where((c) => c['name'] == 'equity_kind'), hasLength(1));
    await o.close();
  });

  test('drawing / contribution post to equity (journal = derived), not '
      'expense/income; cancel reverses; edit refused; balance sheet', () async {
    final dr = await voucher('expense_voucher', 40, kind: 'drawing');
    final cn = await voucher(
      'payment_receipt',
      100,
      kind: 'contribution',
      method: 'bankak',
    );
    await voucher('expense_voucher', 7); // a real expense
    expect(await bal('3200'), 4000);
    expect(await bal('3300'), -10000);
    expect(await bal('6100'), 700);
    expect(await bal('4900'), 0);
    expect(await bal('1110'), -4700);
    expect(await bal('1120'), 10000);
    await JournalBackfillService.verifyParity(executor: db);
    expect(
      (await JournalRepairService.dryRun(db)).diffs.where((d) => !d.costOnly),
      isEmpty,
    );

    final book = await LedgerService.load(forceDerived: true);
    final is_ = AccountingReports.incomeStatement(book.entries);
    expect(is_.operatingExpenses, 7);
    expect(is_.otherIncome, 0);
    final bs = AccountingReports.balanceSheet(book.entries);
    expect(bs.equity[Accounts.ownerDrawings], -40);
    expect(bs.equity[Accounts.ownerContributions], 100);
    expect(bs.isBalanced, isTrue);
    final mv = AccountingReports.equityMovements(book.entries);
    expect((mv.contributions, mv.drawings), (100.0, 40.0));

    // Expense category report excludes drawings.
    final cats = await helper.getExpenseTotalsByCategory();
    final total = cats.fold<double>(
      0,
      (s, r) => s + ((r['total'] as num?)?.toDouble() ?? 0),
    );
    expect(total, 7);

    final d = (await helper.getDocumentById(dr))!;
    expect(d.equityKind, 'drawing');
    await expectLater(
      DocumentService.updateDocument(
        documentId: dr,
        type: 'expense_voucher',
        business: business,
        contact: null,
        items: const [],
        discount: 0,
        paid: 50,
        paymentMethod: 'cash',
      ),
      throwsA(isA<StateError>()),
    );
    await DocumentService.cancelDocument(cn);
    expect(await bal('3300'), 0);
    expect(await bal('1120'), 0);
    await JournalBackfillService.verifyParity(executor: db);
  });

  test('invalid shapes refused; permission enforced', () async {
    final c = await helper.insertContact(
      const Contact(name: 's', type: 'supplier'),
    );
    await expectLater(
      voucher(
        'expense_voucher',
        5,
        kind: 'drawing',
        contact: await helper.getContactById(c),
      ),
      throwsA(isA<EquityDocumentException>()),
    );
    await expectLater(
      voucher('payment_receipt', 5, kind: 'drawing'),
      throwsA(isA<EquityDocumentException>()),
    );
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
      permissions: {PermissionRegistry.vouchersCreate},
    );
    await expectLater(
      voucher('expense_voucher', 5, kind: 'drawing'),
      throwsA(isA<PermissionDeniedException>()),
    );
  });
}
