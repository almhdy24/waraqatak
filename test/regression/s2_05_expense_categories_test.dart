// S2-05: expense categories (v41). Seeded AR+EN defaults, user-addable
// (permission + audit), category on standalone expense vouchers only,
// per-category totals; journal posting unchanged (6100).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/document_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Business business;
  final day = DateTime(2026, 5, 10);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_05');
    await databaseFactory.setDatabasesPath(tempDir.path);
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
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> expense(double amount, {int? categoryId, Contact? contact}) =>
      DocumentService.createDocument(
        type: 'expense_voucher',
        business: business,
        contact: contact,
        items: const [],
        paid: amount,
        date: day,
        paymentMethod: 'cash',
        categoryId: categoryId,
      );

  test('v41 migration on an old DB: table seeded once, column added, '
      'data kept', () async {
    final dir = Directory.systemTemp.createTempSync('s2_05_mig');
    final old = await databaseFactoryFfi.openDatabase('${dir.path}/o.db');
    await old.execute(
      'CREATE TABLE documents (id INTEGER PRIMARY KEY, type TEXT, paid REAL)',
    );
    await old.insert('documents', {'type': 'expense_voucher', 'paid': 5.0});
    for (var i = 0; i < 2; i++) {
      await DatabaseHelper.ensureExpenseCategories(old);
    }
    final doc = (await old.query('documents')).single;
    expect(doc['paid'], 5.0);
    expect(doc.containsKey('category_id'), isTrue);
    expect(doc['category_id'], isNull);
    final cats = await old.query('expense_categories');
    expect(cats, hasLength(8), reason: 'seeds inserted once');
    expect(cats.every((c) => '${c['name_ar']}'.isNotEmpty), isTrue);
    expect(cats.map((c) => c['name_en']), contains('Rent'));
    await old.close();
    dir.deleteSync(recursive: true);
  });

  test('category stored on standalone expense vouchers, totals per category, '
      'journal still 6100', () async {
    final cats = await helper.getExpenseCategories();
    expect(cats, hasLength(8), reason: 'fresh install seeded');
    final rent = cats.first['id'] as int;
    final newId = await helper.insertExpenseCategory(
      nameAr: 'ضيافة',
      nameEn: 'Hospitality',
    );
    final audit = await (await helper.database).query(
      'audit_log',
      where: 'action = ?',
      whereArgs: ['expense_category_created'],
    );
    expect(audit, hasLength(1));

    final v1 = await expense(100, categoryId: rent);
    await expense(50, categoryId: rent);
    await expense(30, categoryId: newId);
    await expense(20);
    expect((await helper.getDocumentById(v1))!.categoryId, rent);

    final rows = await helper.getExpenseTotalsByCategory(from: day, to: day);
    final byCat = {for (final r in rows) r['category_id']: r['total']};
    expect(byCat, {rent: 150.0, newId: 30.0, null: 20.0});

    final db = await helper.database;
    final lines = await db.rawQuery(
      '''
      SELECT jl.account_code, jl.debit_minor FROM journal_lines jl
      JOIN journal_entries je ON je.id = jl.entry_id
      WHERE je.source_id = ? AND jl.debit_minor > 0
      ''',
      [v1],
    );
    expect(lines.single['account_code'], '6100');
    expect(lines.single['debit_minor'], 10000);

    // hidden categories cannot be chosen any more; history keeps them
    await helper.setExpenseCategoryActive(newId, active: false);
    await expectLater(expense(1, categoryId: newId), throwsArgumentError);
    expect(
      (await helper.getExpenseTotalsByCategory(
        from: day,
        to: day,
      )).any((r) => r['category_id'] == newId),
      isTrue,
    );
  });

  test('category refused on other types and on supplier payments', () async {
    final rent = (await helper.getExpenseCategories()).first['id'] as int;
    await expectLater(
      DocumentService.createDocument(
        type: 'payment_receipt',
        business: business,
        items: const [],
        paid: 10,
        date: day,
        paymentMethod: 'cash',
        categoryId: rent,
      ),
      throwsArgumentError,
    );
    final sid = await helper.insertContact(
      const Contact(name: 's', type: 'supplier'),
    );
    await expectLater(
      expense(
        10,
        categoryId: rent,
        contact: (await helper.getContactById(sid))!,
      ),
      throwsArgumentError,
    );
    expect(
      PermissionRegistry.allKeys,
      contains(PermissionRegistry.expensesManageCategories),
    );
  });
}
