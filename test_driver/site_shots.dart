// Screenshot entry point for the Waraqatak website. NOT part of the app.
//
// Runs the real app widgets on a real emulator, driven by
// test_driver/site_shots_test.dart over flutter_driver:
//   flutter drive --target=test_driver/site_shots.dart \
//     --driver=test_driver/site_shots_test.dart
//
// Release safety: this file lives outside lib/, so `flutter build` of the app
// (target lib/main.dart) never compiles it, and it refuses to start in a
// release or profile build. test/guards/site_screenshots_guard_test.dart
// proves lib/ never imports it and never turns the Pro override on.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_driver/driver_extension.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;
import 'package:warqatek/core/theme_mode_scope.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/date_range_filter.dart';
import 'package:warqatek/screens/access/roles_screen.dart';
import 'package:warqatek/screens/access/users_list_screen.dart';
import 'package:warqatek/screens/customer_detail_screen.dart';
import 'package:warqatek/screens/document_detail_screen.dart';
import 'package:warqatek/screens/exchange_rates_screen.dart';
import 'package:warqatek/screens/inventory_screen.dart';
import 'package:warqatek/screens/invoice_screen.dart';
import 'package:warqatek/screens/main_shell.dart';
import 'package:warqatek/screens/quick_sale_screen.dart';
import 'package:warqatek/screens/reports/accounting_screen.dart';
import 'package:warqatek/screens/reports/sales_report_screen.dart';
import 'package:warqatek/services/access/access_admin_service.dart';
import 'package:warqatek/services/access/access_seeder.dart';
import 'package:warqatek/services/access/auth_service.dart';
import 'package:warqatek/services/access/recovery_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/access/user_session_scope.dart';
import 'package:warqatek/services/pdf_service.dart';
import 'package:warqatek/services/analytics/analytics_service.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/theme.dart';
import 'package:warqatek/utils/print_settings.dart';
import 'package:warqatek/utils/quick_sale_settings.dart';

import 'site_shots/demo_seed.dart';

DemoShop? _shop;
Map<String, dynamic>? _expected;

void main() {
  if (kReleaseMode || kProfileMode) {
    throw StateError('site screenshots harness runs in debug builds only');
  }
  enableFlutterDriverExtension(handler: (m) => _handle(m ?? ''));
  runApp(const _ShotHost());
}

Future<String> _handle(String m) async {
  try {
    final i = m.indexOf(':');
    final cmd = i < 0 ? m : m.substring(0, i);
    final arg = i < 0 ? '' : m.substring(i + 1);
    switch (cmd) {
      case 'load':
        _shop = DemoShop((jsonDecode(arg) as Map).cast<String, dynamic>());
        return 'ok';
      case 'expected':
        _expected = (jsonDecode(arg) as Map).cast<String, dynamic>();
        return 'ok';
      case 'init':
        await _freshDatabase();
        DemoShop.enablePro();
        // The first-run analytics notice is answered once on a real phone; mark it
        // as shown so it does not cover the screens. Consent stays off (default).
        await AnalyticsService.instance.markFirstRunNoticeShown();
        await _shop!.init();
        return 'ok ${_shop!.products.length} products';
      case 'day':
        return 'ok ${await _shop!.seedDay(int.parse(arg))} events';
      case 'verify':
        return jsonEncode({'mismatches': await _shop!.verify(_expected!), 'ids': _shop!.ids()});
      case 'staff':
        await _staff();
        return 'ok';
      case 'dbfile':
        // The seeded database itself, so the Windows build can open the same shop.
        await DatabaseHelper.instance.closeDatabase();
        final dir = await getDatabasesPath();
        final f = Directory(dir).listSync().whereType<File>().firstWhere((f) => f.path.endsWith('.db'));
        final bytes = f.readAsBytesSync();
        await DatabaseHelper.instance.database;
        return jsonEncode({'name': p.basename(f.path), 'base64': base64Encode(bytes)});
      case 'show':
        final w = await _build(arg);
        // Not awaited: the future completes only when the route is popped.
        unawaited(SessionManager.navigatorKey.currentState!.pushAndRemoveUntil(
          PageRouteBuilder<void>(
            pageBuilder: (_, __, ___) => w,
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
          ),
          (_) => false,
        ));
        await Future<void>.delayed(const Duration(milliseconds: 2500));
        return 'ok';
      default:
        return 'error: unknown command $cmd';
    }
  } catch (e, st) {
    return 'error: $e\n$st';
  }
}

