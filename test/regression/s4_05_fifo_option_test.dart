// S4-05: FIFO costing option (default OFF). Valuation view only: books,
// journal and parity stay on weighted average.
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/fifo_valuation_service.dart';
import 'package:warqatek/services/product_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;
  late int pid;
  late Business business;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s405');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s4_05');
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
      purchasePrice: 10,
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

  test('pure replay: oldest layers consumed first; oversold unreliable', () {
    final r = FifoValuationService.replay([
      (quantity: 10, unitCost: 10),
      (quantity: 10, unitCost: 20),
      (quantity: -15, unitCost: null),
    ]);
    expect(r.quantity, 5);
    expect(r.value, 100);
    expect(r.reliable, isTrue);
    final o = FifoValuationService.replay([
      (quantity: -2, unitCost: null),
      (quantity: 5, unitCost: 4),
    ]);
    expect(o.quantity, 3);
    expect(o.value, 12);
    expect(o.reliable, isFalse);
  });

  test('default OFF; valuation differs from average while the book, '
      'journal and parity do not move; toggle audited', () async {
    expect(await FifoValuationService.isEnabled(), isFalse);
    await DocumentService.createDocument(
      type: 'purchase',
      business: business,
      date: DateTime.now(),
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 10,
          price: 20,
          productId: pid,
        ),
      ],
    );
    await DocumentService.createDocument(
      type: 'invoice',
      business: business,
      date: DateTime.now(),
      items: [
        DocumentItemInput(
          description: 'p',
          quantity: 15,
          price: 100,
          productId: pid,
        ),
      ],
    );
    final avgBefore = (await helper.getProductById(pid))!.averageCost;
    final je = (await db.query('journal_entries')).length;
    await FifoValuationService.setEnabled(true);
    final v = (await FifoValuationService.valuation()).single;
    expect(v.bookQuantity, 5);
    expect(v.fifoQuantity, 5);
    expect(v.bookValue, closeTo(5 * 15, 1e-9)); // average 15
    expect(v.fifoValue, closeTo(5 * 20, 1e-9)); // newest layer left
    expect(v.reliable, isTrue);
    expect((await helper.getProductById(pid))!.averageCost, avgBefore);
    expect((await db.query('journal_entries')).length, je);
    await JournalBackfillService.verifyParity();
    expect(
      await db.query('audit_log', where: "action = 'fifo_costing_changed'"),
      hasLength(1),
    );
  });
}
