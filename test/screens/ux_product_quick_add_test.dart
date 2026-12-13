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
import 'package:warqatek/screens/product_form_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';

/// UX-1 PR-01: a new product starts with the essentials; «حفظ وإضافة آخر».
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  final l10n = AppLocalizations('ar');

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir = Directory.systemTemp.createTempSync('ux_product_quick_add_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await DatabaseHelper.instance.closeDatabase();
    await DatabaseHelper.instance.database;
    await DatabaseHelper.instance.insertBusiness(
      const Business(
        name: 'متجر',
        ownerName: 'أحمد',
        phone: '1',
        address: 'الخرطوم',
        currencyCode: 'SDG',
      ),
    );
  });

  tearDownAll(() async {
    await DatabaseHelper.instance.closeDatabase();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester tester, [int n = 6]) async {
    for (var i = 0; i < n; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  int? result;
  Future<void> open(WidgetTester tester, Widget form) async {
    tester.view.physicalSize = const Size(500, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      LanguageProvider(
        langCode: 'ar',
        onChangeLanguage: (_) async {},
        child: MaterialApp(
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await Navigator.push<int>(
                    context,
                    MaterialPageRoute(builder: (_) => form),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
  }

  final more = find.byKey(const ValueKey('product_more_details'));

  testWidgets('new product: essentials first, the rest behind one tap', (
    tester,
  ) async {
    await open(tester, const ProductFormScreen());
    expect(find.text(l10n.productName), findsWidgets);
    expect(find.text(l10n.stock), findsWidgets);
    expect(find.text(l10n.taxable), findsNothing);
    expect(find.text(l10n.additionalSalesUnits), findsNothing);
    expect(find.text(l10n.productType), findsNothing);
    await tester.ensureVisible(more);
    await tester.tap(more);
    await settle(tester, 2);
    expect(find.text(l10n.taxable), findsOneWidget);
    expect(find.text(l10n.productType), findsOneWidget);
    expect(more, findsNothing);
  });

  testWidgets('editing shows every section', (tester) async {
    final id = (await tester.runAsync(
      () => DatabaseHelper.instance.insertProduct(
        const Product(name: 'Old', salePrice: 5),
      ),
    ))!;
    final p = (await tester.runAsync(
      () => DatabaseHelper.instance.getProductById(id),
    ))!;
    await open(tester, ProductFormScreen(product: p));
    expect(more, findsNothing);
    expect(find.text(l10n.taxable), findsOneWidget);
    expect(
      find.byKey(const ValueKey('product_save_add_another')),
      findsNothing,
    );
  });

  testWidgets('save & add another: saved, then an empty form', (tester) async {
    await open(tester, const ProductFormScreen());
    final name = find.widgetWithText(TextFormField, l10n.productName);
    await tester.enterText(name, 'Tea');
    final price = find.widgetWithText(TextFormField, l10n.unitPrice);
    await tester.enterText(price.first, '250');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('product_save_add_another')));
    await settle(tester, 10);

    final rows = (await tester.runAsync(
      () => DatabaseHelper.instance.searchProducts('Tea'),
    ))!;
    expect(rows, hasLength(1));
    expect(rows.single.salePrice, 250);
    expect(result, rows.single.id);
    expect(find.byType(ProductFormScreen), findsOneWidget);
    expect(
      tester
          .widget<TextFormField>(
            find.widgetWithText(TextFormField, l10n.productName),
          )
          .controller!
          .text,
      isEmpty,
    );
    expect(find.text(l10n.savedNamed('Tea')), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  // UX-1 polish: a plain save closes the form and says so.
  testWidgets('save shows a confirmation', (tester) async {
    await open(tester, const ProductFormScreen());
    await tester.enterText(
      find.widgetWithText(TextFormField, l10n.productName),
      'Sugar',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, l10n.unitPrice).first,
      '90',
    );
    await tester.pump();
    await tester.tap(find.text(l10n.saveProduct));
    for (
      var i = 0;
      i < 30 && find.text(l10n.savedNamed('Sugar')).evaluate().isEmpty;
      i++
    ) {
      await settle(tester, 1);
    }
    expect(find.text(l10n.savedNamed('Sugar')), findsWidgets);
    await tester.pump(const Duration(seconds: 10));
  });
}
