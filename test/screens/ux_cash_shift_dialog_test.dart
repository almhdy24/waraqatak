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
import 'package:warqatek/screens/cash_shift_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/utils/number_input.dart';

/// UX-1 S-01 / S-02: shift dialogs.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await databaseFactory.setDatabasesPath(
      Directory.systemTemp.createTempSync('ux_shift_').path,
    );
    await DatabaseHelper.instance.closeDatabase();
    final h = DatabaseHelper.instance;
    await h.insertBusiness(
      const Business(
        name: 'Shop',
        ownerName: 'Owner',
        phone: '1',
        address: 'Khartoum',
        currencyCode: 'SDG',
      ),
    );
    // A previous shift closed with 7,000 counted.
    final id = await h.openCashShift(openingCash: 5000);
    await h.closeCashShift(id, countedCash: 7000);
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
      home: CashShiftScreen(),
    ),
  );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('open prefilled from last count; close shows live difference', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await settle(tester);

    await tester.tap(find.text('فتح وردية').last);
    await settle(tester);
    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(
        of: dialog,
        matching: find.text(NumberInput.formatForInput(7000)),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('shift_amount_save')));
    await settle(tester);

    await tester.tap(find.text('إغلاق الوردية').last);
    await settle(tester);
    final save = find.byKey(const ValueKey('shift_amount_save'));
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.enterText(
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          )
          .first,
      '6500',
    );
    await tester.pump();
    final diff = find.byKey(const ValueKey('shift_live_difference'));
    expect(diff, findsOneWidget);
    expect(tester.widget<Text>(diff).data, contains('عجز'));
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    // Let the success snackbar of the opening run out.
    await tester.pump(const Duration(seconds: 10));
  });
}
