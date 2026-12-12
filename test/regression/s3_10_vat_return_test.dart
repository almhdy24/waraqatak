// S2-15: net-of-returns dashboard / period / VAT totals behind the
// (S3-10 copy of the S2-15 setup) `returns_in_reports_enabled` (deferred from D-S2-R2).
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/business_reporting_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/accounting/vat_return_service.dart';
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

  test('VAT return from the books: output/input, returns shown and netted '
      'only when returns_in_reports_enabled, manual adjustments, matches '
      'the VAT report and both books', () async {
    await helper.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '0912345678',
        address: 'a',
        taxRate: 10,
        taxesEnabled: true,
        pricesIncludeTax: false,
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
    final cust = (await helper.getContactById(
      await helper.insertContact(const Contact(name: 'c', type: 'customer')),
    ))!;
    final sup = (await helper.getContactById(
      await helper.insertContact(const Contact(name: 's', type: 'supplier')),
    ))!;
    final now = DateTime.now();
    Future<int> make(String type, Contact c, double price) =>
        DocumentService.createDocument(
          type: type,
          business: business,
          contact: c,
          items: [
            DocumentItemInput(
              description: 'p',
              quantity: 5,
              price: price,
              productId: pid,
              taxable: true,
            ),
          ],
          date: now,
        );
    final inv = await make('invoice', cust, 100); // 500 + 50 VAT
    final pur = await make('purchase', sup, 50); // 250 + 25 VAT
    final cancelled = await make('invoice', cust, 100);
    await DocumentService.cancelDocument(cancelled);
    Future<int> itemOf(int doc) async =>
        (await db.query(
              'document_items',
              where: 'document_id = ?',
              whereArgs: [doc],
            )).first['id']
            as int;
    await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: inv,
      lines: [ReturnLineInput(originalItemId: await itemOf(inv), quantity: 1)],
      date: now,
    ); // VAT 10
    await DocumentService.createReturn(
      type: DocumentTypes.purchaseReturn,
      originalDocumentId: pur,
      lines: [ReturnLineInput(originalItemId: await itemOf(pur), quantity: 2)],
      date: now,
    ); // VAT 10
    // VAT settlement paid to the tax office (manual entry).
    await ManualJournalService.post(
      date: now,
      memo: 'vat paid',
      lines: const [
        ManualLineInput('2120', debit: 3),
        ManualLineInput('1110', credit: 3),
      ],
    );
    final from = DateTime(now.year, now.month, now.day);

    Future<void> check(bool netted) async {
      for (final derived in [true, false]) {
        final book = await LedgerService.load(
          forceDerived: derived,
          forcePersisted: !derived,
        );
        final r = VatReturnService.compute(
          book.entries,
          from: from,
          to: from,
          currencyCode: 'SDG',
          returnsNetted: netted,
        );
        expect(
          [
            r.outputTaxMinor,
            r.inputTaxMinor,
            r.salesReturnTaxMinor,
            r.purchaseReturnTaxMinor,
            r.otherAdjustmentsMinor,
            r.bookNetChangeMinor,
          ],
          [5000, 2500, 1000, 1000, -300, 5000 - 2500 - 1000 + 1000 - 300],
          reason: 'derived=$derived',
        );
        expect(
          r.netPayableMinor,
          netted ? r.bookNetChangeMinor : 5000 - 2500 - 300,
        );
      }
      final live = await VatReturnService.load(from: from, to: from);
      expect(live.returnsNetted, netted);
      // Same output/input as the VAT report with the same flag.
      final vat = await BusinessReportingService.instance.getTaxDiscountSummary(
        from: from,
        to: from.add(const Duration(days: 1)),
      );
      expect(
        vat.salesTaxCollected * 100,
        live.outputTaxMinor - (netted ? live.salesReturnTaxMinor : 0),
      );
      expect(
        vat.purchaseTaxPaid * 100,
        live.inputTaxMinor - (netted ? live.purchaseReturnTaxMinor : 0),
      );
    }

    await check(false);
    await helper.setReturnsInReports(true);
    await check(true);
    // Nothing outside the period.
    final empty = await VatReturnService.load(
      from: from.add(const Duration(days: 1)),
      to: from.add(const Duration(days: 30)),
    );
    expect(empty.bookNetChangeMinor, 0);
  });
}
