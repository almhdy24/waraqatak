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
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/screens/customer_detail_screen.dart';
import 'package:warqatek/screens/customers_screen.dart';
import 'package:warqatek/screens/document_detail_screen.dart';
import 'package:warqatek/screens/documents_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';

/// UX-1 D-02: list + detail side by side from 840 dp.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late String number;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir = Directory.systemTemp.createTempSync('ux_master_detail_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await DatabaseHelper.instance.closeDatabase();
    final db = DatabaseHelper.instance;
    await db.database;
    await db.insertBusiness(
      const Business(
        name: 'متجر',
        ownerName: 'أحمد',
        phone: '1',
        address: 'الخرطوم',
        currencyCode: 'SDG',
      ),
    );
    final id = await DocumentService.createDocument(
      type: 'invoice',
      business: (await db.getFirstBusiness())!,
      items: const [
        DocumentItemInput(description: 'S', quantity: 1, price: 100),
      ],
      paid: 0,
    );
    number = (await db.getDocumentById(id))!.documentNumber;
    await db.insertContact(
      const Contact(name: 'Customer Pane', phone: '0911', type: 'customer'),
    );
  });

  tearDownAll(() async {
    await DatabaseHelper.instance.closeDatabase();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester tester, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(
    WidgetTester tester,
    double width, [
    Widget home = const DocumentsScreen(),
  ]) async {
    tester.view.physicalSize = Size(width, 1000);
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
          home: home,
        ),
      ),
    );
    await settle(tester);
  }

  final pane = find.byKey(const ValueKey('master_detail_pane'));

  testWidgets('1200 dp: tapping a document fills the pane, no new route', (
    tester,
  ) async {
    await open(tester, 1200);
    expect(pane, findsOneWidget);
    expect(
      find.text(AppLocalizations('ar').selectDocumentToView),
      findsOneWidget,
    );
    await tester.tap(find.textContaining(number).first);
    await settle(tester);
    expect(
      find.descendant(of: pane, matching: find.byType(DocumentDetailScreen)),
      findsOneWidget,
    );
    // Still one route: the list stays visible beside the detail.
    expect(find.byType(DocumentsScreen), findsOneWidget);
  });

  testWidgets('600 dp: a phone-style push, no pane', (tester) async {
    await open(tester, 600);
    expect(pane, findsNothing);
    await tester.tap(find.textContaining(number).first);
    await settle(tester);
    expect(find.byType(DocumentDetailScreen), findsOneWidget);
    expect(pane, findsNothing);
  });

  testWidgets('customers at 1200 dp: detail beside the list', (tester) async {
    await open(tester, 1200, const CustomersScreen());
    expect(
      find.text(AppLocalizations('ar').selectContactToView),
      findsOneWidget,
    );
    await tester.tap(find.text('Customer Pane').first);
    await settle(tester);
    expect(
      find.descendant(of: pane, matching: find.byType(CustomerDetailScreen)),
      findsOneWidget,
    );
    expect(find.byType(CustomersScreen), findsOneWidget);
  });

  testWidgets('customers at 600 dp: detail pushed', (tester) async {
    await open(tester, 600, const CustomersScreen());
    expect(pane, findsNothing);
    await tester.tap(find.text('Customer Pane').first);
    await settle(tester);
    expect(find.byType(CustomerDetailScreen), findsOneWidget);
    expect(pane, findsNothing);
  });
}
