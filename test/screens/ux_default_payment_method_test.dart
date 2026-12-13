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
import 'package:warqatek/models/payment_method.dart';
import 'package:warqatek/screens/document_detail_screen.dart';
import 'package:warqatek/screens/invoice_screen.dart';
import 'package:warqatek/screens/purchase_screen.dart';
import 'package:warqatek/screens/voucher_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/payment_method_defaults.dart';
import 'package:warqatek/utils/number_input.dart';

/// UX-1 X-01 (P0): money screens start on the shop's default payment
/// method (or the one last used there), never on a hard-coded 'cash'.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PaymentMethodDefaults.pick', () {
    const cash = PaymentMethod(
      key: 'cash',
      labelAr: 'نقداً',
      labelEn: 'Cash',
      isEnabled: true,
    );
    const bank = PaymentMethod(
      key: 'bankak',
      labelAr: 'بنكك',
      labelEn: 'Bankak',
      isEnabled: true,
      isDefault: true,
    );
    const fawry = PaymentMethod(
      key: 'fawry',
      labelAr: 'فوري',
      labelEn: 'Fawry',
      isEnabled: true,
    );

    test('default beats first', () {
      expect(PaymentMethodDefaults.pick([cash, bank, fawry]), 'bankak');
    });
    test('last used beats default, if still enabled', () {
      expect(
        PaymentMethodDefaults.pick([cash, bank, fawry], lastUsed: 'fawry'),
        'fawry',
      );
      expect(
        PaymentMethodDefaults.pick([cash, bank], lastUsed: 'fawry'),
        'bankak',
      );
    });
    test('no default -> first; none -> null', () {
      expect(PaymentMethodDefaults.pick([cash, fawry]), 'cash');
      expect(PaymentMethodDefaults.pick(const []), isNull);
    });
  });

  group('screens', () {
    late Directory tempDir;

    setUpAll(() async {
      FlutterSecureStorage.setMockInitialValues({});
      SessionManager.instance.setMultiUserEnabledForTesting(false);
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      tempDir = Directory.systemTemp.createTempSync('ux_default_method_');
      await databaseFactory.setDatabasesPath(tempDir.path);
      await DatabaseHelper.instance.closeDatabase();
      final helper = DatabaseHelper.instance;
      await helper.database;
      await helper.insertBusiness(
        const Business(
          name: 'Shop',
          ownerName: 'Owner',
          phone: '1',
          address: 'Khartoum',
          currencyCode: 'SDG',
        ),
      );
      // The shop's default is the bank wallet, not cash.
      await helper.setPaymentMethodDefault('bankak');
    });

    setUp(() => SharedPreferences.setMockInitialValues({}));

    tearDownAll(() async {
      await DatabaseHelper.instance.closeDatabase();
    });

    Widget app(Widget child) => LanguageProvider(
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
        home: child,
      ),
    );

    Future<void> settle(WidgetTester tester) async {
      // Tall surface: the method chips sit low in long forms.
      tester.view.physicalSize = const Size(800, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    bool selected(WidgetTester tester, String label) => tester
        .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label))
        .selected;

    testWidgets('expense voucher starts on the default method', (tester) async {
      await tester.pumpWidget(
        app(const VoucherScreen(type: VoucherType.expenseVoucher)),
      );
      await settle(tester);
      expect(selected(tester, 'بنكك'), isTrue);
      expect(selected(tester, 'نقداً'), isFalse);
    });

    testWidgets('voucher prefers the method last used there', (tester) async {
      await tester.runAsync(
        () => PaymentMethodDefaults.remember(
          PaymentMethodDefaults.voucher,
          'fawry',
        ),
      );
      await tester.pumpWidget(
        app(const VoucherScreen(type: VoucherType.paymentReceipt)),
      );
      await settle(tester);
      expect(selected(tester, 'فوري'), isTrue);
      expect(selected(tester, 'بنكك'), isFalse);
    });

    testWidgets('invoice starts on the default method, not cash', (
      tester,
    ) async {
      await tester.pumpWidget(app(const InvoiceScreen()));
      await settle(tester);
      expect(selected(tester, 'بنكك'), isTrue);
      expect(selected(tester, 'نقداً'), isFalse);
    });

    testWidgets('purchase starts on the default method, not cash', (
      tester,
    ) async {
      await tester.pumpWidget(app(const PurchaseScreen()));
      await settle(tester);
      expect(selected(tester, 'بنكك'), isTrue);
      expect(selected(tester, 'نقداً'), isFalse);
    });
    testWidgets('record-payment sheet: default method and the half chip', (
      tester,
    ) async {
      final docId = await tester.runAsync(() async {
        final h = DatabaseHelper.instance;
        final business = (await h.getFirstBusiness())!;
        final cid = await h.insertContact(
          const Contact(name: 'Debtor', phone: '0911', type: 'customer'),
        );
        return DocumentService.createDocument(
          type: 'invoice',
          business: business,
          contact: (await h.getContactById(cid))!,
          items: const [
            DocumentItemInput(description: 'S', quantity: 1, price: 1000),
          ],
        );
      });
      await tester.pumpWidget(app(DocumentDetailScreen(documentId: docId!)));
      for (var i = 0; i < 4; i++) {
        await settle(tester);
      }
      await tester.tap(find.byType(FloatingActionButton).first);
      await settle(tester);
      expect(selected(tester, 'بنكك'), isTrue);
      await tester.tap(find.byKey(const ValueKey('pay_half')));
      await tester.pump();
      expect(find.text(NumberInput.formatForInput(500)), findsOneWidget);
    });

    // UX-1 X-08: credit sale without a customer is flagged on the field.
    testWidgets('credit invoice without customer: inline error', (
      tester,
    ) async {
      final l10n = AppLocalizations('ar');
      await tester.pumpWidget(app(const InvoiceScreen()));
      await settle(tester);
      await tester.enterText(
        find.widgetWithText(TextFormField, l10n.productName).first,
        'Item',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, l10n.itemPrice).first,
        '100',
      );
      await tester.pump();
      await tester.tap(find.text(l10n.unpaidStatus).first);
      await tester.pump();
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.saveInvoice).first,
      );
      await settle(tester);
      expect(find.text(l10n.customerRequiredForCreditSale), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      // Switching back to paid clears the message.
      await tester.tap(find.text(l10n.paidStatus).first);
      await tester.pump();
      expect(find.text(l10n.customerRequiredForCreditSale), findsNothing);
    });
  });
}
