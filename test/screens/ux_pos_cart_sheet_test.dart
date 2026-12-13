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
import 'package:warqatek/screens/product_form_screen.dart';
import 'package:warqatek/screens/quick_sale_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/product_service.dart';
import 'package:warqatek/widgets/pos_product_tile.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir = Directory.systemTemp.createTempSync('ux_pos_sheet_test_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await DatabaseHelper.instance.closeDatabase();

    final helper = DatabaseHelper.instance;
    await helper.database;
    await helper.insertBusiness(
      const Business(
        name: 'متجر الاختبار',
        ownerName: 'أحمد',
        phone: '123',
        address: 'حي الزهور',
        currencyCode: 'SDG',
      ),
    );

    await ProductService.createProduct(
      name: 'منتج تجريبي 1',
      salePrice: 100,
      stockQuantity: 50,
    );
  });

  tearDownAll(() async {
    await DatabaseHelper.instance.closeDatabase();
  });

  Widget buildApp(Widget child, double scale) {
    return LanguageProvider(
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
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: child,
      ),
    );
  }

  // UX-1 P-01: at 360x640, text 1.3x, the phone cart sheet keeps the
  // Complete button on screen, also with the keyboard open.
  for (final keyboard in [0.0, 260.0]) {
    testWidgets(
      'phone cart sheet: Complete button reachable, keyboard $keyboard',
      (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final l10n = AppLocalizations('ar');

        await tester.pumpWidget(buildApp(const QuickSaleScreen(), 1.3));
        await tester.pump();
        for (
          var i = 0;
          i < 20 && find.byType(PosProductTile).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
        }
        await tester.tap(find.byType(PosProductTile).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text(l10n.posViewCart));
        await tester.pumpAndSettle();
        if (keyboard > 0) {
          tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull);

        final complete = find.textContaining(l10n.posCompleteSale);
        expect(complete, findsOneWidget);
        final r = tester.getRect(complete);
        expect(r.bottom, lessThanOrEqualTo(640 - keyboard));
        expect(r.top, greaterThanOrEqualTo(0));
        // The payment details scroll with the lines.
        expect(find.byKey(const ValueKey('pos_cart_scroll')), findsOneWidget);
        await tester.scrollUntilVisible(
          find.descendant(
            of: find.byKey(const ValueKey('pos_cart_scroll')),
            matching: find.text(l10n.grandTotal),
          ),
          100,
          scrollable: find
              .descendant(
                of: find.byKey(const ValueKey('pos_cart_scroll')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  // UX-1 P-02: on a wide counter the search starts focused and keeps focus
  // after a code is entered.
  testWidgets('search keeps focus after adding by name', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildApp(const QuickSaleScreen(), 1.0));
    await tester.pump();
    for (
      var i = 0;
      i < 20 && find.byType(PosProductTile).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    final field = find.byKey(const ValueKey('pos_search'));
    bool focused() => tester.widget<TextField>(field).focusNode!.hasFocus;
    expect(focused(), isTrue);
    await tester.enterText(field, 'منتج تجريبي 1');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(focused(), isTrue);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
  });

  // UX-1 P-03: a 700 dp portrait tablet gets the two-pane layout (no
  // "view cart" sheet button), a 360 dp phone does not.
  for (final (width, twoPane) in [(700.0, true), (360.0, false)]) {
    testWidgets('two-pane at $width dp: $twoPane', (tester) async {
      tester.view.physicalSize = Size(width, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final l10n = AppLocalizations('ar');
      await tester.pumpWidget(buildApp(const QuickSaleScreen(), 1.0));
      await tester.pump();
      for (
        var i = 0;
        i < 20 && find.byType(PosProductTile).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.tap(find.byType(PosProductTile).first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.text(l10n.posViewCart),
        twoPane ? findsNothing : findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('pos_cart_scroll')),
        twoPane ? findsOneWidget : findsNothing,
      );
    });
  }

  // UX-1 PR-02: a search with no result offers to create the product,
  // prefilled with what was typed.
  testWidgets('no result: create the product from the search', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildApp(const QuickSaleScreen(), 1.0));
    await tester.pump();
    for (
      var i = 0;
      i < 20 && find.byType(PosProductTile).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    final create = find.byKey(const ValueKey('pos_create_product'));
    expect(create, findsNothing);
    await tester.enterText(
      find.byKey(const ValueKey('pos_search')),
      'Brand new item',
    );
    await tester.pump();
    expect(create, findsOneWidget);
    await tester.tap(create);
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ProductFormScreen), findsOneWidget);
    expect(
      find.widgetWithText(TextFormField, 'Brand new item'),
      findsOneWidget,
    );
  });

  // UX-1 P-04: required shift is announced on entry, not at Complete.
  testWidgets('required shift: banner before the first item', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final banner = find.byKey(const ValueKey('pos_shift_required'));
    await tester.pumpWidget(buildApp(const QuickSaleScreen(), 1.0));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(banner, findsNothing);

    await tester.runAsync(
      () => DatabaseHelper.instance.setRequireOpenShift(true),
    );
    addTearDown(
      () => tester.runAsync(
        () => DatabaseHelper.instance.setRequireOpenShift(false),
      ),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(buildApp(const QuickSaleScreen(), 1.0));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(banner, findsOneWidget);
    expect(
      find.descendant(of: banner, matching: find.byType(FilledButton)),
      findsOneWidget,
    );
  });
}
