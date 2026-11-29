// S1-06 (F-12): adjustStock rejects reason/sign mismatches at the DB API.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DatabaseHelper.instance;
  late Directory tempDir;
  late int pid;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await db.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s1_06');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await db.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '0912345678',
        address: 'a',
        taxRate: 0,
        currencyCode: 'SDG',
      ),
    );
    pid = await ProductService.createProduct(
      name: 'p',
      salePrice: 100,
      purchasePrice: 60,
      stockQuantity: 20,
    );
  });

  tearDown(() async {
    await db.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<double> stock() async => (await db.getProductById(pid))!.stockQuantity;

  Future<Object?> entries() async => (await (await db.database).rawQuery(
    'SELECT COUNT(*) c FROM journal_entries',
  )).first['c'];

  test(
    'gain reasons need a positive delta, loss reasons a negative one',
    () async {
      final entriesBefore = await entries();
      for (final r in ['count_gain', 'opening_stock']) {
        await expectLater(
          db.adjustStock(productId: pid, delta: -3, reason: r),
          throwsArgumentError,
          reason: r,
        );
      }
      for (final r in ['count_loss', 'damage_loss', 'expiry_loss']) {
        await expectLater(
          db.adjustStock(productId: pid, delta: 3, reason: r),
          throwsArgumentError,
          reason: r,
        );
      }
      expect(await stock(), 20, reason: 'rejected adjustments change nothing');
      expect(await entries(), entriesBefore);
    },
  );

  test('matching and neutral reasons still work', () async {
    await db.adjustStock(productId: pid, delta: 5, reason: 'count_gain');
    await db.adjustStock(productId: pid, delta: -2, reason: 'damage_loss');
    await db.adjustStock(productId: pid, delta: -1, reason: 'entry_correction');
    await db.adjustStock(productId: pid, delta: 1, reason: 'entry_correction');
    await db.adjustStock(productId: pid, delta: -1);
    expect(await stock(), 22);
  });
}
