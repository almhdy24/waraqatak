import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/models/product.dart';
import 'package:warqatek/screens/home_screen.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/license_service.dart';
import 'package:warqatek/widgets/app_status_colors.dart';

/// UX-1 Phase 1: home screen polish (layout at 360 dp / 1.3x, Arabic).
class _NoOpHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _NoOpHttpClient();
}

class _NoOpHttpClient implements HttpClient {
  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = invocation.memberName.toString();
    if (name.contains('Url') ||
        name.contains('get') ||
        name.contains('post') ||
        name.contains('open')) {
      return Future<HttpClientRequest>.error(const SocketException('offline'));
    }
    return null;
  }
}

Future<void> _pumpHome(
  WidgetTester tester, {
  double scale = 1.3,
  String locale = 'ar',
  VoidCallback? onViewAllDocuments,
}) async {
  tester.view.physicalSize = const Size(360, 760);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('ar'), Locale('en')],
      locale: Locale(locale),
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(360, 760),
          textScaler: TextScaler.linear(scale),
        ),
        child: HomeScreen(onViewAllDocuments: onViewAllDocuments),
      ),
    ),
  );
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future.delayed(const Duration(milliseconds: 200)),
    );
  }
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  setUpAll(() async {
    HttpOverrides.global = _NoOpHttpOverrides();
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      'wq_device_id': 'test_mock_device_id_12345',
      'wq_device_model_cache': 'Test Model Android',
      'wq_license_key': 'TEST-LICENSE-KEY',
      'wq_license_status': 'active',
      'wq_license_type': 'perpetual',
    });
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await databaseFactory.setDatabasesPath(
      Directory.systemTemp.createTempSync('ux_home_all_').path,
    );
    await LicenseService.instance.checkEntitlement(force: true);
  });

  tearDownAll(() async {
    await DatabaseHelper.instance.closeDatabase();
  });

  setUp(() async {
    await DatabaseHelper.instance.closeDatabase();
    final dir = Directory.systemTemp.createTempSync('ux_home_');
    await databaseFactory.setDatabasesPath(dir.path);
    await DatabaseHelper.instance.insertBusiness(
      const Business(
        name: 'Home Biz',
        currencyCode: 'SDG',
        phone: '0123456789',
        address: 'Khartoum',
        ownerName: 'Owner',
      ),
    );
  });

  Future<void> addProducts(int n, {double stock = 10}) async {
    for (var i = 0; i < n; i++) {
      await DatabaseHelper.instance.insertProduct(
        Product(
          name: 'P$i',
          salePrice: 100,
          purchasePrice: 80,
          stockQuantity: stock,
        ),
      );
    }
  }

  testWidgets('first launch offers an optional offline tour before setup', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await DatabaseHelper.instance.closeDatabase();
      final fresh = Directory.systemTemp.createTempSync('market_first_launch_');
      await databaseFactory.setDatabasesPath(fresh.path);
      expect(await DatabaseHelper.instance.getFirstBusiness(), isNull);
    });
    await _pumpHome(tester);
    final strings = AppLocalizations.of(
      tester.element(find.byType(HomeScreen)),
    );
    expect(find.text(strings.setupBusiness), findsOneWidget);
    expect(find.text(strings.tourCash), findsNothing);
    await tester.tap(find.text(strings.tourTitle));
    await tester.pumpAndSettle();
    for (final text in [
      strings.tourCatalog,
      strings.tourCash,
      strings.tourCredit,
      strings.tourBackup,
    ]) {
      expect(find.text(text), findsOneWidget);
    }
    await tester.tap(find.text(strings.tourTitle));
    await tester.pumpAndSettle();
    expect(find.text(strings.tourCash), findsNothing);
    expect(find.text(strings.setupBusiness), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('inventory card: icon and title do not overlap, Arabic plural', (
    tester,
  ) async {
    await tester.runAsync(() => addProducts(1));
    await _pumpHome(tester);
    expect(tester.takeException(), isNull);

    final card = find.byKey(const ValueKey('home_inventory_card'));
    expect(card, findsOneWidget);
    expect(find.text('منتج واحد يتم متابعة مخزونه'), findsOneWidget);

    final icon = tester.getRect(
      find.descendant(
        of: card,
        matching: find.byIcon(Icons.warehouse_outlined),
      ),
    );
    final title = tester.getRect(find.text('ملخص المخزون'));
    expect(icon.overlaps(title), isFalse);
    // RTL: the icon sits at the start (right) of the title.
    expect(icon.left, greaterThanOrEqualTo(title.right));
  });

  testWidgets('inventory card: 12 products use the many form', (tester) async {
    await tester.runAsync(() => addProducts(12));
    await _pumpHome(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('12 منتجاً تتم متابعة مخزونها'), findsOneWidget);
  });

  Future<void> addUnpaidInvoice() async {
    final db = DatabaseHelper.instance;
    final business = (await db.getFirstBusiness())!;
    final customerId = await db.insertContact(
      const Contact(name: 'Ali', phone: '0912345678', type: 'customer'),
    );
    await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      contact: (await db.getContactById(customerId))!,
      items: const [
        DocumentItemInput(description: 'Service', quantity: 1, price: 1000),
      ],
    );
  }

  Color iconColorIn(WidgetTester tester, Key key) {
    final icons = tester.widgetList<Icon>(
      find.descendant(of: find.byKey(key), matching: find.byType(Icon)),
    );
    return icons.first.color!;
  }

  testWidgets('new invoice FAB is shown and never covers the last block', (
    tester,
  ) async {
    await _pumpHome(tester);
    expect(tester.takeException(), isNull);
    final fab = find.byKey(const ValueKey('home_new_invoice_fab'));
    expect(fab, findsOneWidget);
    expect(
      find.descendant(of: fab, matching: find.text('فاتورة جديدة')),
      findsOneWidget,
    );
    // The old tonal invoice button in the top row is gone (one entry point).
    expect(find.text('فاتورة جديدة'), findsNWidgets(2)); // FAB + empty state
    await tester.drag(
      find.byType(SingleChildScrollView).first,
      const Offset(0, -3000),
    );
    await tester.pumpAndSettle();
    final emptyAction = find.descendant(
      of: find.byType(SingleChildScrollView).first,
      matching: find.text('فاتورة جديدة'),
    );
    expect(
      tester.getRect(emptyAction).bottom,
      lessThanOrEqualTo(tester.getRect(fab).top),
    );
  });

  testWidgets(
    'reports / shifts / cheques: one row of equal tiles, no app-bar chart',
    (tester) async {
      await _pumpHome(tester);
      expect(tester.takeException(), isNull);
      final row = find.byKey(const ValueKey('home_shortcuts_row'));
      expect(row, findsOneWidget);
      final labels = ['التقارير', 'ورديات الصندوق', 'الشيكات الآجلة'];
      final rects = [
        for (final l in labels)
          tester.getRect(
            find
                .ancestor(
                  of: find.descendant(of: row, matching: find.text(l)),
                  matching: find.byType(InkWell),
                )
                .first,
          ),
      ];
      for (final r in rects) {
        expect(r.height, greaterThanOrEqualTo(48));
        expect(r.width, closeTo(rects.first.width, 0.5));
        expect(r.top, closeTo(rects.first.top, 0.5));
      }
      expect(
        find.byType(OutlinedButton).evaluate().length,
        1,
      ); // other doc only
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byIcon(Icons.bar_chart_rounded),
        ),
        findsNothing,
      );
    },
  );

  testWidgets('zero balances are neutral', (tester) async {
    await _pumpHome(tester);
    final ctx = tester.element(find.byType(HomeScreen));
    final neutral = AppStatusColors.fg(ctx, AppStatus.neutral);
    expect(
      iconColorIn(tester, const ValueKey('home_receivable_card')),
      neutral,
    );
    expect(iconColorIn(tester, const ValueKey('home_payable_card')), neutral);
  });

  testWidgets('money owed to you is shown in the positive tone, never red', (
    tester,
  ) async {
    await tester.runAsync(addUnpaidInvoice);
    await _pumpHome(tester);
    expect(tester.takeException(), isNull);
    final ctx = tester.element(find.byType(HomeScreen));
    final c = iconColorIn(tester, const ValueKey('home_receivable_card'));
    expect(c, AppStatusColors.fg(ctx, AppStatus.success));
    expect(c, isNot(Theme.of(ctx).colorScheme.error));
  });

  testWidgets('recent documents: no count bubble, view-all opens Documents', (
    tester,
  ) async {
    await tester.runAsync(addUnpaidInvoice);
    var opened = 0;
    await _pumpHome(tester, onViewAllDocuments: () => opened++);
    expect(tester.takeException(), isNull);
    final header = find.byKey(const ValueKey('home_recent_header'));
    expect(find.descendant(of: header, matching: find.text('1')), findsNothing);
    final viewAll = find.descendant(
      of: header,
      matching: find.text('عرض الكل'),
    );
    expect(viewAll, findsOneWidget);
    await tester.ensureVisible(viewAll);
    await tester.tap(viewAll);
    expect(opened, 1);
  });

  testWidgets('alerts card: count on the bell, title w600', (tester) async {
    await tester.runAsync(
      () => DatabaseHelper.instance.insertProduct(
        const Product(
          name: 'Low',
          salePrice: 10,
          purchasePrice: 5,
          stockQuantity: 1,
          minStock: 5,
        ),
      ),
    );
    await _pumpHome(tester);
    // Alerts are computed after the dashboard: a chain of small queries,
    // each needing real time plus a pump.
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
    final card = find.byKey(const ValueKey('home_alerts_card'));
    expect(card, findsOneWidget);
    final badge = tester.widget<Badge>(
      find.byKey(const ValueKey('home_alerts_badge')),
    );
    expect(badge.isLabelVisible, isTrue);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('home_alerts_badge')),
        matching: find.text('1'),
      ),
      findsOneWidget,
    );
    final title = tester.widget<Text>(find.text('تنبيهات العمل'));
    expect(title.style?.fontWeight, FontWeight.w600);
  });

  testWidgets('KPI cards stack on a narrow phone with large text', (
    tester,
  ) async {
    await _pumpHome(tester);
    final r = tester.getRect(
      find.byKey(const ValueKey('home_receivable_card')),
    );
    final p = tester.getRect(find.byKey(const ValueKey('home_payable_card')));
    expect(p.top, greaterThan(r.bottom - 0.5));
  });

  testWidgets('KPI cards stay two per row at normal text size', (tester) async {
    await _pumpHome(tester, scale: 1.0);
    final r = tester.getRect(
      find.byKey(const ValueKey('home_receivable_card')),
    );
    final p = tester.getRect(find.byKey(const ValueKey('home_payable_card')));
    expect(p.top, closeTo(r.top, 0.5));
  });

  // UX-1 X-03: only entry points the user may complete.
  group('entry points follow permissions', () {
    final user = AppUser(
      id: 'u-test',
      workspaceId: 'w',
      username: 'u',
      displayName: 'U',
      roleId: 'role-custom',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    tearDown(() => SessionManager.instance.resetForTesting());

    testWidgets('receipt-only user: no quick sale, sheet shows receipts', (
      tester,
    ) async {
      SessionManager.instance.setSessionForTesting(
        user,
        permissions: {PermissionRegistry.vouchersCreate},
      );
      await _pumpHome(tester, scale: 1.0);
      expect(find.byKey(const ValueKey('home_quick_sale')), findsNothing);
      final other = find.byKey(const ValueKey('home_other_document'));
      expect(other, findsOneWidget);
      await tester.tap(other);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.call_received), findsOneWidget);
      expect(find.byIcon(Icons.shopping_cart_outlined), findsNothing);
      expect(find.byIcon(Icons.request_quote_outlined), findsNothing);
    });

    testWidgets('no create permission: neither button', (tester) async {
      SessionManager.instance.setSessionForTesting(user);
      await _pumpHome(tester, scale: 1.0);
      expect(find.byKey(const ValueKey('home_quick_sale')), findsNothing);
      expect(find.byKey(const ValueKey('home_other_document')), findsNothing);
    });
  });
}
