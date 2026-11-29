// Regression: JournalWriter.reverseDocument must only reverse the journal
// entries that belong to the cancelled document. 'payment' journal entries
// are keyed by DOCUMENT id (upfront settlement) or by document_payments row id
// (standalone payment); matching on a bare id used to reverse an unrelated
// document's upfront settlement when ids collided.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';
import 'package:warqatek/utils/money_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late Business business;
  late int pid;
  final db = DatabaseHelper.instance;

  Future<Map<String, int>> journalBalances() async {
    final raw = await db.database;
    final rows = await raw.rawQuery(
      'SELECT account_code c, SUM(debit_minor) d, SUM(credit_minor) k '
      'FROM journal_lines GROUP BY account_code',
    );
    final out = <String, int>{};
    for (final r in rows) {
      final a = Accounts.byCode(r['c'] as String);
      final dr = (r['d'] as num).toInt(), cr = (r['k'] as num).toInt();
      out[a.code] = a.debitNormal ? dr - cr : cr - dr;
    }
    return out;
  }

  Future<void> expectParityWithDerivedLedger() async {
    final book = await LedgerService.load(currencyCode: 'SDG');
    final tb = AccountingReports.trialBalance(book.entries);
    final j = await journalBalances();
    for (final code in ['1110', '1120', '1130', '2110', '2120', '4100']) {
      final derived = tb.rows
          .where((r) => r.account.code == code)
          .map((r) => r.balance)
          .fold(0.0, (s, v) => s + v);
      expect(
        j[code] ?? 0,
        MoneyUtils.toMinorUnits(derived),
        reason: 'journal vs derived ledger mismatch on $code',
      );
    }
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await db.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('p0_collision');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await db.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '0912345678',
        address: 'a',
        taxRate: 0,
        currencyCode: 'SDG',
      ),
    );
    business = (await db.getFirstBusiness())!;
    pid = await ProductService.createProduct(
      name: 'p',
      salePrice: 100,
      purchasePrice: 60,
      stockQuantity: 100,
    );
  });

  tearDown(() async {
    await db.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  DocumentItemInput item(int q) => DocumentItemInput(
    description: 'p',
    quantity: q.toDouble(),
    price: 100,
    productId: pid,
  );

  test('cancelling invoice 1 (after a cancelled receipt) does not reverse the '
      'upfront payment of unrelated invoice 2', () async {
    final inv1 = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      items: [item(1)],
    );
    final inv2 = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      items: [item(2)],
      paid: 50,
      paymentMethod: 'cash',
    );
    final receipt = await DocumentService.recordPayment(
      documentId: inv1,
      amount: 40,
      paymentMethod: 'cash',
    );
    await DocumentService.cancelDocument(receipt);
    await expectParityWithDerivedLedger();

    await DocumentService.cancelDocument(inv1);

    // inv2 is untouched: still paid 50 in cash on the books.
    final d2 = (await db.getDocumentById(inv2))!;
    expect(d2.paid, 50.0);
    final j = await journalBalances();
    expect(j['1110'], 5000, reason: 'inv2 upfront cash must remain');
    expect(j['1130'], 15000, reason: 'inv2 receivable 200-50 must remain');
    await expectParityWithDerivedLedger();
  });

  test(
    'legacy standalone payment entry (payment-row key, unmarked) is not '
    'reversed by an unrelated document with the same id, but by its own',
    () async {
      final inv1 = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item(1)],
      );
      final inv2 = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item(2)],
      );
      // Simulate data written by the removed standalone recordPayment path:
      // payment row id 1 on inv2, journal entry keyed by that ROW id, no marker.
      final raw = await db.database;
      await raw.insert('document_payments', {
        'id': 1,
        'document_id': inv2,
        'amount': 50.0,
        'payment_method': 'cash',
        'date': DateTime.now().toIso8601String(),
        'payment_origin': 'receipt',
      });
      final e = await raw.insert('journal_entries', {
        'entry_no': 'JE-PAY-PAY-1-legacy',
        'effective_date': DateTime.now().toIso8601String(),
        'posted_at': DateTime.now().toIso8601String(),
        'source_type': 'payment',
        'source_id': 1,
        'revision': 1,
        'memo': 'Payment on invoice INV-00002',
        'origin': 'live',
      });
      await raw.insert('journal_lines', {
        'entry_id': e,
        'account_code': '1110',
        'debit_minor': 5000,
        'credit_minor': 0,
      });
      await raw.insert('journal_lines', {
        'entry_id': e,
        'account_code': '1130',
        'debit_minor': 0,
        'credit_minor': 5000,
      });
      await DatabaseHelper.ensureSettlementKindMarker(raw);
      expect(
        (await raw.query(
          'journal_entries',
          where: 'id = ?',
          whereArgs: [e],
        )).single['settlement_kind'],
        'standalone',
      );

      await DocumentService.cancelDocument(inv1);
      var j = await journalBalances();
      expect(j['1110'], 5000, reason: 'inv2 standalone payment must remain');

      await DocumentService.cancelDocument(inv2);
      j = await journalBalances();
      expect(j['1110'] ?? 0, 0, reason: 'own payment is reversed on cancel');
      expect(j['1130'] ?? 0, 0);
    },
  );

  for (final type in ['invoice', 'purchase']) {
    test('$type with upfront payment keeps its settlement in the journal when '
        'edited after a receipt/voucher was cancelled', () async {
      final id = await DocumentService.createDocument(
        type: type,
        business: business,
        items: [item(2)],
        paid: 100,
        paymentMethod: 'cash',
      );
      final linked = await DocumentService.recordPayment(
        documentId: id,
        amount: 50,
        paymentMethod: 'cash',
      );
      await DocumentService.cancelDocument(linked);
      await expectParityWithDerivedLedger();

      final d = (await db.getDocumentById(id))!;
      await DocumentService.updateDocument(
        documentId: id,
        type: type,
        business: business,
        items: [item(3)],
        paid: d.paid,
        paymentMethod: d.paymentMethod,
      );

      final j = await journalBalances();
      // Upfront 100 must still be settled in cash after the edit.
      if (type == 'invoice') {
        expect(j['1110'], 10000);
        expect(j['1130'], 20000); // 300 - 100
      } else {
        expect(j['1110'], -10000);
        expect(j['2110'], 20000);
      }
      await expectParityWithDerivedLedger();
    });
  }
}
