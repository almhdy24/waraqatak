// S4-12: contact import helper (preview, duplicates skipped, one txn).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/contact.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/contact_import_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s412');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s4_12');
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
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('Arabic headers, types, duplicates (file + DB) skipped, preview '
      'writes nothing, apply audited', () async {
    await helper.insertContact(
      const Contact(name: 'Old', type: 'customer', phone: '0911'),
    );
    final csv =
        '\uFEFFالاسم,الهاتف,النوع,العنوان\n'
        'Ali,0912,عميل,Khartoum\n'
        'Sara,0913,مورد,\n'
        'ali,0999,customer,\n'
        'Other,0911,,\n'
        ',0914,customer,\n'
        'Bad,0915,vendor,\n'
        '\n';
    final before = (await db.query('contacts')).length;
    final p = await ContactImportService.preview(
      Uint8List.fromList(utf8.encode(csv)),
    );
    expect((await db.query('contacts')).length, before);
    expect(p.map((r) => r.issue).toList(), [
      null,
      null,
      'duplicate',
      'duplicate',
      'missing_name',
      'invalid_type',
    ]);
    expect(p[1].contact!.type, 'supplier');
    expect(await ContactImportService.apply(p), 2);
    final rows = await db.query('contacts', orderBy: 'id');
    expect(rows.length, before + 2);
    expect(rows.last['name'], 'Sara');
    expect(rows[rows.length - 2]['address'], 'Khartoum');
    expect(
      await db.query('audit_log', where: "action = 'contacts_imported'"),
      hasLength(1),
    );
  });

  test('S4-R: Windows-1256 file (Arabic Excel CSV) and the export formula '
      'prefix are read back as written', () async {
    // 'name,type,notes\nعلي,مورد,'=x\n' encoded as Windows-1256
    final bytes = Uint8List.fromList([
      110, 97, 109, 101, 44, 116, 121, 112, 101, 44, 110, 111, 116, 101, //
      115, 10, 218, 225, 237, 44, 227, 230, 209, 207, 44, 39, 61, 120, 10,
    ]);
    final p = await ContactImportService.preview(bytes);
    expect(p.single.issue, isNull);
    expect(p.single.contact!.name, 'علي');
    expect(p.single.contact!.type, 'supplier');
    expect(p.single.contact!.notes, '=x');
  });
}
