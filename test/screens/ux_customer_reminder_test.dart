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
import 'package:warqatek/screens/customer_detail_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/utils/payment_reminder.dart';

/// UX-1 C-03: «إرسال تذكير بالسداد» on the customer detail screen.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Contact debtor;
  late Contact settled;
  late Contact supplier;
  final launched = <Uri>[];
  final shared = <String>[];

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir = Directory.systemTemp.createTempSync('ux_reminder_test_');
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
    debtor = (await db.getContactById(
      await db.insertContact(
        const Contact(name: 'عميل آجل', phone: '0912345678', type: 'customer'),
      ),
    ))!;
    settled = (await db.getContactById(
      await db.insertContact(
        const Contact(name: 'عميل مسدد', phone: '0912345679', type: 'customer'),
      ),
    ))!;
    supplier = (await db.getContactById(
      await db.insertContact(
        const Contact(name: 'مورد', phone: '0912345670', type: 'supplier'),
      ),
    ))!;
    await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      items: [
        const DocumentItemInput(
          description: 'بضاعة',
          quantity: 1,
          price: 3500,
          taxable: false,
        ),
      ],
      paid: 0,
      contact: debtor,
    );
    PaymentReminder.launcher = (uri) async {
      launched.add(uri);
      return true;
    };
    PaymentReminder.share = (text) async => shared.add(text);
  });

  tearDownAll(() async {
    await DatabaseHelper.instance.closeDatabase();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> open(WidgetTester tester, Contact c) async {
    tester.view.physicalSize = const Size(360, 1400);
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
          home: CustomerDetailScreen(contact: c),
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  final reminder = find.byKey(const ValueKey('contact_send_reminder'));

  testWidgets('debtor: reminder opens WhatsApp with the balance text', (
    tester,
  ) async {
    await open(tester, debtor);
    expect(reminder, findsOneWidget);
    expect(find.text(AppLocalizations('ar').sendPaymentReminder), findsOne);
    await tester.ensureVisible(reminder);
    await tester.tap(reminder);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    expect(launched, hasLength(1));
    expect(launched.single.host, 'wa.me');
    expect(launched.single.path, '/249912345678');
    final text = launched.single.queryParameters['text']!;
    expect(text, contains('عميل آجل'));
    expect(text, contains('3,500'));
    expect(shared, isEmpty);
  });

  testWidgets('settled customer and supplier: no reminder', (tester) async {
    await open(tester, settled);
    expect(reminder, findsNothing);
    await open(tester, supplier);
    expect(reminder, findsNothing);
  });

  test('no usable phone: falls back to the share sheet', () async {
    launched.clear();
    shared.clear();
    await PaymentReminder.send(text: 'x', phone: null);
    expect(launched, isEmpty);
    expect(shared, ['x']);
  });
}
