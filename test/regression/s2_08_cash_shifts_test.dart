// S2-08: cash shifts (v43). One open shift per user, expected cash from the
// user's cash-method money movements inside the shift (return credits and
// deposit applications excluded, refunds included), difference reported
// without journal posting, POS link only when `require_open_shift` is on,
// permissions + audit.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/cash_shift.dart';
import 'package:warqatek/services/access/access_error.dart';
import 'package:warqatek/services/access/access_seeder.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/business_reporting_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;
  late Business business;
  late int pid;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s208');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_08');
    await databaseFactory.setDatabasesPath(tempDir.path);
    db = await helper.database;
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
    pid = await ProductService.createProduct(
      name: 'p',
      salePrice: 100,
      purchasePrice: 60,
      stockQuantity: 100,
    );
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  List<DocumentItemInput> lines(int qty) => [
    DocumentItemInput(
      description: 'p',
      quantity: qty.toDouble(),
      price: 100,
      productId: pid,
      taxable: false,
    ),
  ];

  Future<int> posSale(int qty, {String method = 'cash'}) =>
      DocumentService.createDocument(
        type: 'invoice',
        business: business,
        items: lines(qty),
        date: DateTime.now(),
        payNowMethod: method,
        posSale: true,
        strictStock: true,
      );

  Future<int> voucher(String type, double amount, {String method = 'cash'}) =>
      DocumentService.createDocument(
        type: type,
        business: business,
        items: const [],
        paid: amount,
        date: DateTime.now(),
        paymentMethod: method,
      );

  Future<List<Map<String, Object?>>> audit(String action) =>
      db.query('audit_log', where: 'action = ?', whereArgs: [action]);

  test('v43 migration on an old DB: idempotent, data kept, one open shift '
      'per user enforced by the index', () async {
    final dir = Directory.systemTemp.createTempSync('s2_08_mig');
    final old = await databaseFactoryFfi.openDatabase('${dir.path}/o.db');
    await old.execute(
      'CREATE TABLE documents (id INTEGER PRIMARY KEY, type TEXT, paid REAL)',
    );
    await old.insert('documents', {'type': 'invoice', 'paid': 5.0});
    for (var i = 0; i < 2; i++) {
      await DatabaseHelper.ensureCashShifts(old);
    }
    final doc = (await old.query('documents')).single;
    expect(doc['paid'], 5.0);
    expect(doc.containsKey('shift_id'), isTrue);
    expect(doc['shift_id'], isNull);
    await old.insert('cash_shifts', {
      'opened_by': 'u1',
      'opened_at': '2026-01-01T08:00:00.000',
    });
    await expectLater(
      old.insert('cash_shifts', {
        'opened_by': 'u1',
        'opened_at': '2026-01-01T09:00:00.000',
      }),
      throwsA(isA<DatabaseException>()),
    );
    await old.update('cash_shifts', {'closed_at': '2026-01-01T10:00:00.000'});
    await old.insert('cash_shifts', {
      'opened_by': 'u1',
      'opened_at': '2026-01-01T11:00:00.000',
    });
    expect(await old.query('cash_shifts'), hasLength(2));
    await old.close();
    dir.deleteSync(recursive: true);
  });

  test('expected cash = opening + cash in − cash out of the shift; '
      'difference frozen on close, audited, no journal entry', () async {
    // Before the shift: not counted.
    await posSale(1);
    await Future<void>.delayed(const Duration(milliseconds: 5));

    final shiftId = await helper.openCashShift(openingCash: 500);
    await expectLater(
      helper.openCashShift(openingCash: 1),
      throwsA(
        isA<CashShiftException>().having(
          (e) => e.code,
          'code',
          CashShiftException.alreadyOpen,
        ),
      ),
    );

    final sale = await posSale(2); // +200 cash
    await posSale(1, method: 'bankak'); // not cash
    await voucher('payment_receipt', 70); // +70 sundry receipt
    await voucher('expense_voucher', 30); // −30 expense
    await voucher('expense_voucher', 999, method: 'bankak'); // not cash
    // Refund of a cash sales return: −100.
    final sold = (await helper.getDocumentItems(sale)).single;
    await DocumentService.createReturn(
      type: 'sales_return',
      originalDocumentId: sale,
      lines: [ReturnLineInput(originalItemId: sold.id!, quantity: 1)],
      date: DateTime.now(),
      refundMethod: 'cash',
    );
    // Sale whose receipt is cancelled (reversal row) then the sale itself:
    // counts nothing.
    final cancelled = await posSale(1);
    final receiptId =
        (await db.query(
              'document_payments',
              where: 'document_id = ?',
              whereArgs: [cancelled],
            )).single['receipt_document_id']
            as int;
    await DocumentService.cancelDocument(receiptId);
    expect((await helper.computeCashShiftTotals(shiftId)).cashIn, 270);
    await DocumentService.cancelDocument(cancelled);

    final totals = await helper.computeCashShiftTotals(shiftId);
    expect(totals.cashIn, 270);
    expect(totals.cashOut, 130);
    expect(totals.expectedCash, 640);

    final closed = await helper.closeCashShift(shiftId, countedCash: 630);
    expect(closed.isOpen, isFalse);
    expect(closed.expectedCash, 640);
    expect(closed.countedCash, 630);
    expect(closed.difference, -10);
    await expectLater(
      helper.closeCashShift(shiftId, countedCash: 1),
      throwsA(isA<CashShiftException>()),
    );
    expect(await audit('cash_shift_opened'), hasLength(1));
    final closeAudit = (await audit('cash_shift_closed')).single;
    expect('${closeAudit['details']}', contains('difference=-10'));

    // Movements after close are not counted; the frozen figures stay.
    await posSale(1);
    final again = (await helper.getCashShifts()).single;
    expect(again.expectedCash, 640);
    expect(again.difference, -10);

    // Shift open/close itself posts nothing.
    final shiftEntries = await db.rawQuery(
      "SELECT id FROM journal_entries WHERE source_type LIKE '%shift%'",
    );
    expect(shiftEntries, isEmpty);

    // A new shift can be opened after closing.
    expect(await helper.openCashShift(openingCash: 0), greaterThan(shiftId));

    // Daily closing report lists the shifts of the period.
    final now = DateTime.now();
    final summary = await BusinessReportingService.instance
        .getDailyClosingSummary(
          from: DateTime(now.year, now.month, now.day),
          to: DateTime(now.year, now.month, now.day, 23, 59, 59),
        );
    expect(summary.shifts, hasLength(2));
    expect(summary.shifts.last.difference, -10);
  });

  test('require_open_shift: default off (no link, no check); on: POS sale '
      'refused without a shift, linked to it with one', () async {
    expect(await helper.isOpenShiftRequired(), isFalse);
    final free = await posSale(1);
    expect(
      (await db.query(
        'documents',
        where: 'id = ?',
        whereArgs: [free],
      )).single['shift_id'],
      isNull,
    );

    await helper.setRequireOpenShift(true);
    expect(await audit('require_open_shift_changed'), hasLength(1));
    final stockBefore = (await helper.getProductById(pid))!.stockQuantity;
    await expectLater(
      posSale(1),
      throwsA(
        isA<CashShiftException>().having(
          (e) => e.code,
          'code',
          CashShiftException.openShiftRequired,
        ),
      ),
    );
    expect(
      (await helper.getProductById(pid))!.stockQuantity,
      stockBefore,
      reason: 'refused sale rolled back',
    );
    // Regular (non-POS) invoices are not affected.
    final regular = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      items: lines(1),
      paid: 100,
      paymentMethod: 'cash',
      date: DateTime.now(),
    );
    expect(
      (await db.query(
        'documents',
        where: 'id = ?',
        whereArgs: [regular],
      )).single['shift_id'],
      isNull,
    );

    final shiftId = await helper.openCashShift(openingCash: 0);
    final linked = await posSale(1);
    expect(
      (await db.query(
        'documents',
        where: 'id = ?',
        whereArgs: [linked],
      )).single['shift_id'],
      shiftId,
    );
  });

  test('permissions: shifts per user, view_all needed for others', () async {
    AppUser user(String id) => AppUser(
      id: id,
      workspaceId: AccessDao.defaultWorkspaceId,
      username: id,
      displayName: id,
      roleId: 'r',
      isOwner: false,
      isActive: true,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    const cashierPerms = {
      PermissionRegistry.salesCreate,
      PermissionRegistry.paymentsRecord,
      PermissionRegistry.shiftsOpen,
      PermissionRegistry.shiftsClose,
    };
    final session = SessionManager.instance;
    session.setSessionForTesting(
      user('a'),
      permissions: {PermissionRegistry.salesCreate},
    );
    await expectLater(
      helper.openCashShift(openingCash: 0),
      throwsA(isA<PermissionDeniedException>()),
    );

    session.setSessionForTesting(user('a'), permissions: cashierPerms);
    final shiftA = await helper.openCashShift(openingCash: 100);
    await posSale(1); // by a

    session.setSessionForTesting(user('b'), permissions: cashierPerms);
    final shiftB = await helper.openCashShift(openingCash: 10);
    await posSale(2); // by b: not in a's drawer
    expect((await helper.getCashShifts()).map((s) => s.id), [shiftB]);
    await expectLater(
      helper.closeCashShift(shiftA, countedCash: 0),
      throwsA(
        isA<CashShiftException>().having(
          (e) => e.code,
          'code',
          CashShiftException.notOwner,
        ),
      ),
    );
    expect((await helper.computeCashShiftTotals(shiftA)).expectedCash, 200);
    expect((await helper.computeCashShiftTotals(shiftB)).expectedCash, 210);

    session.setSessionForTesting(
      user('m'),
      permissions: {...cashierPerms, PermissionRegistry.shiftsViewAll},
    );
    expect(await helper.getCashShifts(), hasLength(2));
    final closedA = await helper.closeCashShift(shiftA, countedCash: 200);
    expect(closedA.difference, 0);
    expect(closedA.closedBy, 'm');

    session.resetForTesting();
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateSalesperson,
      ),
      containsAll([
        PermissionRegistry.shiftsOpen,
        PermissionRegistry.shiftsClose,
      ]),
    );
    expect(
      AccessSeeder.getPermissionsForTemplate(
        AccessSeeder.roleTemplateSalesperson,
      ),
      isNot(contains(PermissionRegistry.shiftsViewAll)),
    );
  });
}
