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
import 'package:warqatek/screens/bank_reconciliation_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/bank_reconciliation_service.dart';

/// UX-1 AC-04: reconciliation layout (side by side / tabs, pinned
/// difference) and delete-with-undo for statement lines.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late int sessionId;
  final l10n = AppLocalizations('ar');

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir = Directory.systemTemp.createTempSync('ux_recon_layout_');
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
    sessionId = await BankReconciliationService.startSession(
      accountCode: '1120',
      statementDate: DateTime.now(),
      statementBalance: 90,
    );
    await BankReconciliationService.addStatementLine(
      sessionId,
      date: DateTime(2026, 12, 1),
      amount: 40.25,
      reference: 'REF-1',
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

  Future<void> open(WidgetTester tester, double width) async {
    tester.view.physicalSize = Size(width, 900);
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
          home: ReconciliationSessionScreen(id: sessionId),
        ),
      ),
    );
    await settle(tester);
  }

  final bar = find.byKey(const ValueKey('recon_difference_bar'));

  testWidgets('wide: statement and book side by side', (tester) async {
    await open(tester, 1200);
    expect(bar, findsOneWidget);
    expect(find.byKey(const ValueKey('recon_statement_pane')), findsOne);
    expect(find.byKey(const ValueKey('recon_book_pane')), findsOne);
    expect(find.byType(TabBar), findsNothing);
  });

  testWidgets('phone: two tabs under the pinned difference', (tester) async {
    await open(tester, 400);
    expect(bar, findsOneWidget);
    expect(find.byType(TabBar), findsOneWidget);
    expect(find.byKey(const ValueKey('recon_book_pane')), findsNothing);
  });

  testWidgets('delete line has a tooltip and can be undone', (tester) async {
    await open(tester, 1200);
    final del = find.byTooltip(l10n.delete);
    expect(del, findsOneWidget);
    await tester.tap(del);
    for (var i = 0; i < 40 && find.text('REF-1').evaluate().isNotEmpty; i++) {
      await settle(tester, 1);
    }
    expect(find.text('REF-1'), findsNothing);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.tap(find.text(l10n.undo));
    // The re-add is a DB write: wait for it (slow runners), up to ~4 s.
    for (var i = 0; i < 40 && find.text('REF-1').evaluate().isEmpty; i++) {
      await settle(tester, 1);
    }
    expect(find.text('REF-1'), findsOneWidget);
    final view = await tester.runAsync(
      () => BankReconciliationService.load(sessionId),
    );
    expect(view!.lines.single.amountMinor, 4025);
    expect(view.lines.single.date, DateTime(2026, 12, 1));
    await tester.pump(const Duration(seconds: 10));
  });
}
