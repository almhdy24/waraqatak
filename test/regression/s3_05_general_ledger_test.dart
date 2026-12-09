// S3-05: general ledger drill-down (contact filter, journal contact ids,
// link-through, CSV via FormatUtils), same figures in journal and derived.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/screens/reports/accounting_screen.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
import 'package:warqatek/services/document_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Business business;
  late int a;
  late int b;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s305');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_05');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await helper.database;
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
    business = (await helper.getFirstBusiness())!;
    a = await helper.insertContact(const Contact(name: 'A', type: 'customer'));
    b = await helper.insertContact(const Contact(name: 'B', type: 'customer'));
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    Accounts.setChart(const []);
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> invoice(int contact, double price, double paid, DateTime d) async =>
      DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [DocumentItemInput(description: 's', quantity: 1, price: price)],
        discount: 0,
        paid: paid,
        paymentMethod: 'cash',
        date: d,
        contact: await helper.getContactById(contact),
      );

  test('per-contact ledger with opening and running balance is identical '
      'from the journal and the derived ledger', () async {
    final now = DateTime.now();
    final old = now.subtract(const Duration(days: 40));
    final inv1 = await invoice(a, 100, 0, old);
    await invoice(b, 70, 0, old);
    await invoice(a, 50, 20, now);
    await DocumentService.recordPayment(documentId: inv1, amount: 30);

    final from = DateTime(now.year, now.month, now.day)
        .subtract(const Duration(days: 5));
    for (final persisted in [false, true]) {
      final book = await LedgerService.load(
        forceDerived: !persisted,
        forcePersisted: persisted,
      );
      final gl = AccountingReports.generalLedger(
        book.entries,
        Accounts.receivables,
        from: from,
        contactId: a,
      );
      expect(gl.openingBalance, 100, reason: 'persisted=$persisted');
      expect(gl.closingBalance, 100, reason: 'persisted=$persisted');
      expect(
        gl.lines.map((l) => l.runningBalance).toList(),
        [150, 130, 100],
        reason: 'persisted=$persisted',
      );
      expect(
        GeneralLedger.contactsOf(book.entries, Accounts.receivables),
        {a, b},
        reason: 'persisted=$persisted',
      );
      final all = AccountingReports.generalLedger(
        book.entries,
        Accounts.receivables,
      );
      expect(all.closingBalance, 170, reason: 'persisted=$persisted');
      // Link-through: invoice lines open their document.
      expect(gl.lines.first.entry.linkedDocumentId, isNotNull);
    }
  });

  test('CSV rows use FormatUtils (opening row, no grouping) and contact '
      'names; stock entries have no document link', () async {
    final now = DateTime.now();
    await invoice(a, 1234.5, 0, now);
    final book = await LedgerService.load(forceDerived: true);
    final gl = AccountingReports.generalLedger(
      book.entries,
      Accounts.receivables,
    );
    final (headers, rows) = ledgerCsvRows(
      gl,
      AppLocalizations('en'),
      contactNames: {a: 'A'},
    );
    expect(headers, hasLength(6));
    expect(rows.first.last, '0.00');
    expect(rows[1][2], 'A');
    expect(rows[1][3], '1234.50');
    expect(rows[1].last, '1234.50');
    final stock = JournalEntry(
      date: DateTime(2026),
      source: EntrySource.stockAdjustment,
      reference: 'x',
      documentId: 5,
      lines: [],
    );
    expect(stock.linkedDocumentId, isNull);
  });
}

