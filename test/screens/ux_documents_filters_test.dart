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
import 'package:warqatek/screens/documents_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';

/// UX-1 D-03: the Documents type / unpaid / status filters survive a
/// restart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await databaseFactory.setDatabasesPath(
      Directory.systemTemp.createTempSync('ux_docs_filters_').path,
    );
    await DatabaseHelper.instance.closeDatabase();
    await DatabaseHelper.instance.insertBusiness(
      const Business(
        name: 'Shop',
        ownerName: 'Owner',
        phone: '1',
        address: 'Khartoum',
        currencyCode: 'SDG',
      ),
    );
  });

  tearDownAll(() => DatabaseHelper.instance.closeDatabase());

  Widget app() => LanguageProvider(
    langCode: 'ar',
    onChangeLanguage: (_) async {},
    child: const MaterialApp(
      locale: Locale('ar'),
      supportedLocales: [Locale('ar'), Locale('en')],
      localizationsDelegates: [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(body: DocumentsScreen()),
    ),
  );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  bool selected(WidgetTester tester, String label) => tester
      .widget<FilterChip>(find.widgetWithText(FilterChip, label))
      .selected;

  testWidgets('type and unpaid filters are restored', (tester) async {
    tester.view.physicalSize = const Size(2400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await settle(tester);
    expect(selected(tester, 'الكل'), isTrue);
    await tester.tap(find.widgetWithText(FilterChip, 'فاتورة شراء'));
    await settle(tester);
    await tester.ensureVisible(find.widgetWithText(FilterChip, 'غير مدفوع'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilterChip, 'غير مدفوع'));
    await settle(tester);
    expect(selected(tester, 'فاتورة شراء'), isTrue);
    final prefs = await tester.runAsync(SharedPreferences.getInstance);
    // ignore: avoid_print
    print('PREFS ${prefs!.getKeys().map((k) => '$k=${prefs.get(k)}')}');

    // "Restart": a fresh screen.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app());
    await settle(tester);
    await settle(tester);
    expect(selected(tester, 'فاتورة شراء'), isTrue);
    expect(selected(tester, 'غير مدفوع'), isTrue);
    expect(selected(tester, 'الكل'), isFalse);
  });

  testWidgets('status filter shows only that status and is restored', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(2400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final numbers = await tester.runAsync(() async {
      final business = (await DatabaseHelper.instance.getFirstBusiness())!;
      Future<String> make(double paid) async {
        final id = await DocumentService.createDocument(
          type: 'invoice',
          business: business,
          items: const [
            DocumentItemInput(description: 'S', quantity: 1, price: 100),
          ],
          paid: paid,
        );
        return (await DatabaseHelper.instance.getDocumentById(
          id,
        ))!.documentNumber;
      }

      return [await make(100), await make(0)];
    });
    final paidNo = numbers![0];
    final openNo = numbers[1];
    final l10n = AppLocalizations('ar');

    await tester.pumpWidget(app());
    await settle(tester);
    expect(find.textContaining(paidNo), findsOneWidget);
    expect(find.textContaining(openNo), findsOneWidget);

    final chip = find.byKey(const ValueKey('documents_status_chip'));
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('documents_status_paid')));
    await settle(tester);
    expect(find.textContaining(paidNo), findsOneWidget);
    expect(find.textContaining(openNo), findsNothing);
    expect(
      find.descendant(of: chip, matching: find.text(l10n.statusPaid)),
      findsOneWidget,
    );

    // "Restart": the status filter comes back.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app());
    await settle(tester);
    await settle(tester);
    expect(find.textContaining(openNo), findsNothing);
    expect(tester.widget<FilterChip>(chip).selected, isTrue);

    // Tap again: cleared, both back.
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await settle(tester);
    expect(find.textContaining(openNo), findsOneWidget);
    expect(tester.widget<FilterChip>(chip).selected, isFalse);
  });

  // UX-1 D-01: create from the Documents tab.
  testWidgets('FAB opens the new-document choices, invoice included', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('documents_new_fab')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('new_doc_invoice')), findsOneWidget);
    expect(find.byKey(const ValueKey('new_doc_receipt')), findsOneWidget);
  });
}
