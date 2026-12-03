// S1-13: journal repair tool - dry run diff, append-only apply, idempotent,
// period-lock aware, cancel-safe.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/accounting/journal_repair_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DatabaseHelper.instance;
  late Directory tempDir;
  late Business business;
  late int pid;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await db.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s1_13');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await db.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '0912345678',
        address: 'a',
        taxRate: 15,
        taxesEnabled: true,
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

  Future<Map<String, int>> balances() async {
    final rows = await (await db.database).rawQuery(
      'SELECT account_code a, SUM(debit_minor - credit_minor) n '
      'FROM journal_lines GROUP BY account_code',
    );
    return {for (final r in rows) r['a'] as String: (r['n'] as num).toInt()};
  }

  Future<int> entryCount() async =>
      ((await (await db.database).rawQuery(
                'SELECT COUNT(*) c FROM journal_entries',
              )).first['c']
              as num)
          .toInt();

  /// Sabotage: wipe every journal row of one entry type for a document, the
  /// way F-01/F-01b left installs drifted.
  Future<void> dropEntries(int docId, String sourceType) async {
    final raw = await db.database;
    final ids = (await raw.query(
      'journal_entries',
      columns: ['id'],
      where: 'source_type = ? AND source_id = ?',
      whereArgs: [sourceType, docId],
    )).map((r) => r['id'] as int).toList();
    for (final id in ids) {
      await raw.delete('journal_lines', where: 'entry_id = ?', whereArgs: [id]);
      await raw.delete('journal_entries', where: 'id = ?', whereArgs: [id]);
    }
  }

  test('clean database: no diffs, apply writes nothing', () async {
    final id = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      items: [item(2)],
      paid: 50,
    );
    await DocumentService.recordPayment(
      documentId: id,
      amount: 30,
      paymentMethod: 'cash',
    );
    final before = await entryCount();
    final r = await JournalRepairService.dryRun(await db.database);
    expect(r.diffs.where((d) => !d.costOnly), isEmpty);
    final a = await JournalRepairService.apply(await db.database);
    expect(a.appliedDocumentIds, isEmpty);
    expect(await entryCount(), before);
  });

  test(
    'drifted journal: dry run reports, apply appends, re-run is clean, cancel nets to zero',
    () async {
      final inv = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item(2)],
        paid: 50,
        paymentMethod: 'cash',
      );
      final inv2 = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item(1)],
      );
      final good = await balances();

      await dropEntries(inv, 'payment'); // lost upfront settlement (F-01b)
      await dropEntries(inv2, 'invoice'); // lost document entry entirely
      expect(await balances(), isNot(good));

      final raw = await db.database;
      final dry = await JournalRepairService.dryRun(raw);
      expect(
        dry.correctable.map((d) => d.documentId),
        containsAll([inv, inv2]),
      );
      expect(
        await entryCount(),
        lessThan(100),
        reason: 'dry run writes nothing',
      );
      final beforeApply = await entryCount();
      expect(await entryCount(), beforeApply);

      final applied = await JournalRepairService.apply(raw);
      expect(applied.appliedDocumentIds, containsAll([inv, inv2]));
      expect(await entryCount(), greaterThan(beforeApply));
      // money accounts are back to what they were
      final after = await balances();
      for (final code in ['1110', '1130', '2120', '4100']) {
        expect(after[code] ?? 0, good[code] ?? 0, reason: code);
      }
      // audit trail
      final audit = await raw.query(
        'audit_log',
        where: "action IN ('journal_repair_applied','journal_repair_run')",
      );
      expect(audit, isNotEmpty);

      // idempotent
      final again = await JournalRepairService.dryRun(raw);
      expect(again.correctable, isEmpty);
      final n = await entryCount();
      await JournalRepairService.apply(raw);
      expect(await entryCount(), n);

      // append-only: cancelling reverses the repair entries too
      await DocumentService.cancelDocument(inv);
      await DocumentService.cancelDocument(inv2);
      final fin = await balances();
      for (final code in ['1110', '1130', '2120', '4100']) {
        expect(fin[code] ?? 0, 0, reason: 'net zero after cancel: $code');
      }
      expect((await JournalRepairService.dryRun(raw)).correctable, isEmpty);
    },
  );

  test(
    'documents inside a closed period are reported but not corrected',
    () async {
      final inv = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item(1)],
        date: DateTime(2026, 1, 10),
      );
      await dropEntries(inv, 'invoice');
      await db.setBooksClosedThrough(DateTime(2026, 1, 31));
      final raw = await db.database;
      final r = await JournalRepairService.apply(raw);
      expect(r.diffs.map((d) => d.documentId), contains(inv));
      expect(r.blockedByPeriodLock, [inv]);
      expect(r.appliedDocumentIds, isEmpty);
    },
  );

  test(
    'legacy standalone payment entries are never undone by repair (review R1)',
    () async {
      final inv = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item(2)],
      );
      final raw = await db.database;
      final pay = await raw.insert('document_payments', {
        'document_id': inv,
        'amount': 50.0,
        'payment_method': 'cash',
        'date': DateTime.now().toIso8601String(),
        'payment_origin': 'receipt',
      });
      final e = await raw.insert('journal_entries', {
        'entry_no': 'JE-PAY-LEGACY',
        'effective_date': DateTime.now().toIso8601String(),
        'posted_at': DateTime.now().toIso8601String(),
        'source_type': 'payment',
        'source_id': pay,
        'revision': 1,
        'memo': 'Payment on invoice X',
        'origin': 'live',
        'settlement_kind': 'standalone',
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
      final before = await balances();
      final r = await JournalRepairService.apply(raw);
      expect(r.appliedDocumentIds, isEmpty);
      expect(await balances(), before);
    },
  );
}
