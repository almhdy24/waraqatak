// S2-15: net-of-returns dashboard / period / VAT totals behind the
// (S3-11 copy of the S2-15 setup) `returns_in_reports_enabled` (deferred from D-S2-R2).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/accounting/opening_balance_service.dart';
import 'package:warqatek/services/accounting/cash_flow_service.dart';
import 'package:warqatek/services/accounting/manual_journal_service.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s215');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_15');
    await databaseFactory.setDatabasesPath(tempDir.path);
    db = await helper.database;
  });

  tearDown(() async {
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test(
    'cash flow statement: direct lines by activity, non-cash rows and '
    'transfers excluded, opening + net change = closing, both books',
    () async {
      await helper.insertBusiness(
        const Business(
          name: 'x',
          ownerName: 'y',
          phone: '0912345678',
          address: 'a',
          taxRate: 0,
          currencyCode: 'SDG',
        ),
      );
      final business = (await helper.getFirstBusiness())!;
      final pid = await ProductService.createProduct(
        name: 'p',
        salePrice: 100,
        purchasePrice: 50,
        stockQuantity: 20,
      );
      final custId = await helper.insertContact(
        const Contact(name: 'c', type: 'customer'),
      );
      final cust = (await helper.getContactById(custId))!;
      final sup = (await helper.getContactById(
        await helper.insertContact(const Contact(name: 's', type: 'supplier')),
      ))!;
      final now = DateTime.now();
      final from = DateTime(now.year, now.month, now.day);
      // Before the period: opening cash 1000 (manual opening entry).
      await OpeningBalanceService.post(
        date: from.subtract(const Duration(days: 40)),
        money: {'1110': 1000},
      );
      Future<int> doc(
        String type,
        Contact c,
        double price,
        double paid, {
        String method = 'cash',
      }) => DocumentService.createDocument(
        type: type,
        business: business,
        contact: c,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: 1,
            price: price,
            productId: pid,
          ),
        ],
        paid: paid,
        paymentMethod: method,
        date: now,
      );
      await doc('invoice', cust, 100, 100); // +100 customers (cash)
      await doc('invoice', cust, 80, 0); // credit sale: non-cash
      await DocumentService.recordFifoPayment(
        contactId: custId,
        isCustomer: true,
        amount: 30,
        paymentMethod: 'cash',
      ); // +30 customers
      await doc('purchase', sup, 50, 50, method: 'bankak'); // -50 suppliers
      Future<int> voucher(String type, double a, {String? kind}) =>
          DocumentService.createDocument(
            type: type,
            business: business,
            items: const [],
            paid: a,
            paymentMethod: 'cash',
            date: now,
            equityKind: kind,
          );
      await voucher('expense_voucher', 7); // -7 expenses
      await voucher('expense_voucher', 40, kind: 'drawing'); // -40 financing
      await voucher('payment_receipt', 100, kind: 'contribution'); // +100
      await ManualJournalService.post(
        date: now,
        memo: 'transfer',
        lines: const [
          ManualLineInput('1120', debit: 20),
          ManualLineInput('1110', credit: 20),
        ],
      );

      Future<int> jbal(String code) async {
        final r = await db.rawQuery(
          'SELECT COALESCE(SUM(debit_minor - credit_minor), 0) b '
          'FROM journal_lines WHERE account_code = ?',
          [code],
        );
        return (r.first['b'] as num).toInt();
      }

      for (final derived in [true, false]) {
        final book = await LedgerService.load(
          forceDerived: derived,
          forcePersisted: !derived,
        );
        final s = CashFlowService.compute(
          book.entries,
          from: from,
          to: from,
          currencyCode: 'SDG',
        );
        expect(s.openingCashMinor, 100000, reason: 'derived=$derived');
        expect(s.line(CashFlowLine.customers), 13000);
        expect(s.line(CashFlowLine.suppliers), -5000);
        expect(s.line(CashFlowLine.expenses), -700);
        expect(s.line(CashFlowLine.financing), 6000);
        expect(s.line(CashFlowLine.openingBalances), 0);
        expect(s.line(CashFlowLine.otherOperating), 0);
        expect(s.netChangeMinor, 13000 - 5000 - 700 + 6000);
        expect(s.isReconciled, isTrue);
        expect(s.closingCashMinor, await jbal('1110') + await jbal('1120'));
      }
      final live = await CashFlowService.load(from: from, to: from);
      expect(live.isReconciled, isTrue);
      // Wider period including the opening entry: shown as opening balances.
      final wide = await CashFlowService.load(
        from: from.subtract(const Duration(days: 60)),
        to: from,
      );
      expect(wide.openingCashMinor, 0);
      expect(wide.line(CashFlowLine.openingBalances), 100000);
      expect(wide.isReconciled, isTrue);
    },
  );
}