Future<void> _freshDatabase() async {
  SessionManager.enableInactivityTimer = false;
  final prefs = await SharedPreferences.getInstance();
  await prefs.clear();
  await prefs.setString('language', 'ar');
  await DatabaseHelper.instance.closeDatabase();
  final dir = await getDatabasesPath();
  for (final f in Directory(dir).listSync()) {
    if (f is File && p.basename(f.path).contains('.db')) f.deleteSync();
  }
  await DatabaseHelper.instance.database;
  await SessionManager.instance.init();
  await QuickSaleSettings.instance.load(prefs);
}

Future<void> _staff() async {
  final db = await DatabaseHelper.instance.database;
  final s = (_shop!.json['staff'] as List).cast<Map<String, dynamic>>().first;
  // Demo credentials for a fictional shop on a throwaway emulator.
  await AuthService.instance.setPassword(AccessDao.ownerUserId, 'Demo-Owner-2026', executor: db);
  await RecoveryService.instance.saveRecoveryCode('DEMO-0000-0000-0000', executor: db);
  await SessionManager.instance.setMultiUserEnabled(true);
  await AccessAdminService.instance.createUser(
    username: s['username'] as String,
    displayName: s['displayName'] as String,
    roleId: AccessSeeder.roleTemplateSalesperson,
    password: 'Demo-Cashier-2026',
    pin: s['pin'] as String,
    actor: SessionManager.instance.currentUser,
    db: db,
  );
}

int _doc(String ref) => (_shop!.ids()['docs'] as Map)[ref] as int;

/// The demo shop's last 30 days, the same period the site's profit figure uses.
DateRangeFilter _period() {
  final pr = (_expected!['period'] as Map).cast<String, dynamic>();
  return DateRangeFilter.custom(
      DateTime.parse(pr['from'] as String), DateTime.parse(pr['to'] as String));
}

Future<Widget> _build(String name) async {
  final db = DatabaseHelper.instance;
  switch (name) {
    case 'home':
      return const MainShell();
    case 'quick_sale':
      return const QuickSaleScreen();
    case 'invoice_new':
      return const InvoiceScreen();
    case 'invoice':
      return DocumentDetailScreen(documentId: _doc('W1'));
    case 'invoice_print':
      final id = _doc('W1');
      final doc = (await db.getDocumentById(id))!;
      final bytes = await PdfService.generateDocumentPdf(
        doc: doc,
        business: (await db.getFirstBusiness())!,
        contact: doc.contactId == null ? null : await db.getContactById(doc.contactId!),
        items: await db.getDocumentItems(id),
        l10n: AppLocalizations('ar'),
        paperSize: PaperSize.a4,
      );
      return Scaffold(
        appBar: AppBar(title: Text(AppLocalizations('ar').previewPdf)),
        body: PdfPreview(
          build: (_) async => bytes,
          useActions: false,
          canChangePageFormat: false,
          canChangeOrientation: false,
          canDebug: false,
        ),
      );
    case 'customer':
      final key = (_expected!['topDebtor'] as Map)['key'] as String;
      return CustomerDetailScreen(contact: _shop!.contacts[key]!);
    case 'stock':
      return const InventoryScreen();
    case 'rates':
      return const ExchangeRatesScreen();
    case 'sales_report':
      return const SalesReportScreen();
    case 'income':
      return AccountingScreen(initialRange: _period());
    case 'staff':
      return const UsersListScreen();
    case 'roles':
      return const RolesScreen();
    default:
      throw ArgumentError('unknown screen $name');
  }
}

class _ShotHost extends StatelessWidget {
  const _ShotHost();

  @override
  Widget build(BuildContext context) {
    return UserSessionScope(
      notifier: SessionManager.instance,
      child: LanguageProvider(
        langCode: 'ar',
        onChangeLanguage: (_) async {},
        child: ThemeModeScope(
          themeMode: ThemeMode.light,
          onChangeThemeMode: (_) async {},
          child: MaterialApp(
              navigatorKey: SessionManager.navigatorKey,
              debugShowCheckedModeBanner: false,
              theme: AppTheme.lightTheme,
              darkTheme: AppTheme.darkTheme,
              themeMode: ThemeMode.light,
              locale: const Locale('ar'),
              supportedLocales: const [Locale('ar'), Locale('en')],
              localizationsDelegates: const [
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              // Same insets as the app's own builder (lib/main.dart _SystemInsets).
              builder: (context, child) => ColoredBox(
                color: Theme.of(context).colorScheme.surface,
                child: SafeArea(top: false, child: child!),
              ),
              home: const ColoredBox(color: Colors.white),
            ),
        ),
      ),
    );
  }
}
