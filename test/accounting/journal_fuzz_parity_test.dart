// Randomised operation-sequence test (seeded, deterministic): after every
// create / pay / cancel-receipt / cancel / adjust / edit step the persisted
// journal must equal the derived ledger on the base monetary accounts
// (INV-18), physical stock must equal the sum of movements, and
// documents.paid must equal the sum of document_payments.
//
// S1-10/S1-11: cost accounts 1140/5100/5200/3100 are asserted too (journal ==
// derived ledger, zero minor-unit tolerance), in strict and non-strict
// (oversell) modes.
//
// S2-02: a second generator (seed + 1000, so the original op sequences stay
// identical) interleaves sales/purchase returns (partial, full, multiple,
// with refunds) and return cancellations.
//
// S2-06: a third generator (seed + 2000) takes customer deposits (a second
// customer, unallocated receipts -> 2130), applies them to that customer's
// invoices, cancels applications, edits and cancels those invoices and tries
// to cancel deposit receipts; 2130 per customer must equal the derivable
// unapplied deposit balance.
//
// S3-03: a fourth generator (seed + 3000) remaps the cash/bankak payment
// methods between 1110, 1120 and two user asset accounts (1125, 1126) during
// the run; every account (system and user) must keep zero drift.
//
// Seeds 2, 3 and 8 are the ones that exposed the upfront-settlement loss after
// an edit (journal_writer postDocumentIssued) and are kept as regressions.
//
import 'dart:io';
import 'dart:math';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/models/document_status.dart';
import 'package:warqatek/services/accounting/chart_of_accounts_service.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/payment_account_service.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
import 'package:warqatek/services/accounting/manual_journal_service.dart';
import 'package:warqatek/services/accounting/opening_balance_service.dart';
import 'package:warqatek/services/accounting/year_end_service.dart';
import 'package:warqatek/services/accounting/fixed_asset_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';
import 'package:warqatek/utils/money_utils.dart';

var totalMethodEdits = 0; // S3-R1: method-only edits across seeds

