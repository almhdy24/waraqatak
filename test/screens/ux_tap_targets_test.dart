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
import 'package:warqatek/models/product.dart';
import 'package:warqatek/screens/create_return_screen.dart';
import 'package:warqatek/screens/customers_screen.dart';
import 'package:warqatek/screens/document_detail_screen.dart';
import 'package:warqatek/screens/documents_screen.dart';
import 'package:warqatek/screens/manual_journal_screen.dart';
import 'package:warqatek/widgets/app_empty_state.dart';
import 'package:warqatek/screens/quick_sale_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/installment_service.dart';

/// UX-1 X-14: tappables reach 48 dp (Android tap-target guideline) on the
/// screens the review listed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late int docId;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir = Directory.systemTemp.createTempSync('ux_tap_targets_');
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
        currencyCode: 'SDG',
      ),
    );
    final cid = await db.insertContact(
      const Contact(name: 'Ali', phone: '0911', type: 'customer'),
    );
    await db.insertProduct(
      const Product(name: 'Tea', salePrice: 10, stockQuantity: 50),
    );
    docId = await DocumentService.createDocument(
      type: 'invoice',
      business: (await db.getFirstBusiness())!,
      contact: (await db.getContactById(cid))!,
      items: const [
        DocumentItemInput(description: 'S', quantity: 1, price: 100),
      ],
      paid: 0,
    );
  });

  tearDownAll(() async {
    await DatabaseHelper.instance.closeDatabase();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> open(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(400, 900);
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
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('POS (with the long-press hint)', (tester) async {
    final handle = tester.ensureSemantics();
    await open(tester, const QuickSaleScreen());
    expect(find.byTooltip(AppLocalizations('ar').close), findsWidgets);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    handle.dispose();
  });

  testWidgets('customers list', (tester) async {
    final handle = tester.ensureSemantics();
    await open(tester, const CustomersScreen());
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    handle.dispose();
  });

  testWidgets('record-payment sheet', (tester) async {
    final handle = tester.ensureSemantics();
    await open(tester, DocumentDetailScreen(documentId: docId));
    await tester.tap(find.byType(FloatingActionButton));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      find.text(AppLocalizations('ar').voucherPayFullBalance),
      findsOneWidget,
    );
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    handle.dispose();
  });

  // UX-1 X-13: committing actions confirm with the document number.
  testWidgets('cancelling an installment plan says so', (tester) async {
    final l10n = AppLocalizations('ar');
    final number = (await tester.runAsync(() async {
      await InstallmentService.instance.createPlan(
        documentId: docId,
        count: 2,
        firstDueDate: DateTime.now().add(const Duration(days: 30)),
      );
      return (await DatabaseHelper.instance.getDocumentById(
        docId,
      ))!.documentNumber;
    }))!;
    await open(tester, DocumentDetailScreen(documentId: docId));
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.cancelInstallmentPlan).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.delete).last);
    for (
      var i = 0;
      i < 30 && find.text(l10n.doneForDocument(number)).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text(l10n.doneForDocument(number)), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  // UX-1 X-12: an empty list says what to do next.
  testWidgets('manual journal empty state offers the next action', (
    tester,
  ) async {
    final l10n = AppLocalizations('ar');
    await open(tester, const ManualJournalScreen());
    final empty = find.byType(AppEmptyState);
    expect(empty, findsOneWidget);
    expect(
      find.descendant(of: empty, matching: find.text(l10n.newManualEntry)),
      findsOneWidget,
    );
  });

  // UX-1 polish: text meets WCAG AA contrast on the main lists.
  for (final (name, screen) in [
    ('documents', const DocumentsScreen()),
    ('customers', const CustomersScreen()),
  ]) {
    testWidgets('$name text contrast', (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester, screen);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      handle.dispose();
    });
  }

  // UX-1 R-02: −/+ on return quantities, clamped to what can be returned.
  testWidgets('return quantity steppers', (tester) async {
    final l10n = AppLocalizations('ar');
    final inv = (await tester.runAsync(() async {
      final db = DatabaseHelper.instance;
      return DocumentService.createDocument(
        type: 'invoice',
        business: (await db.getFirstBusiness())!,
        items: const [
          DocumentItemInput(description: 'R', quantity: 2, price: 10),
        ],
        paid: 20,
      );
    }))!;
    await open(tester, CreateReturnScreen(originalDocumentId: inv));
    final field = find.widgetWithText(TextField, l10n.quantity);
    String qty() => tester.widget<TextField>(field).controller!.text;
    final plus = find.byTooltip(l10n.increaseQuantity);
    final minus = find.byTooltip(l10n.decreaseQuantity);
    expect(plus, findsOneWidget);
    await tester.tap(plus);
    await tester.pump();
    await tester.tap(plus);
    await tester.pump();
    await tester.tap(plus); // clamped at 2
    await tester.pump();
    expect(qty(), '2');
    await tester.tap(minus);
    await tester.pump();
    expect(qty(), '1');
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
  });
}
