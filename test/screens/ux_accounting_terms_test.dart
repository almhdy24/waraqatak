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
import 'package:warqatek/screens/reports/accounting_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';

/// UX-1 X-07: plain wording on the statements tabs, textbook terms on
/// demand (remembered).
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
    tempDir = Directory.systemTemp.createTempSync('ux_terms_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await DatabaseHelper.instance.closeDatabase();
    await DatabaseHelper.instance.database;
    await DatabaseHelper.instance.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '1',
        address: 'a',
        currencyCode: 'SDG',
      ),
    );
  });

  tearDownAll(() async {
    await DatabaseHelper.instance.closeDatabase();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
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
          home: AccountingScreen(),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Finder tab(String text) => find.widgetWithText(Tab, text);

  testWidgets('plain by default; the toggle shows the terms, remembered', (
    tester,
  ) async {
    await open(tester);
    expect(tab(l10n.trialBalancePlain), findsOneWidget);
    expect(tab(l10n.balanceSheetPlain), findsOneWidget);
    expect(tab(l10n.trialBalance), findsNothing);

    await tester.tap(find.byKey(const ValueKey('accounting_terms_toggle')));
    await tester.pump();
    expect(tab(l10n.trialBalance), findsOneWidget);
    expect(tab(l10n.incomeStatement), findsOneWidget);

    await open(tester);
    expect(tab(l10n.trialBalance), findsOneWidget);
    expect(tab(l10n.trialBalancePlain), findsNothing);
  });
}
