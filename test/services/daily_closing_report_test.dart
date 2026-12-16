import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/date_range_filter.dart';
import 'package:warqatek/models/document_status.dart';
import 'package:warqatek/screens/reports/daily_closing_report_screen.dart';
import 'package:warqatek/screens/reports/reports_date_scope.dart';
import 'package:warqatek/services/access/access_seeder.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/business_reporting_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir = Directory.systemTemp.createTempSync('daily_closing_test');
    await databaseFactory.setDatabasesPath(tempDir.path);
    final db = DatabaseHelper.instance;
    await db.insertBusiness(
      const Business(
        name: 'متجر الخرطوم التجاري',
        ownerName: 'المالك',
        phone: '0912345678',
        address: 'الخرطوم',
        currencyCode: 'SDG',
      ),
    );
  });

  tearDownAll(() async {
    try {
      await DatabaseHelper.instance.closeDatabase();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    } catch (_) {}
  });

  test(
    'Daily closing summary aggregates sales, collections, and debt properly',
    () async {
      final db = DatabaseHelper.instance;
      final rawDb = await db.database;
      final now = DateTime(2026, 11, 23, 14, 0);
      final yesterday = DateTime(2026, 11, 22, 10, 0);

      // 1. Prior sales invoice created yesterday with remaining credit balance
      final priorInvId = await rawDb.insert('documents', {
        'type': 'invoice',
        'document_number': 'INV-PRIOR-1',
        'date': yesterday.toIso8601String(),
        'subtotal': 10000.0,
        'discount': 0.0,
        'tax_rate': 0.0,
        'tax_amount': 0.0,
        'total': 10000.0,
        'paid': 5000.0,
        'remaining': 5000.0,
        'status': DocumentStatus.issued,
        'currency_code': 'SDG',
      });

      // 2. Sales invoice created today
      final todayInvId = await rawDb.insert('documents', {
        'type': 'invoice',
        'document_number': 'INV-TODAY-1',
        'date': now.toIso8601String(),
        'subtotal': 20000.0,
        'discount': 2000.0,
        'tax_rate': 0.0,
        'tax_amount': 0.0,
        'total': 18000.0,
        'paid': 10000.0,
        'remaining': 8000.0,
        'status': DocumentStatus.issued,
        'currency_code': 'SDG',
      });

      // 3. Cancelled sales invoice today
      await rawDb.insert('documents', {
        'type': 'invoice',
        'document_number': 'INV-CANCELLED-1',
        'date': now.toIso8601String(),
        'subtotal': 5000.0,
        'discount': 0.0,
        'tax_rate': 0.0,
        'tax_amount': 0.0,
        'total': 5000.0,
        'paid': 0.0,
        'remaining': 5000.0,
        'status': DocumentStatus.cancelled,
        'currency_code': 'SDG',
      });

      // 4. Payments received today:
      // 4a. 10000 cash on today's invoice
      await rawDb.insert('document_payments', {
        'document_id': todayInvId,
        'amount': 10000.0,
        'payment_method': 'cash',
        'date': now.toIso8601String(),
      });

      // 4b. 5000 bankak collecting debt on yesterday's prior invoice
      await rawDb.insert('document_payments', {
        'document_id': priorInvId,
        'amount': 5000.0,
        'payment_method': 'bankak',
        'date': now.toIso8601String(),
      });

      // 5. Expense voucher today (3000 cash)
      await rawDb.insert('documents', {
        'type': 'expense_voucher',
        'document_number': 'EXP-1',
        'date': now.toIso8601String(),
        'subtotal': 3000.0,
        'discount': 0.0,
        'tax_rate': 0.0,
        'tax_amount': 0.0,
        'total': 3000.0,
        'paid': 3000.0,
        'remaining': 0.0,
        'payment_method': 'cash',
        'status': DocumentStatus.issued,
        'currency_code': 'SDG',
      });

      final from = DateTime(2026, 11, 23, 0, 0);
      final to = DateTime(2026, 11, 23, 23, 59, 59);

      final summary = await BusinessReportingService.instance
          .getDailyClosingSummary(from: from, to: to);

      // Verify Sales
      expect(summary.invoiceCount, equals(1));
      expect(summary.cancelledInvoiceCount, equals(1));
      expect(summary.grossSales, equals(20000.0));
      expect(summary.totalDiscounts, equals(2000.0));
      expect(summary.netSales, equals(18000.0));
      expect(summary.creditSales, equals(8000.0));

      // Verify Collections
      expect(summary.totalCollected, equals(15000.0));
      expect(summary.collectionsByMethod['cash'], equals(10000.0));
      expect(summary.collectionsByMethod['bankak'], equals(5000.0));
      expect(summary.customerDebtCollected, equals(5000.0));

      // Verify Outflows
      expect(summary.expenseVouchers, equals(3000.0));
      expect(summary.totalDisbursed, equals(3000.0));
      expect(summary.disbursementsByMethod['cash'], equals(3000.0));

      // Verify Net Cash in drawer
      expect(summary.netCashCollected, equals(7000.0)); // 10000 in - 3000 out
      expect(summary.hasLegacyForeignCurrency, isFalse);
    },
  );

  test(
    'Daily closing excludes legacy foreign currency (USD) documents and sets hasLegacyForeignCurrency',
    () async {
      final db = DatabaseHelper.instance;
      final rawDb = await db.database;
      final now = DateTime(2026, 11, 23, 15, 0);

      // Clean documents
      await rawDb.delete('document_payments');
      await rawDb.delete('documents');

      // 1. Base SDG invoice
      final sdgInvId = await rawDb.insert('documents', {
        'type': 'invoice',
        'document_number': 'INV-SDG-1',
        'date': now.toIso8601String(),
        'subtotal': 10000.0,
        'discount': 0.0,
        'tax_rate': 0.0,
        'tax_amount': 0.0,
        'total': 10000.0,
        'paid': 10000.0,
        'remaining': 0.0,
        'status': DocumentStatus.issued,
        'currency_code': 'SDG',
      });
      await rawDb.insert('document_payments', {
        'document_id': sdgInvId,
        'amount': 10000.0,
        'payment_method': 'cash',
        'date': now.toIso8601String(),
      });

      // 2. Legacy USD invoice (should be excluded from amounts, but detected by flag)
      final usdInvId = await rawDb.insert('documents', {
        'type': 'invoice',
        'document_number': 'INV-USD-1',
        'date': now.toIso8601String(),
        'subtotal': 500.0,
        'discount': 0.0,
        'tax_rate': 0.0,
        'tax_amount': 0.0,
        'total': 500.0,
        'paid': 500.0,
        'remaining': 0.0,
        'status': DocumentStatus.issued,
        'currency_code': 'USD',
      });
      await rawDb.insert('document_payments', {
        'document_id': usdInvId,
        'amount': 500.0,
        'payment_method': 'cash',
        'date': now.toIso8601String(),
      });

      final from = DateTime(2026, 11, 23, 0, 0);
      final to = DateTime(2026, 11, 23, 23, 59, 59);

      final summary = await BusinessReportingService.instance
          .getDailyClosingSummary(from: from, to: to);

      // USD invoice is excluded from amounts
      expect(summary.invoiceCount, equals(1));
      expect(summary.grossSales, equals(10000.0));
      expect(summary.totalCollected, equals(10000.0));

      // Legacy foreign currency is flagged
      expect(summary.hasLegacyForeignCurrency, isTrue);
    },
  );

  testWidgets(
    'closing omits partial cash figures for a salesperson and balances for the owner',
    (tester) async {
      final date = DateTime(2027, 5, 14, 12);
      final ranges = ReportsDateNotifier.instance;
      final previous = ranges.range;
      addTearDown(() {
        SessionManager.instance.resetForTesting();
        ranges.update(previous);
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 1500);
      ranges.update(DateRangeFilter.custom(date, date));
      await tester.runAsync(() async {
        final raw = await DatabaseHelper.instance.database;
        for (final (type, amount) in [
          ('invoice', 50.0),
          ('expense_voucher', 20.0),
        ]) {
          final id = await raw.insert('documents', {
            'type': type,
            'document_number': 'CLOSING-$type',
            'date': date.toIso8601String(),
            'subtotal': amount,
            'discount': 0.0,
            'tax_rate': 0.0,
            'tax_amount': 0.0,
            'total': amount,
            'paid': amount,
            'remaining': 0.0,
            'payment_method': 'cash',
            'status': DocumentStatus.issued,
            'currency_code': 'SDG',
          });
          if (type == 'invoice') {
            await raw.insert('document_payments', {
              'document_id': id,
              'amount': amount,
              'payment_method': 'cash',
              'date': date.toIso8601String(),
            });
          }
        }
      });
      final l10n = AppLocalizations('ar');
      Future<void> openClosing() async {
        await tester.pumpWidget(
          const MaterialApp(home: DailyClosingReportScreen()),
        );
        for (
          var i = 0;
          i < 60 && find.text(l10n.receivedPayments).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.text(l10n.receivedPayments), findsWidgets);
      }

      const role = AccessSeeder.roleTemplateSalesperson;
      SessionManager.instance.setSessionForTesting(
        AppUser(
          id: 'usr-cashier',
          workspaceId: 'ws-default',
          roleId: role,
          username: 'cashier',
          displayName: 'Cashier',
          isOwner: false,
          isActive: true,
          createdAt: date,
          updatedAt: date,
        ),
        permissions: AccessSeeder.getPermissionsForTemplate(role),
      );
      await openClosing();
      expect(find.text(l10n.cashReconciliationUnavailable), findsOneWidget);
      expect(find.text(l10n.expectedCash), findsNothing);
      expect(find.text(l10n.cashDrawerReconciliation), findsNothing);
      expect(find.text(l10n.totalOutflows), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      SessionManager.instance.resetForTesting();
      await openClosing();
      expect(find.text(l10n.cashReconciliationUnavailable), findsNothing);
      expect(find.text(l10n.cashDrawerReconciliation), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '100');
      await tester.pump();
      await tester.enterText(find.byType(TextField).last, '130');
      await tester.pump();
      expect(find.text('130 SDG'), findsWidgets);
      expect(find.text(l10n.cashVarianceBalanced), findsOneWidget);
      expect(find.text(l10n.cashVarianceDeficit), findsNothing);
    },
  );
}
