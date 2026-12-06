// S2-R3: review fixes for the returns UI (S2-03) and posting edges.
import 'dart:io';
import 'dart:math';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/models/customer_statement.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/screens/create_return_screen.dart';
import 'package:warqatek/services/access/access_admin_service.dart';
import 'package:warqatek/services/access/access_guard.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/auth_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/screen_access_policy.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/customer_statement_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/product_service.dart';
import 'package:warqatek/services/return_allocator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DatabaseHelper.instance;
  late Directory tempDir;
  late Business business;
  late int pid;
  late Contact cust;
  final day = DateTime(2026, 5, 10);

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s2r3');
    AuthService.useCompute = false;
    AuthService.testingIterations = 50;
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await db.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s2_r3');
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
      stockQuantity: 0,
    );
    cust = (await db.getContactById(
      await db.insertContact(const Contact(name: 'c', type: 'customer')),
    ))!;
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await db.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> doc(String type, double qty, double price, {String? pay}) =>
      DocumentService.createDocument(
        type: type,
        business: business,
        contact: type == 'invoice' ? cust : null,
        date: day,
        payNowMethod: pay,
        strictStock: true,
        items: [
          DocumentItemInput(
            description: 'p',
            quantity: qty,
            price: price,
            productId: pid,
            taxable: false,
          ),
        ],
      );

  Future<int> item(int d) async => (await db.getDocumentItems(d)).first.id!;

  Future<int> salesReturn(int inv, double qty) async =>
      DocumentService.createReturn(
        type: DocumentTypes.salesReturn,
        originalDocumentId: inv,
        lines: [
          ReturnLineInput(originalItemId: await item(inv), quantity: qty),
        ],
        date: day,
      );

  test('(P1-1) cancel refused after the average fell: explicit localized '
      'code with an escape, nothing changed', () async {
    await doc('purchase', 2, 60);
    final inv = await doc('invoice', 2, 100);
    final r = await salesReturn(inv, 2); // back at 60
    await doc('invoice', 2, 100); // sells them again
    await doc('purchase', 2, 10); // avg now 10
    final stockBefore = (await db.getProductById(pid))!.stockQuantity;
    await expectLater(
      DocumentService.cancelDocument(r),
      throwsA(
        isA<ReturnDocumentException>().having(
          (e) => e.code,
          'code',
          ReturnDocumentException.cancelCostAboveAverage,
        ),
      ),
    );
    expect((await db.getDocumentById(r))!.status, isNot('cancelled'));
    expect((await db.getProductById(pid))!.stockQuantity, stockBefore);
    for (final lang in ['ar', 'en']) {
      final l10n = AppLocalizations(lang);
      expect(
        l10n.returnErrorMessage(ReturnDocumentException.cancelCostAboveAverage),
        isNot(l10n.returnErrorMessage('unknown')),
      );
    }
    await JournalBackfillService.verifyParity();
  });

  test(
    '(P1-3) cancelling a refunded return requires payments.record',
    () async {
      await doc('purchase', 5, 60);
      final paidInv = await doc('invoice', 1, 100, pay: 'cash');
      final r = await salesReturn(paidInv, 1); // fully refunded
      expect((await db.getDocumentById(r))!.paid, 100);

      final owner = AppUser(
        id: AccessDao.ownerUserId,
        workspaceId: AccessDao.defaultWorkspaceId,
        username: 'owner',
        displayName: 'Owner',
        roleId: AccessDao.ownerRoleId,
        isOwner: true,
        isActive: true,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );
      const perms = {
        PermissionRegistry.salesView,
        PermissionRegistry.salesReturn,
        PermissionRegistry.salesCancel,
      };
      final dbx = await db.database;
      final role = await AccessAdminService.instance.createRole(
        name: 'R',
        permissions: perms,
        actor: owner,
        db: dbx,
      );
      final user = await AccessAdminService.instance.createUser(
        username: 'user1',
        displayName: 'U',
        roleId: role.id,
        password: 'Password123!',
        actor: owner,
        db: dbx,
      );
      SessionManager.instance.setMultiUserEnabledForTesting(true);
      SessionManager.instance.setSession(user, perms);
      await expectLater(
        DocumentService.cancelDocument(r),
        throwsA(isA<PermissionDeniedException>()),
      );
      expect((await db.getDocumentById(r))!.status, isNot('cancelled'));
    },
  );

  test('(P1-2/P2-4) refund default and return-all snapping', () {
    expect(DocumentService.defaultRefundMethod(['bankak', 'cash']), 'cash');
    expect(DocumentService.defaultRefundMethod(['bankak']), 'bankak');
    expect(DocumentService.defaultRefundMethod([]), 'cash');
    expect(DocumentService.snapReturnQuantity(0.6667, 2 / 3), 2 / 3);
    expect(DocumentService.snapReturnQuantity(0.3333, 1 / 3), 1 / 3);
    expect(DocumentService.snapReturnQuantity(0.5, 1 / 3), 0.5);
  });

  test('(P2-1) return screen gate is type-aware', () {
    final u = AppUser(
      id: 'u1',
      workspaceId: 'ws',
      username: 'u',
      displayName: 'u',
      roleId: 'r',
      isOwner: false,
      isActive: true,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    SessionManager.instance.setMultiUserEnabledForTesting(true);
    SessionManager.instance.setSession(u, const {});
    bool can(Set<String> p) => ScreenAccessPolicy.evaluate(
      CreateReturnScreen,
      actor: u,
      permissions: p,
    ).isAllowed;
    expect(
      can({
        PermissionRegistry.purchasesView,
        PermissionRegistry.purchasesReturn,
      }),
      isTrue,
    );
    expect(can({PermissionRegistry.salesView}), isFalse);
    SessionManager.instance.setSession(u, {
      PermissionRegistry.salesView,
      PermissionRegistry.purchasesReturn,
    });
    expect(
      DocumentService.canCreateReturn(DocumentTypes.purchaseReturn),
      isFalse,
    );
    expect(DocumentService.canCreateReturn(DocumentTypes.salesReturn), isFalse);
    expect(AccessGuard.can(PermissionRegistry.salesView), isTrue);
  });

  test('(P2-2) preview uses stored amounts and splits credit/refund', () async {
    await doc('purchase', 10, 10);
    final inv = await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      contact: cust,
      date: day,
      discount: 1,
      strictStock: true,
      items: [
        DocumentItemInput(
          description: 'a',
          quantity: 3,
          price: 10,
          productId: pid,
          taxable: false,
        ),
        DocumentItemInput(
          description: 'b',
          quantity: 3,
          price: 7,
          productId: pid,
          taxable: false,
        ),
      ],
    );
    final its = await db.getDocumentItems(inv);
    Future<int> ret(int i, double q) => DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: inv,
      lines: [ReturnLineInput(originalItemId: its[i].id!, quantity: q)],
      date: day,
    );
    final a = await ret(0, 1);
    await ret(1, 1);
    await DocumentService.cancelDocument(a);
    for (final (i, q) in [(0, 2.0), (1, 2.0), (0, 1.0)]) {
      final original = (await db.getDocumentById(inv))!;
      final lines = await DocumentService.getReturnableLines(inv);
      final p = await DocumentService.previewReturn(original, lines, {
        its[i].id!: q,
      });
      final r = (await db.getDocumentById(await ret(i, q)))!;
      expect(p.total, r.total, reason: 'preview == stored for line $i x$q');
      expect(p.credit + p.refund, closeTo(p.total, 1e-9));
      expect(p.refund, r.paid);
    }
  });

  test('(P2-3) allocator never returns negative amounts (random series '
      'with cancels)', () {
    final rnd = Random(1);
    for (var iter = 0; iter < 20000; iter++) {
      final n = 1 + rnd.nextInt(3);
      final lines = <ReturnAllocLine>[];
      var subMinor = 0;
      for (var i = 0; i < n; i++) {
        final tm = 1 + rnd.nextInt(5000);
        subMinor += tm;
        lines.add(
          ReturnAllocLine(i + 1, (1 + rnd.nextInt(6)).toDouble(), tm / 100),
        );
      }
      final dm = rnd.nextInt(subMinor ~/ 2 + 1);
      final tx = rnd.nextBool() ? rnd.nextInt(subMinor ~/ 5 + 1) : 0;
      final active = <(int, double, int, int, int, int)>[];
      for (var step = 0; step < 6; step++) {
        if (active.isNotEmpty && rnd.nextInt(3) == 0) {
          active.removeAt(rnd.nextInt(active.length));
          continue;
        }
        final ret = <int, double>{};
        final sl = <int, int>{};
        var sd = 0, st = 0, sg = 0;
        for (final a in active) {
          ret[a.$1] = (ret[a.$1] ?? 0) + a.$2;
          sl[a.$1] = (sl[a.$1] ?? 0) + a.$3;
          sd += a.$4;
          st += a.$5;
          sg += a.$6;
        }
        final l = lines[rnd.nextInt(n)];
        final left = l.quantity - (ret[l.id] ?? 0);
        if (left <= 0) continue;
        final q = (1 + rnd.nextInt(left.toInt())).toDouble();
        final x = ReturnAllocator.allocate(
          digits: 2,
          originalSubtotal: subMinor / 100,
          originalDiscount: dm / 100,
          originalTax: tx / 100,
          originalTotal: (subMinor - dm + tx) / 100,
          originalLines: lines,
          alreadyReturned: ret,
          requested: [(l.id, q)],
          storedLine: sl,
          storedHeader: (disc: sd, tax: st, total: sg),
        );
        expect(
          [x.subtotal, x.discount, x.tax, x.total].every((v) => v >= 0),
          isTrue,
          reason: 'iter $iter step $step',
        );
        expect(x.total, x.subtotal - x.discount + x.tax);
        active.add((l.id, q, x.lineMinor[0], x.discount, x.tax, x.total));
      }
    }
  });

  test('(P2-6) statement lists the return credit as a sales return', () async {
    await doc('purchase', 5, 60);
    final inv = await doc('invoice', 2, 100);
    final r = await salesReturn(inv, 1);
    final st = await CustomerStatementService.getStatementForContact(
      contactId: cust.id!,
      from: DateTime(2000),
      to: DateTime(2100),
    );
    final e = st.entries.singleWhere((x) => x.credit > 0);
    expect(e.type, StatementEntryType.salesReturn);
    expect(e.documentId, r);
    expect(e.documentNumber, (await db.getDocumentById(r))!.documentNumber);
  });
}
