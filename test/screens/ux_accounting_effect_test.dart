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
import 'package:warqatek/screens/document_detail_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/document_journal_effect.dart';
import 'package:warqatek/services/document_service.dart';

/// UX-1 X-06: one line with the document's net journal effect.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late int paidId;
  late int creditId;
  final l10n = AppLocalizations('ar');

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir = Directory.systemTemp.createTempSync('ux_effect_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await DatabaseHelper.instance.closeDatabase();
    final db = DatabaseHelper.instance;
    await db.database;
    await db.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '1',
        address: 'a',
        taxRate: 0,
        currencyCode: 'SDG',
      ),
    );
    final business = (await db.getFirstBusiness())!;
    Future<int> invoice(double paid) => DocumentService.createDocument(
      type: 'invoice',
      business: business,
      items: const [
        DocumentItemInput(
          description: 'svc',
          quantity: 1,
          price: 100,
          taxable: false,
        ),
      ],
      paid: paid,
    );
    paidId = await invoice(100);
    creditId = await invoice(0);
  });

  tearDownAll(() async {
    await DatabaseHelper.instance.closeDatabase();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('net effect per account, settlement netted', () async {
    final paid = await DocumentJournalEffect.load(paidId);
    // Receivable is debited by the invoice and credited by the upfront
    // settlement: it nets out.
    expect(paid.netMinor['1130'], isNull);
    expect(paid.netMinor['4100'], -10000);
    expect(paid.debits.single.value, 10000);
    final credit = await DocumentJournalEffect.load(creditId);
    expect(credit.netMinor['1130'], 10000);
    expect(credit.netMinor['4100'], -10000);
    expect((await DocumentJournalEffect.load(999999)).isEmpty, isTrue);
  });

  testWidgets('detail shows the line', (tester) async {
    tester.view.physicalSize = const Size(500, 2000);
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
          home: DocumentDetailScreen(documentId: creditId),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    final line = find.byKey(const ValueKey('doc_accounting_effect'));
    expect(line, findsOneWidget);
    final text = tester
        .widget<Text>(find.descendant(of: line, matching: find.byType(Text)))
        .data!;
    expect(text, contains(l10n.accountingEffect));
    expect(text, contains('${l10n.debit}: ${l10n.accountName('1130')} 100'));
    expect(text, contains('${l10n.credit}: ${l10n.accountName('4100')} 100'));
  });

  // UX-1 X-08: payment amount checked inline in the record-payment sheet.
  testWidgets('payment sheet: inline amount errors, Record disabled', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(500, 1400);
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
          home: DocumentDetailScreen(documentId: creditId),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await settle();
    await tester.tap(find.byType(FloatingActionButton));
    await settle();
    final submit = find.byKey(const ValueKey('record_payment_submit'));
    bool enabled() => tester.widget<FilledButton>(submit).onPressed != null;
    expect(enabled(), isTrue); // prefilled with the remaining 100

    final amount = find.widgetWithText(TextField, l10n.paymentAmountLabel);
    await tester.enterText(amount, '250');
    await tester.pump();
    String? error() => tester.widget<TextField>(amount).decoration!.errorText;
    expect(error(), contains('100'));
    expect(error(), isNot(l10n.invalidAmount));
    expect(enabled(), isFalse);

    await tester.enterText(amount, '0');
    await tester.pump();
    expect(find.text(l10n.invalidAmount), findsOneWidget);
    expect(enabled(), isFalse);

    await tester.enterText(amount, '40');
    await tester.pump();
    expect(find.text(l10n.invalidAmount), findsNothing);
    expect(enabled(), isTrue);
  });
}
