// S2-09: stocktake maker/checker (v44). Default off = finalize applies
// directly (old behaviour). On: maker submits (counts frozen), checker (a
// different user unless self-approval is allowed; single-user always may)
// approves and the adjustments go through the finalize/StockLedger path.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/stocktake.dart';
import 'package:warqatek/services/access/access_error.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/product_service.dart';
import 'package:warqatek/services/stocktake_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  final svc = StocktakeService.instance;
  late Directory tempDir;
  late Database db;
  late int pid;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s209');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_09');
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
    pid = await ProductService.createProduct(
      name: 'p',
      salePrice: 100,
      purchasePrice: 60,
      stockQuantity: 10,
    );
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<double> stock() async =>
      (await helper.getProductById(pid))!.stockQuantity;

  Future<List<Map<String, Object?>>> audit(String action) =>
      db.query('audit_log', where: 'action = ?', whereArgs: [action]);

  Future<int> countedSession(double counted) async {
    final s = await svc.startSession();
    final item = (await svc.getItems(s.id!)).single;
    await svc.recordCount(item.id!, counted);
    return s.id!;
  }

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
  const stockPerms = {
    PermissionRegistry.stocktakeManage,
    PermissionRegistry.stocktakeFinalize,
    PermissionRegistry.stockAdjust,
    PermissionRegistry.productsView,
  };

  test('v44 migration on an old DB: idempotent, rows kept', () async {
    final dir = Directory.systemTemp.createTempSync('s2_09_mig');
    final old = await databaseFactoryFfi.openDatabase('${dir.path}/o.db');
    await DatabaseHelper.ensureStocktakeApprovalColumns(old); // no table
    await old.execute(
      'CREATE TABLE stocktake_sessions (id INTEGER PRIMARY KEY, '
      'status TEXT)',
    );
    await old.insert('stocktake_sessions', {'status': 'completed'});
    for (var i = 0; i < 2; i++) {
      await DatabaseHelper.ensureStocktakeApprovalColumns(old);
    }
    final row = (await old.query('stocktake_sessions')).single;
    expect(row['status'], 'completed');
    for (final c in [
      'submitted_by',
      'submitted_at',
      'approved_by',
      'approved_at',
    ]) {
      expect(row.containsKey(c), isTrue, reason: c);
      expect(row[c], isNull);
    }
    await old.close();
    dir.deleteSync(recursive: true);
  });

  test('default off: finalize applies directly (old behaviour)', () async {
    expect(await helper.isStocktakeApprovalRequired(), isFalse);
    final id = await countedSession(7);
    await svc.finalizeSession(id, confirmed: true);
    expect(await stock(), 7);
    expect((await svc.getSession(id))!.isCompleted, isTrue);
  });

  test('on: finalize refused, submit freezes counts, approval applies via '
      'the stock ledger; single-user owner may approve own count', () async {
    await helper.setStocktakeApprovalSettings(
      required: true,
      allowSelfApproval: false,
    );
    expect(await audit('stocktake_approval_settings_changed'), hasLength(1));
    final id = await countedSession(7);
    await expectLater(
      svc.finalizeSession(id, confirmed: true),
      throwsA(
        isA<StocktakeApprovalException>().having(
          (e) => e.code,
          'code',
          StocktakeApprovalException.approvalRequired,
        ),
      ),
    );
    await expectLater(
      svc.approveSession(id, confirmed: true),
      throwsA(isA<StocktakeApprovalException>()),
      reason: 'not submitted yet',
    );
    expect(await stock(), 10);

    await svc.submitSession(id);
    final item = (await svc.getItems(id)).single;
    await expectLater(
      svc.recordCount(item.id!, 1),
      throwsA(isA<StocktakeApprovalException>()),
    );
    // reject -> recount -> resubmit
    await svc.rejectSession(id, reason: 'recount');
    await svc.recordCount(item.id!, 6);
    await svc.submitSession(id);

    // single-user: self-approval always possible
    await svc.approveSession(id, confirmed: true);
    expect(await stock(), 6);
    final s = (await svc.getSession(id))!;
    expect(s.isCompleted, isTrue);
    expect(s.approvedBy, AccessDao.ownerUserId);
    final mv = await db.query(
      'stock_movements',
      where: 'product_id = ? AND provenance = ?',
      whereArgs: [pid, 'stocktake'],
    );
    expect(mv.single['quantity'], -4);
    for (final a in [
      'stocktake_submitted',
      'stocktake_rejected',
      'stocktake_approved',
      'stocktake_finalized',
    ]) {
      expect(await audit(a), isNotEmpty, reason: a);
    }
  });

  test('multi-user: checker must differ from maker unless self-approval '
      'is allowed; checker needs stocktake.finalize', () async {
    await helper.setStocktakeApprovalSettings(
      required: true,
      allowSelfApproval: false,
    );
    final session = SessionManager.instance;
    session.setSessionForTesting(user('maker'), permissions: stockPerms);
    final id = await countedSession(8);
    await svc.submitSession(id);
    await expectLater(
      svc.approveSession(id, confirmed: true),
      throwsA(
        isA<StocktakeApprovalException>().having(
          (e) => e.code,
          'code',
          StocktakeApprovalException.selfApproval,
        ),
      ),
    );
    expect(await stock(), 10);

    session.setSessionForTesting(
      user('clerk'),
      permissions: {PermissionRegistry.stocktakeManage},
    );
    await expectLater(
      svc.approveSession(id, confirmed: true),
      throwsA(isA<PermissionDeniedException>()),
    );

    session.setSessionForTesting(user('checker'), permissions: stockPerms);
    await svc.approveSession(id, confirmed: true);
    expect(await stock(), 8);
    final s = (await svc.getSession(id))!;
    expect(s.submittedBy, 'maker');
    expect(s.approvedBy, 'checker');

    // Self-approval allowed by setting.
    session.resetForTesting();
    await helper.setStocktakeApprovalSettings(
      required: true,
      allowSelfApproval: true,
    );
    session.setSessionForTesting(user('maker'), permissions: stockPerms);
    final id2 = await countedSession(5);
    await svc.submitSession(id2);
    await svc.approveSession(id2, confirmed: true);
    expect(await stock(), 5);
  });
}
