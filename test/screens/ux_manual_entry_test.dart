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
import 'package:warqatek/screens/manual_journal_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/chart_of_accounts_service.dart';
import 'package:warqatek/widgets/amount_field.dart';

/// UX-1 AC-03: searchable account, difference shown, fill-difference, Save
/// only when balanced.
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
    tempDir = Directory.systemTemp.createTempSync('ux_manual_entry_');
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
    await ChartOfAccountsService.load();
  });

  tearDownAll(() async {
    await DatabaseHelper.instance.closeDatabase();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  testWidgets('pick by search, see the difference, fill it, then save', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(500, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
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
          home: ManualEntryFormScreen(),
        ),
      ),
    );
    await tester.pump();
    final save = find.byKey(const ValueKey('mj_save'));
    bool enabled() => tester.widget<FilledButton>(save).onPressed != null;
    expect(enabled(), isFalse);

    Future<void> pick(int line, String query, String code) async {
      await tester.tap(find.byKey(ValueKey('mj_account_$line')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('mj_account_search')),
        query,
      );
      await tester.pump();
      await tester.tap(find.byKey(ValueKey('mj_account_option_$code')));
      await tester.pumpAndSettle();
    }

    // By code, then by (Arabic) name.
    await pick(0, '1110', '1110');
    await pick(1, l10n.accountName('1120').substring(0, 4), '1120');
    expect(find.textContaining(l10n.accountName('1110')), findsOneWidget);

    final amounts = find.byType(AmountField);
    await tester.enterText(amounts.at(0), '300'); // line 1 debit
    await tester.pump();
    expect(find.byKey(const ValueKey('mj_difference')), findsOneWidget);
    expect(enabled(), isFalse);

    await tester.tap(find.byKey(const ValueKey('mj_fill_difference')));
    await tester.pump();
    expect(find.byKey(const ValueKey('mj_difference')), findsNothing);
    expect(enabled(), isTrue);
    // Filled as the credit of the last line.
    final lastCredit = tester.widget<AmountField>(amounts.at(3));
    expect(lastCredit.controller.text, '300');
  });
}
