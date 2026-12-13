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
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/widgets/contact_autocomplete_field.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir = Directory.systemTemp.createTempSync('ux_contact_picker_test_');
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
    // Ali: one recent invoice. Omar: no documents (not suggested).
    final ali = await helper.insertContact(
      const Contact(name: 'Ali', phone: '0911', type: 'customer'),
    );
    await helper.insertContact(
      const Contact(name: 'Omar', phone: '0922', type: 'customer'),
    );
    await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      contact: (await helper.getContactById(ali))!,
      items: const [
        DocumentItemInput(description: 'S', quantity: 1, price: 10),
      ],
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

  Contact? picked;
  Widget field() => wrapWithApp(
    Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: ContactAutocompleteField(
          label: 'customer',
          type: 'customer',
          onContactChanged: (c) => picked = c,
        ),
      ),
    ),
  );

  testWidgets('focus shows recent customers before typing', (tester) async {
    await tester.pumpWidget(field());
    await tester.tap(find.byType(TextFormField));
    await settle(tester);
    expect(find.widgetWithText(ListTile, 'Ali'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Omar'), findsNothing);
    await tester.tap(find.widgetWithText(ListTile, 'Ali'));
    await settle(tester);
    expect(picked?.name, 'Ali');
  });

  testWidgets('no exact match: inline add creates and selects the customer', (
    tester,
  ) async {
    picked = null;
    await tester.pumpWidget(field());
    await tester.enterText(find.byType(TextFormField), 'Zaid');
    await settle(tester);
    final add = find.byKey(const ValueKey('contact_inline_add'));
    expect(add, findsOneWidget);
    expect(find.text('إضافة «\u2068Zaid\u2069»'), findsOneWidget);
    await tester.tap(add);
    await settle(tester);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('quick_contact_name')))
          .controller!
          .text,
      'Zaid',
    );
    await tester.enterText(
      find.byKey(const ValueKey('quick_contact_phone')),
      '0933',
    );
    await tester.tap(find.byKey(const ValueKey('quick_contact_save')));
    // Insert + read back are real DB I/O: wait for them (slow CI runners).
    for (var i = 0; i < 40 && picked?.id == null; i++) {
      await settle(tester);
    }
    expect(picked?.id, isNotNull);
    expect(picked?.name, 'Zaid');
    final stored = await tester.runAsync(
      () => DatabaseHelper.instance.getContactById(picked!.id!),
    );
    expect(stored?.phone, '0933');
    expect(stored?.type, 'customer');
  });

  testWidgets('exact name match offers no add row', (tester) async {
    await tester.pumpWidget(field());
    await tester.enterText(find.byType(TextFormField), 'Omar');
    await settle(tester);
    expect(find.widgetWithText(ListTile, 'Omar'), findsOneWidget);
    expect(find.byKey(const ValueKey('contact_inline_add')), findsNothing);
  });
}
