// S1-02 (F-06): only drafts / quotations / custom docs may be hard-deleted.
// Issued, paid and cancelled financial documents keep their number.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DatabaseHelper.instance;
  late Directory tempDir;
  late Business business;
  late int pid;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await db.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s1_02');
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
    business = (await db.getFirstBusiness())!;
    pid = await ProductService.createProduct(
      name: 'p',
      salePrice: 100,
      purchasePrice: 60,
      stockQuantity: 50,
    );
  });

  tearDown(() async {
    await db.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  DocumentItemInput item() => DocumentItemInput(
    description: 'p',
    quantity: 1,
    price: 100,
    productId: pid,
  );

  test(
    'issued and cancelled invoices cannot be hard-deleted; numbering stays gap-free',
    () async {
      final a = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item()],
      );
      final b = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item()],
      );
      await expectLater(() => db.deleteDocument(a), throwsA(isA<StateError>()));
      await DocumentService.cancelDocument(b);
      await expectLater(() => db.deleteDocument(b), throwsA(isA<StateError>()));
      final c = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item()],
      );
      final nums = [
        for (final id in [a, b, c])
          (await db.getDocumentById(id))!.documentNumber,
      ];
      expect(nums, ['INV-00001', 'INV-00002', 'INV-00003']);
    },
  );

  test('drafts and quotations can still be deleted', () async {
    final d = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      items: [item()],
      isDraft: true,
    );
    expect(await db.deleteDocument(d), 1);
    final q = await DocumentService.createDocument(
      type: 'quotation',
      business: business,
      items: [item()],
      validUntil: DateTime.now().add(const Duration(days: 5)),
    );
    expect(await db.deleteDocument(q), 1);
  });
}
