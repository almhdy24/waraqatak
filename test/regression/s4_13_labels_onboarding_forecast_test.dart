// S4-13: barcode labels PDF, onboarding checklist, forecasting-lite.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/product.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/forecast_service.dart';
import 'package:warqatek/services/label_pdf_service.dart';
import 'package:warqatek/services/onboarding_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s413');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s4_13');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await helper.database;
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('labels: PDF with one page per copy; barcode fallback', () async {
    const p = Product(id: 7, name: 'Tea', salePrice: 12.5);
    expect(LabelPdfService.barcodeValue(p), 'P7');
    expect(
      LabelPdfService.barcodeValue(
        const Product(
          id: 7,
          name: 'x',
          salePrice: 1,
          code: 'C1',
          barcode: ' 628 ',
        ),
      ),
      '628',
    );
    final bytes = await LabelPdfService.build([p], copies: 2);
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    expect(
      RegExp(
        r'/Type\s*/Page[^s]',
      ).allMatches(String.fromCharCodes(bytes)).length,
      2,
    );
  });

  test('forecast pure: average, days, suggestion; no sales = null', () {
    final f = ForecastService.compute(
      productId: 1,
      name: 'a',
      onHand: 10,
      netOut: 60,
      windowDays: 30,
      coverDays: 30,
    );
    expect(f.avgDailyOut, 2);
    expect(f.daysOfStock, 5);
    expect(f.suggestedOrder, 50);
    final n = ForecastService.compute(
      productId: 1,
      name: 'a',
      onHand: 10,
      netOut: 0,
      windowDays: 30,
      coverDays: 30,
    );
    expect(n.daysOfStock, isNull);
    expect(n.suggestedOrder, 0);
  });

  test('onboarding steps follow the data; forecast from net sales '
      '(cancelled invoice excluded)', () async {
    var s = await OnboardingService.status();
    expect(s['business'], isFalse);
    expect(s['invoice'], isFalse);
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
    final business = (await helper.getFirstBusiness())!;
    final pid = await ProductService.createProduct(
      name: 'p',
      salePrice: 10,
      stockQuantity: 100,
    );
    Future<int> sell(double q) => DocumentService.createDocument(
      type: 'invoice',
      business: business,
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: q,
          price: 10,
          productId: pid,
        ),
      ],
    );
    await sell(30);
    final c = await sell(15);
    await DocumentService.cancelDocument(c);
    s = await OnboardingService.status();
    expect(s['business'], isTrue);
    expect(s['product'], isTrue);
    expect(s['invoice'], isTrue);
    final f = (await ForecastService.forecast()).single;
    expect(f.onHand, 70);
    expect(f.avgDailyOut, 1); // 30 sold over 30 days
    expect(f.daysOfStock, 70);
  });
}
