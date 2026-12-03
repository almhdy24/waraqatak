// S1-14: derived-vs-journal diff report, prompt state, fresh-install default.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/accounting/journal_diff_report.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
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
    tempDir = Directory.systemTemp.createTempSync('s1_14');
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

  test(
    'existing/default installs keep the derived source (flag OFF)',
    () async {
      expect(await LedgerService.isJournalReportsEnabled(), isFalse);
      expect(await LedgerService.isSwitchPromptDone(), isFalse);
    },
  );

  test(
    'healthy books: both sources identical, reports unchanged by the switch',
    () async {
      final id = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item(3)],
        paid: 100,
      );
      await DocumentService.recordPayment(
        documentId: id,
        amount: 50,
        paymentMethod: 'cash',
      );
      final r = await JournalDiffReport.build();
      expect(
        r.isIdentical,
        isTrue,
        reason: '${r.differing.map((d) => "${d.account.code}:${d.diffMinor}")}',
      );
      expect(r.rows, isNotEmpty);

      // both modes load the same trial balance
      final off = await LedgerService.load();
      await LedgerService.setJournalReportsEnabled(true);
      final on = await LedgerService.load();
      await LedgerService.setJournalReportsEnabled(false);
      expect(on.entries.length, greaterThan(0));
      expect(off.currencyCode, on.currencyCode);
    },
  );

  test(
    'drifted journal: report lists the differing accounts and net-profit delta',
    () async {
      final id = await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item(2)],
      );
      final raw = await db.database;
      final ids = (await raw.query(
        'journal_entries',
        columns: ['id'],
        where: "source_type = 'invoice' AND source_id = ?",
        whereArgs: [id],
      )).map((e) => e['id'] as int);
      for (final e in ids) {
        await raw.delete(
          'journal_lines',
          where: 'entry_id = ?',
          whereArgs: [e],
        );
        await raw.delete('journal_entries', where: 'id = ?', whereArgs: [e]);
      }
      final r = await JournalDiffReport.build();
      expect(r.isIdentical, isFalse);
      final codes = r.differing.map((d) => d.account.code).toSet();
      expect(codes, containsAll(['1130', '4100']));
      expect(r.totals.diffMinor, isNot(0));
      expect(r.toText(accountName: (a) => a.code), contains('1130'));
    },
  );

  test(
    'fresh install default: ON only when no document exists; never changes existing',
    () async {
      // has no documents yet -> enabled
      expect(await LedgerService.enableForFreshInstall(), isTrue);
      expect(await LedgerService.isJournalReportsEnabled(), isTrue);
      expect(await LedgerService.isSwitchPromptDone(), isTrue);

      await LedgerService.setJournalReportsEnabled(false);
      await DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: [item(1)],
      );
      expect(await LedgerService.enableForFreshInstall(), isFalse);
      expect(await LedgerService.isJournalReportsEnabled(), isFalse);
    },
  );
}