void main() {
  tearDownAll(() => expect(totalMethodEdits, greaterThan(3)));
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DatabaseHelper.instance;
  late Business business;
  final strict = Accounts.all
      .map((a) => a.code)
      .where((c) => c != '5900')
      .toList();

  var strictMode = false;
  Future<(List<String>, List<String>)> check() async {
    final hard = <String>[], soft = <String>[];
    final book = await LedgerService.load(currencyCode: 'SDG');
    final tb = AccountingReports.trialBalance(book.entries);
    final raw = await db.database;
    final rows = await raw.rawQuery(
      'SELECT account_code c, SUM(debit_minor) d, SUM(credit_minor) k FROM journal_lines GROUP BY account_code',
    );
    final j = <String, int>{};
    for (final r in rows) {
      final a = Accounts.byCode(r['c'] as String);
      final dr = (r['d'] as num).toInt(), cr = (r['k'] as num).toInt();
      j[a.code] = a.debitNormal ? dr - cr : cr - dr;
    }
    // S3-01/S3-03: system accounts plus every account with lines.
    final codes = <String>{
      ...Accounts.all.map((a) => a.code),
      ...j.keys,
      ...tb.rows.map((r) => r.account.code),
    };
    for (final a in codes.map(Accounts.byCode)) {
      final dd = tb.rows
          .where((x) => x.account.code == a.code)
          .map((x) => x.balance)
          .fold(0.0, (s, v) => s + v);
      final diff = (j[a.code] ?? 0) - MoneyUtils.toMinorUnits(dd);
      if (diff != 0) {
        (strict.contains(a.code) ? hard : soft).add('${a.code}:$diff');
      }
    }
    // S2-R2: with stock never negative (strict seeds) the inventory account
    // can never go negative either (returns take out at most the value that
    // left stock).
    if (strictMode && (j['1140'] ?? 0) < 0) hard.add('1140<0:${j['1140']}');
    final mm = await raw.rawQuery(
      'SELECT p.id, p.stock_quantity s, COALESCE((SELECT SUM(quantity) FROM stock_movements m WHERE m.product_id=p.id),0) q FROM products p WHERE p.type=\'product\'',
    );
    for (final r in mm) {
      if (((r['s'] as num) - (r['q'] as num)).abs() > 0.0001) {
        hard.add('stock!=mov p${r['id']}');
      }
    }
    final pm = await raw.rawQuery(
      "SELECT d.id, d.paid, COALESCE((SELECT SUM(amount) FROM document_payments p WHERE p.document_id=d.id),0) s FROM documents d WHERE d.type IN ('invoice','purchase') AND d.status!='cancelled'",
    );
    for (final r in pm) {
      if (((r['paid'] as num) - (r['s'] as num)).abs() > 0.005) {
        hard.add('paid!=payments doc${r['id']}');
      }
    }
    return (hard, soft);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await db.closeDatabase();
    final tempDir = Directory.systemTemp.createTempSync('fuzz');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await db.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '0912345678',
        address: 'a',
        taxRate: 15,
        taxesEnabled: true,
        pricesIncludeTax: false,
        currencyCode: 'SDG',
      ),
    );
    business = (await db.getFirstBusiness())!;
  });

  for (final cfg in [
    (1, true),
    (2, true),
    (3, true),
    (4, true),
    (8, true),
    (5, false),
    (6, false),
    (7, false),
    (9, false),
    (10, false),
  ]) {
    final seed = cfg.$1;
    final strictStock = cfg.$2;
    test('fuzz seed $seed strict=$strictStock', () async {
      final rnd = Random(seed);
      strictMode = strictStock;
      final rr = Random(seed + 1000);
      final returns = <int>[];
      var returnOps = 0;
      final pids = <int>[];
      for (var i = 0; i < 3; i++) {
        pids.add(
          await ProductService.createProduct(
            name: 'p$seed$i',
            salePrice: 10.0 + rnd.nextInt(90),
            purchasePrice: 5.0 + rnd.nextInt(40),
            stockQuantity: rnd.nextInt(30).toDouble(),
          ),
        );
      }
      final cust = await db.insertContact(
        Contact(name: 'c$seed', type: 'customer'),
      );
      final sup = await db.insertContact(
        Contact(name: 's$seed', type: 'supplier'),
      );
      // S3-03: user money accounts + random remapping of payment methods.
      final rm = Random(seed + 3000);
      for (final c in ['1125', '1126']) {
        await ChartOfAccountsService.addAccount(
          code: c,
          nameAr: 'w$c',
          nameEn: 'w$c',
          type: AccountType.asset,
        );
      }
      var remaps = 0;
      final rd = Random(seed + 2000);
      final cust2 = await db.insertContact(
        Contact(name: 'd$seed', type: 'customer'),
      );
      final depInvoices = <int>[];
      final depReceipts = <int>[];
      final applications = <int>[];
      var depositOps = 0;
      final live = <int, String>{};
      final receipts = <int>[];
      var ops = 0;
      // S3-08: opening balances (AR/AP documents + money entry), settled
      // later by the random FIFO payments; sometimes one is cancelled.
      final ro = Random(seed + 5000);
      final opening = await OpeningBalanceService.post(
        date: DateTime(2020, 1, 1),
        receivables: {cust: (1 + ro.nextInt(50000)) / 100.0},
        payables: {sup: (1 + ro.nextInt(50000)) / 100.0},
        money: {'1110': (1 + ro.nextInt(90000)) / 100.0, '1125': -1.25},
      );
      if (ro.nextBool()) {
        await DocumentService.cancelDocument(opening.documentIds.first);
      }
      // S3-12: a fixed asset depreciated for a while, sometimes disposed.
      final fa = await FixedAssetService.register(
        name: 'fa$seed',
        acquisitionDate: DateTime(2020, 1, 10),
        cost: (100000 + ro.nextInt(900000)) / 100.0,
        salvage: (ro.nextInt(5000)) / 100.0,
        usefulLifeMonths: 7 + ro.nextInt(30),
        fundingAccount: ro.nextBool() ? '1110' : '1125',
      );
      await FixedAssetService.depreciate(
        through: DateTime(2020, 1 + ro.nextInt(40), 28),
      );
      if (ro.nextBool()) {
        await FixedAssetService.dispose(
          fa,
          date: DateTime(2023, 6, 1),
          proceeds: ro.nextInt(200000) / 100.0,
          proceedsAccount: '1110',
        );
      }
      // S3-06: manual entries (incl. user accounts) and their reversals.
      final rj = Random(seed + 4000);
      final manualIds = <int>[];
      var manualOps = 0;
      var equityOps = 0;
      var closings = 0;
      var methodEdits = 0;
      const manualAccounts = [
        '1110',
        '1120',
        '1125',
        '1126',
        '1150',
        '2120',
        '3100',
        '4900',
        '5200',
        '6100',
      ];
      for (var step = 0; step < 100; step++) {
        if (step == 60) {
          // S3-09: a year-end closing mid-run; S3-R3: the closing locks
          // the books, so it is dated before the run's backdated window
          // (<= 20 days) and later operations continue after it.
          final yearEnd = DateTime.now().subtract(const Duration(days: 40));
          final p = await YearEndService.preview(yearEnd);
          if (p.lines.isNotEmpty) {
            await YearEndService.close(yearEnd);
            closings++;
          }
        }
        if (rj.nextInt(7) == 0) {
          // S3-07: owner drawing / capital contribution vouchers.
          final drawing = rj.nextBool();
          final vid = await DocumentService.createDocument(
            type: drawing ? 'expense_voucher' : 'payment_receipt',
            business: business,
            items: const [],
            paid: (1 + rj.nextInt(9000)) / 100.0,
            paymentMethod: rj.nextBool() ? 'cash' : 'bankak',
            equityKind: drawing ? 'drawing' : 'contribution',
          );
          if (rj.nextInt(4) == 0) await DocumentService.cancelDocument(vid);
          equityOps++;
        }
        if (rj.nextInt(5) == 0) {
          if (manualIds.isNotEmpty && rj.nextInt(3) == 0) {
            await ManualJournalService.reverse(
              manualIds.removeAt(rj.nextInt(manualIds.length)),
            );
          } else {
            final n = 2 + rj.nextInt(3);
            final amounts = [
              for (var i = 0; i < n - 1; i++) (1 + rj.nextInt(5000)) / 100.0,
            ];
            final total = amounts.fold(0.0, (a, b) => a + b);
            final debitSide = rj.nextBool();
            manualIds.add(
              await ManualJournalService.post(
                date: DateTime.now().subtract(Duration(days: rj.nextInt(20))),
                memo: 'fuzz $step',
                lines: [
                  for (final a in amounts)
                    ManualLineInput(
                      manualAccounts[rj.nextInt(manualAccounts.length)],
                      debit: debitSide ? a : 0,
                      credit: debitSide ? 0 : a,
                    ),
                  ManualLineInput(
                    manualAccounts[rj.nextInt(manualAccounts.length)],
                    debit: debitSide ? 0 : MoneyUtils.round(total),
                    credit: debitSide ? MoneyUtils.round(total) : 0,
                  ),
                ],
              ),
            );
          }
          manualOps++;
        }
        if (rm.nextInt(6) == 0) {
          await PaymentAccountService.setAccount(
            rm.nextBool() ? 'cash' : 'bankak',
            const ['1110', '1120', '1125', '1126'][rm.nextInt(4)],
          );
          remaps++;
        }
        final op = rnd.nextInt(8);
        String desc = '';
        try {
          if (op <= 2) {
            final isInv = op != 2;
            final n = 1 + rnd.nextInt(3);
            final items = [
              for (var k = 0; k < n; k++)
                DocumentItemInput(
                  description: 'i',
                  quantity: (1 + rnd.nextInt(5)) + (rnd.nextBool() ? 0.5 : 0),
                  price: (5 + rnd.nextInt(80)) + rnd.nextInt(100) / 100.0,
                  productId: pids[rnd.nextInt(3)],
                ),
            ];
            final total = items.fold<double>(
              0,
              (s, i) => s + i.quantity * i.price,
            );
            final disc = rnd.nextInt(4) == 0
                ? (total * 0.1 * rnd.nextDouble())
                : 0.0;
            final paid = rnd.nextInt(3) == 0
                ? (total * rnd.nextDouble() * 0.5)
                : 0.0;
            desc = isInv ? 'inv' : 'pur';
            final id = await DocumentService.createDocument(
              type: isInv ? 'invoice' : 'purchase',
              business: business,
              items: items,
              discount: double.parse(disc.toStringAsFixed(2)),
              paid: double.parse(paid.toStringAsFixed(2)),
              paymentMethod: rnd.nextBool() ? 'cash' : 'bankak',
              contact: await db.getContactById(isInv ? cust : sup),
              strictStock: strictStock,
            );
            live[id] = isInv ? 'invoice' : 'purchase';
            ops++;
          } else if (op == 3 && live.isNotEmpty) {
            final id = live.keys.elementAt(rnd.nextInt(live.length));
            final d = (await db.getDocumentById(id))!;
            if (d.remaining > 0.01) {
              final amt = double.parse(
                (d.remaining * (rnd.nextBool() ? 1 : rnd.nextDouble()))
                    .toStringAsFixed(2),
              );
              if (amt > 0) {
                desc = 'pay';
                receipts.add(
                  await DocumentService.recordPayment(
                    documentId: id,
                    amount: amt,
                    paymentMethod: rnd.nextBool() ? 'cash' : 'bankak',
                  ),
                );
                ops++;
              }
            }
          } else if (op == 4 && receipts.isNotEmpty) {
            final r = receipts.removeAt(rnd.nextInt(receipts.length));
            desc = 'cancel receipt';
            await DocumentService.cancelDocument(r);
            ops++;
          } else if (op == 5 && live.isNotEmpty) {
            final id = live.keys.elementAt(rnd.nextInt(live.length));
            desc = 'cancel doc';
            await DocumentService.cancelDocument(id);
            live.remove(id);
            ops++;
          } else if (op == 6) {
            final p = pids[rnd.nextInt(3)];
            final delta = (rnd.nextInt(10) - 4).toDouble();
            if (delta != 0) {
              desc = 'adjust';
              await db.adjustStock(
                productId: p,
                delta: delta,
                reason: delta > 0 ? 'count_gain' : 'count_loss',
                notes: 'n',
              );
              ops++;
            }
          } else if (op == 7 && live.isNotEmpty) {
            final id = live.keys.elementAt(rnd.nextInt(live.length));
            final d = (await db.getDocumentById(id))!;
            final its = await db.getDocumentItems(id);
            // S3-R1: some edits also switch the payment method.
            final switchMethod = rj.nextInt(3) == 0;
            desc = switchMethod ? 'edit+method' : 'edit';
            await DocumentService.updateDocument(
              documentId: id,
              type: d.type,
              business: business,
              items: [
                for (final i in its)
                  DocumentItemInput(
                    description: i.description,
                    quantity: i.quantity + 1,
                    price: i.price,
                    productId: i.productId,
                  ),
              ],
              discount: 0,
              paid: d.paid,
              paymentMethod: switchMethod
                  ? (d.paymentMethod == 'cash' ? 'bankak' : 'cash')
                  : d.paymentMethod,
              strictStock: strictStock,
            );
            if (switchMethod) methodEdits++;
            ops++;
          }
          // S2-02: returns and return cancellations.
          final rop = rr.nextInt(4);
          if (rop == 0 && live.isNotEmpty) {
            final id = live.keys.elementAt(rr.nextInt(live.length));
            final its = await db.getDocumentItems(id);
            final lines = [
              for (final i in its)
                if (rr.nextBool())
                  ReturnLineInput(
                    originalItemId: i.id!,
                    quantity: rr.nextInt(3) == 0
                        ? i.quantity
                        : double.parse(
                            (i.quantity * (0.1 + rr.nextDouble() * 0.6))
                                .toStringAsFixed(2),
                          ),
                  ),
            ];
            if (lines.isNotEmpty && lines.every((l) => l.quantity > 0)) {
              desc = 'return';
              returns.add(
                await DocumentService.createReturn(
                  type: live[id] == 'invoice'
                      ? DocumentTypes.salesReturn
                      : DocumentTypes.purchaseReturn,
                  originalDocumentId: id,
                  lines: lines,
                  refundMethod: rr.nextBool() ? 'cash' : 'bankak',
                ),
              );
              returnOps++;
            }
          } else if (rop == 1 && returns.isNotEmpty && rr.nextInt(3) == 0) {
            desc = 'cancel return';
            await DocumentService.cancelDocument(
              returns.removeAt(rr.nextInt(returns.length)),
            );
            returnOps++;
          }
          // S2-06: customer deposits.
          final dop = rd.nextInt(7);
          if (dop == 0) {
            desc = 'deposit';
            final amt = 50.0 + rd.nextInt(300);
            depReceipts.add(
              await db.insertDocumentWithItems(
                Document(
                  type: 'payment_receipt',
                  documentNumber: 'DEP-$seed-$step',
                  date: DateTime.now(),
                  contactId: cust2,
                  currencyCode: 'SDG',
                  subtotal: amt,
                  discount: 0,
                  taxRate: 0,
                  taxAmount: 0,
                  total: amt,
                  paid: amt,
                  remaining: 0,
                  status: DocumentStatus.issued,
                  paymentMethod: rd.nextBool() ? 'cash' : 'bankak',
                ),
                [],
              ),
            );
            depositOps++;
          } else if (dop == 1) {
            desc = 'deposit invoice';
            depInvoices.add(
              await DocumentService.createDocument(
                type: 'invoice',
                business: business,
                items: [
                  DocumentItemInput(
                    description: 'i',
                    quantity: 1.0 + rd.nextInt(3),
                    price: 20.0 + rd.nextInt(150),
                    productId: pids[rd.nextInt(3)],
                  ),
                ],
                paid: rd.nextInt(3) == 0 ? 10 : 0,
                paymentMethod: 'cash',
                contact: await db.getContactById(cust2),
                strictStock: strictStock,
              ),
            );
            depositOps++;
          } else if (dop == 2 && depInvoices.isNotEmpty) {
            final id = depInvoices[rd.nextInt(depInvoices.length)];
            final d = (await db.getDocumentById(id))!;
            final balance = await db.getCustomerDepositBalance(cust2);
            final cap = min(balance, d.remaining);
            if (cap > 0.01 && d.status != DocumentStatus.cancelled) {
              desc = 'apply deposit';
              final amt = double.parse(
                (cap * (rd.nextBool() ? 1 : rd.nextDouble())).toStringAsFixed(
                  2,
                ),
              );
              if (amt > 0) {
                applications.add(
                  await db.applyCustomerDeposit(invoiceId: id, amount: amt),
                );
                depositOps++;
              }
            }
          } else if (dop == 3 && applications.isNotEmpty) {
            desc = 'cancel application';
            await db.cancelDepositApplication(
              applications.removeAt(rd.nextInt(applications.length)),
            );
            depositOps++;
          } else if (dop == 4 && depInvoices.isNotEmpty && rd.nextInt(3) == 0) {
            desc = 'cancel deposit invoice';
            await DocumentService.cancelDocument(
              depInvoices.removeAt(rd.nextInt(depInvoices.length)),
            );
            depositOps++;
          } else if (dop == 5 && depReceipts.isNotEmpty && rd.nextInt(3) == 0) {
            desc = 'cancel deposit receipt';
            final r = depReceipts[rd.nextInt(depReceipts.length)];
            await DocumentService.cancelDocument(r);
            depReceipts.remove(r);
            depositOps++;
          } else if (dop == 6 && depInvoices.isNotEmpty) {
            final id = depInvoices[rd.nextInt(depInvoices.length)];
            final d = (await db.getDocumentById(id))!;
            final its = await db.getDocumentItems(id);
            desc = 'edit deposit invoice';
            await DocumentService.updateDocument(
              documentId: id,
              type: 'invoice',
              business: business,
              contact: await db.getContactById(cust2),
              items: [
                for (final i in its)
                  DocumentItemInput(
                    description: i.description,
                    quantity: i.quantity + 1,
                    price: i.price,
                    productId: i.productId,
                  ),
              ],
              discount: 0,
              paid: d.paid,
              paymentMethod: d.paymentMethod,
              strictStock: strictStock,
            );
            depositOps++;
          }
        } catch (e) {
          final m = e.toString();
          if (!m.contains('Cannot') &&
              !m.contains('CustomerDepositException') &&
              !m.contains('ReturnDocumentException') &&
              !m.contains('Insufficient') &&
              !m.contains('exceed') &&
              !m.contains('negative')) {
            fail('seed \$seed step \$step [\$desc] unexpected error: \$m');
          }
        }
        final (hard, _) = await check();
        // S2-06: 2130 of the deposit customer == unapplied deposits.
        final dep = await (await db.database).rawQuery(
          "SELECT COALESCE(SUM(credit_minor - debit_minor),0) b FROM journal_lines "
          "WHERE account_code = '2130' AND contact_id = ?",
          [cust2],
        );
        final depBal = await db.getCustomerDepositBalance(cust2);
        if ((dep.first['b'] as num).toInt() !=
            MoneyUtils.toMinorUnits(depBal)) {
          hard.add('2130!=deposits ${dep.first['b']} vs $depBal');
        }
        if (depBal < -0.001) hard.add('deposit balance negative $depBal');
        final ar = await (await db.database).rawQuery(
          "SELECT COALESCE(SUM(debit_minor - credit_minor),0) b FROM journal_lines "
          "WHERE account_code = '1130' AND contact_id = ?",
          [cust2],
        );
        final open = await (await db.database).rawQuery(
          "SELECT COALESCE(SUM(remaining),0) s FROM documents WHERE type = 'invoice' "
          "AND contact_id = ? AND status NOT IN ('draft','cancelled')",
          [cust2],
        );
        if ((ar.first['b'] as num).toInt() !=
            MoneyUtils.toMinorUnits((open.first['s'] as num).toDouble())) {
          hard.add('1130(c2) ${ar.first['b']} != open ${open.first['s']}');
        }
        expect(hard, isEmpty, reason: 'seed $seed step $step [$desc]');
      }
      expect(ops, greaterThan(40));
      expect(returnOps, greaterThan(5));
      expect(depositOps, greaterThan(20));
      expect(closings, 1);
      expect(remaps, greaterThan(5));
      expect(manualOps, greaterThan(5));
      expect(equityOps, greaterThan(3));
      totalMethodEdits += methodEdits;
      expect(
        await (await db.database).query(
          'journal_entries',
          where: "source_type = 'manual'",
        ),
        isNotEmpty,
      );
      final history = await (await db.database).query(
        'payment_method_account_history',
      );
      expect(history, isNotEmpty);
      final userLines = await (await db.database).rawQuery(
        "SELECT COUNT(*) c FROM journal_lines WHERE account_code IN ('1125','1126')",
      );
      expect((userLines.first['c'] as num).toInt(), greaterThan(0));
    });
  }
}
