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

/// UX-1 D-03: the Documents type / unpaid filters survive a restart.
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
}
