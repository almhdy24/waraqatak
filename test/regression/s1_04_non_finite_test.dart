// S1-04 (F-08): NaN / Infinity / absurd magnitudes are rejected at the
// utility, service and DB levels.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';
import 'package:warqatek/utils/money_utils.dart';
import 'package:warqatek/utils/number_input.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bad = <double>[
    double.nan,
    double.infinity,
    double.negativeInfinity,
    1e13,
  ];

  group('pure', () {
    test('MoneyUtils.isValidAmount / requireValid boundaries', () {
      for (final v in bad) {
        expect(MoneyUtils.isValidAmount(v), isFalse, reason: '$v');
        expect(() => MoneyUtils.requireValid(v, 'x'), throwsArgumentError);
      }
      expect(MoneyUtils.isValidAmount(MoneyUtils.maxAmount), isTrue);
      expect(MoneyUtils.isValidAmount(-5), isTrue);
      expect(MoneyUtils.isValidAmount(0), isTrue);
    });

    test('NumberInput.parse rejects overflow and absurd magnitudes', () {
      expect(NumberInput.parse('9' * 400), isNull);
      expect(NumberInput.parse('99999999999999'), isNull);
      expect(NumberInput.parse('1,500.25'), 1500.25);
      expect(NumberInput.parse('١٢٣'), 123);
    });
  });

  group('db', () {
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
      tempDir = Directory.systemTemp.createTempSync('s1_04');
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

    DocumentItemInput item(double q, double p) => DocumentItemInput(
      description: 'p',
      quantity: q,
      price: p,
      productId: pid,
    );

    test(
      'createDocument rejects non-finite quantity, price, discount, paid',
      () async {
        for (final v in bad) {
          await expectLater(
            DocumentService.createDocument(
              type: 'invoice',
              business: business,
              items: [item(v, 10)],
            ),
            throwsArgumentError,
            reason: 'qty $v',
          );
          await expectLater(
            DocumentService.createDocument(
              type: 'invoice',
              business: business,
              items: [item(1, v)],
            ),
            throwsArgumentError,
            reason: 'price $v',
          );
          await expectLater(
            DocumentService.createDocument(
              type: 'invoice',
              business: business,
              items: [item(1, 10)],
              discount: v,
            ),
            throwsArgumentError,
            reason: 'discount $v',
          );
          await expectLater(
            DocumentService.createDocument(
              type: 'invoice',
              business: business,
              items: [item(1, 10)],
              paid: v,
            ),
            throwsArgumentError,
            reason: 'paid $v',
          );
        }
        expect(await db.getAllDocuments(), isEmpty);
      },
    );

    test('payments and stock adjustments reject non-finite amounts', () async {
      final id = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item(1, 100)],
      );
      for (final v in bad) {
        await expectLater(
          DocumentService.recordPayment(
            documentId: id,
            amount: v,
            paymentMethod: 'cash',
          ),
          throwsArgumentError,
          reason: 'pay $v',
        );
        await expectLater(
          db.recordPaymentWithReceipt(
            documentId: id,
            amount: v,
            paymentMethod: 'cash',
          ),
          throwsArgumentError,
          reason: 'db pay $v',
        );
        await expectLater(
          db.adjustStock(productId: pid, delta: v, reason: 'count_gain'),
          throwsArgumentError,
          reason: 'adjust $v',
        );
      }
      expect((await db.getDocumentById(id))!.paid, 0);
    });
  });
}
