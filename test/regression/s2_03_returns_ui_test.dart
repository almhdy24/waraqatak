// S2-03: service helpers behind the returns UI (remaining returnable
// quantities, linked returns, preview, eligibility) + screen registration.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/screens/create_return_screen.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/screen_access_policy.dart';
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
    tempDir = Directory.systemTemp.createTempSync('s2_03');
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
      stockQuantity: 50,
    );
  });

  tearDown(() async {
    await db.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> invoice() => DocumentService.createDocument(
    type: 'invoice',
    business: business,
    items: [
      DocumentItemInput(
        description: 'a',
        quantity: 4,
        price: 100,
        productId: pid,
      ),
      DocumentItemInput(
        description: 'b',
        quantity: 2,
        price: 50,
        productId: pid,
      ),
    ],
    discount: 60,
  );

  test('returnable lines track active returns only', () async {
    final inv = await invoice();
    var lines = await DocumentService.getReturnableLines(inv);
    expect(lines.map((l) => l.remaining), [4, 2]);
    final r1 = await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: inv,
      lines: [
        ReturnLineInput(originalItemId: lines.first.item.id!, quantity: 3),
      ],
    );
    lines = await DocumentService.getReturnableLines(inv);
    expect(lines.map((l) => l.returned), [3, 0]);
    expect(lines.map((l) => l.remaining), [1, 2]);
    expect((await DocumentService.getReturnsOf(inv)).map((d) => d.id), [r1]);

    await DocumentService.cancelDocument(r1);
    lines = await DocumentService.getReturnableLines(inv);
    expect(lines.map((l) => l.remaining), [4, 2]);
    expect(
      await DocumentService.getReturnsOf(inv),
      hasLength(1),
      reason: 'cancelled returns stay visible (status shown)',
    );
  });

  test('preview matches the stored return for a partial return', () async {
    final inv = await invoice();
    final original = (await db.getDocumentById(inv))!;
    final lines = await DocumentService.getReturnableLines(inv);
    final qty = {lines.first.item.id!: 2.0};
    final preview = DocumentService.previewReturnTotal(original, lines, qty);
    final r = await DocumentService.createReturn(
      type: DocumentTypes.salesReturn,
      originalDocumentId: inv,
      lines: [
        ReturnLineInput(originalItemId: lines.first.item.id!, quantity: 2),
      ],
    );
    expect(preview, (await db.getDocumentById(r))!.total);
  });

  test(
    'eligibility: issued invoice/purchase only, with something left',
    () async {
      final inv = await invoice();
      final d = (await db.getDocumentById(inv))!;
      expect(DocumentService.returnTypeFor(d), DocumentTypes.salesReturn);
      expect(
        DocumentService.returnTypeFor(d.copyWith(type: 'purchase')),
        DocumentTypes.purchaseReturn,
      );
      expect(
        DocumentService.returnTypeFor(d.copyWith(type: 'quotation')),
        isNull,
      );
      expect(
        DocumentService.returnTypeFor(d.copyWith(status: 'draft')),
        isNull,
      );
      expect(
        DocumentService.returnTypeFor(d.copyWith(status: 'cancelled')),
        isNull,
      );
    },
  );

  test('screen registered in ScreenAccessPolicy; PDF titles localized', () {
    // S2-R3: type-aware gate (either return permission; the screen checks
    // the original's type permission + view permission).
    expect(
      ScreenAccessPolicy.manifest[CreateReturnScreen]?.anyOfPermissions,
      [PermissionRegistry.salesReturn, PermissionRegistry.purchasesReturn],
    );
    for (final lang in ['ar', 'en']) {
      final l10n = AppLocalizations(lang);
      expect(l10n.creditNote, isNotEmpty);
      expect(l10n.debitNote, isNotEmpty);
      expect(l10n.creditNote, isNot(l10n.debitNote));
    }
  });
}
