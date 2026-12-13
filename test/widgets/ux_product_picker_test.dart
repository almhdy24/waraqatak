import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/product.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/widgets/product_autocomplete_field.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir = Directory.systemTemp.createTempSync('ux_product_picker_test_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await DatabaseHelper.instance.closeDatabase();

    final helper = DatabaseHelper.instance;
    await helper.database;
    await helper.insertBusiness(
      const Business(
        name: 'مؤسسة تجريبية',
        ownerName: 'المدير',
        phone: '0123456789',
        address: 'الخرطوم',
        currencyCode: 'SDG',
      ),
    );
    final business = (await helper.getFirstBusiness())!;
    // Sold: on an invoice. Unsold: never sold (not suggested).
    final sold = await helper.insertProduct(
      const Product(name: 'Sold', salePrice: 10, stockQuantity: 50),
    );
    await helper.insertProduct(
      const Product(name: 'Unsold', salePrice: 10, stockQuantity: 50),
    );
    await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      items: [
        DocumentItemInput(
          productId: sold,
          description: 'Sold',
          quantity: 2,
          price: 10,
        ),
      ],
      paid: 20,
    );
  });

  tearDownAll(() async {
    await DatabaseHelper.instance.closeDatabase();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Widget wrapWithApp(Widget child) {
    return LanguageProvider(
      langCode: 'ar',
      onChangeLanguage: (_) async {},
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('ar'), Locale('en')],
        home: child,
      ),
    );
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('focus shows the most sold products before typing', (
    tester,
  ) async {
    Product? picked;
    await tester.pumpWidget(
      wrapWithApp(
        Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: ProductAutocompleteField(
              label: 'product',
              onProductSelected: (p) => picked = p,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TextField));
    await settle(tester);
    expect(find.text('Sold'), findsOneWidget);
    expect(find.text('Unsold'), findsNothing);
    await tester.tap(find.text('Sold'));
    await settle(tester);
    expect(picked?.name, 'Sold');
  });
}
