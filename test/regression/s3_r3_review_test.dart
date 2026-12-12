// S3-R3: review fixes for the Stage 3 tail (P1-1 / P1-2 live in the S3-09
// and S3-14 tests). Here: pre-v59 backup restore keeps the fixed-asset
// accounts, opening balances refuse register accounts, documents date filter
// matches plain YYYY-MM-DD rows.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/accounting/ledger.dart';
import 'package:warqatek/services/accounting/opening_balance_service.dart';
import 'package:warqatek/services/backup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s3r3');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s3_r3');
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
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    Accounts.setChart(const []);
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('restore of a pre-v59 backup re-seeds 1500/1590/6300', () async {
    final map =
        jsonDecode(await BackupService.buildBackupJsonForTest())
            as Map<String, dynamic>;
    final data = (map['data'] ?? map) as Map<String, dynamic>;
    (data['accounts'] as List).removeWhere(
      (r) => {'1500', '1590', '6300'}.contains((r as Map)['code']),
    );
    expect(
      await BackupService.restoreFromJsonMap(map, createSafetyBackup: false),
      isTrue,
    );
    final codes = (await (await helper.database).query(
      'accounts',
    )).map((r) => r['code']).toSet();
    expect(codes, containsAll(['1500', '1590', '6300']));
  });

  test('opening money balance refuses register accounts 1500/1590', () async {
    for (final code in ['1500', '1590']) {
      await expectLater(
        OpeningBalanceService.post(
          date: DateTime(2026, 1, 1),
          money: {code: 10},
        ),
        throwsA(isA<OpeningBalanceException>()),
      );
    }
  });

  test('documents page date filter matches plain YYYY-MM-DD rows', () async {
    await db.insert('documents', {
      'type': 'quotation',
      'document_number': 'Q-1',
      'date': '2026-05-10',
      'subtotal': 1,
      'total': 1,
      'status': 'issued',
    });
    final page = await helper.getDocumentsPage(
      from: DateTime(2026, 5, 10),
      to: DateTime(2026, 5, 10),
    );
    expect(page.map((d) => d.documentNumber), ['Q-1']);
  });
}
