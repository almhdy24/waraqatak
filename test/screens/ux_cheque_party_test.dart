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
import 'package:warqatek/screens/cheques_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/cheque_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/widgets/amount_field.dart';
import 'package:warqatek/widgets/contact_autocomplete_field.dart';

/// UX-1 S-04: the cheque party is a searchable contact field.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late int aliId;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir = Directory.systemTemp.createTempSync('ux_cheque_party_test_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await DatabaseHelper.instance.closeDatabase();
    final db = DatabaseHelper.instance;
    await db.database;
    await db.insertBusiness(
      const Business(
        name: 'متجر',
        ownerName: 'أحمد',
        phone: '123',
        address: 'الخرطوم',
        currencyCode: 'SDG',
      ),
    );
    final business = (await db.getFirstBusiness())!;
    aliId = await db.insertContact(
      const Contact(name: 'Ali', phone: '0911', type: 'customer'),
    );
    await db.insertContact(
      const Contact(name: 'Omar', phone: '0922', type: 'customer'),
    );
    await db.insertContact(
      const Contact(name: 'Alia Supplies', phone: '0933', type: 'supplier'),
    );
    await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      contact: (await db.getContactById(aliId))!,
      items: const [
        DocumentItemInput(description: 'S', quantity: 1, price: 500),
      ],
      paid: 0,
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
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  testWidgets('search, pick, link the open invoice and save', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final l10n = AppLocalizations('ar');
    await tester.pumpWidget(
      LanguageProvider(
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
          home: ChequesScreen(),
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.text(l10n.addCheque).last);
    await settle(tester);

    final party = find.byType(ContactAutocompleteField);
    expect(party, findsOneWidget);
    expect(find.byType(DropdownButtonFormField<int>), findsNothing);

    await tester.enterText(
      find.descendant(of: party, matching: find.byType(TextFormField)),
      'Al',
    );
    await settle(tester);
    // Customers only: the supplier with a matching name is not offered.
    expect(find.widgetWithText(ListTile, 'Alia Supplies'), findsNothing);
    await tester.tap(find.widgetWithText(ListTile, 'Ali'));
    await settle(tester, 10);

    // The open invoice of the picked customer can be linked.
    expect(find.text(l10n.chequeLinkedDocument), findsOneWidget);

    await tester.enterText(find.byType(AmountField), '500');
    await tester.enterText(
      find.widgetWithText(TextField, l10n.chequeNumber),
      'CH-1',
    );
    await tester.pump();
    await tester.tap(find.text(l10n.save).last);
    await settle(tester, 10);

    final rows = await tester.runAsync(() => ChequeService.instance.list());
    expect(rows, hasLength(1));
    expect(rows!.single.contactId, aliId);
    expect(rows.single.amount, 500);
  });
}
