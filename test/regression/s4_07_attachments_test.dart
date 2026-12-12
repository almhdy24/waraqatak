// S4-07: document attachments (v64): file copied into the app folder, row
// + audit, per-type permission, soft delete, size limit, no figure change.
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/access/access_error.dart';
import 'package:warqatek/services/access/audit_service.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/attachment_service.dart';
import 'package:warqatek/services/document_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory tempDir;
  late Database db;
  late Business business;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    AuditService.instance.setTestingDeviceId('test-device-s407');
    SessionManager.enableInactivityTimer = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('s4_07');
    AttachmentService.rootOverride = tempDir;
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
  });

  tearDown(() async {
    SessionManager.instance.resetForTesting();
    await helper.closeDatabase();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('v64 table idempotent on an old DB', () async {
    final o = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await DatabaseHelper.ensureDocumentAttachments(o);
    await DatabaseHelper.ensureDocumentAttachments(o);
    expect(await o.query('document_attachments'), isEmpty);
    await o.close();
  });

  test('attach, list, remove; limits; permission by document type', () async {
    final inv = await DocumentService.createDocument(
      type: 'quotation',
      business: business,
      validUntil: DateTime.now().add(const Duration(days: 7)),
      items: [DocumentItemInput(description: 'x', quantity: 1, price: 5)],
    );
    final before = (await db.query(
      'documents',
      where: 'id = ?',
      whereArgs: [inv],
    ));
    final id = await AttachmentService.add(
      inv,
      '../../evil/receipt.jpg',
      Uint8List.fromList([1, 2, 3]),
    );
    final list = await AttachmentService.list(inv);
    expect(list.single.id, id);
    expect(list.single.fileName, 'receipt.jpg');
    expect(list.single.storedPath.startsWith(tempDir.path), isTrue);
    expect(File(list.single.storedPath).readAsBytesSync(), [1, 2, 3]);
    expect(
      await db.query('documents', where: 'id = ?', whereArgs: [inv]),
      before,
    );
    await expectLater(
      AttachmentService.add(inv, 'a', Uint8List(0)),
      throwsA(isA<AttachmentException>()),
    );
    await expectLater(
      AttachmentService.add(
        inv,
        'a',
        Uint8List(AttachmentService.maxBytes + 1),
      ),
      throwsA(isA<AttachmentException>()),
    );

    SessionManager.instance.setSessionForTesting(
      AppUser(
        id: 'u',
        workspaceId: AccessDao.defaultWorkspaceId,
        username: 'u',
        displayName: 'u',
        roleId: 'r',
        isOwner: false,
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      ),
      permissions: {PermissionRegistry.purchasesView},
    );
    await expectLater(AttachmentService.list(inv), throwsA(isA<AccessError>()));
    await expectLater(
      AttachmentService.remove(id),
      throwsA(isA<AccessError>()),
    );
    SessionManager.instance.resetForTesting();

    final path = list.single.storedPath;
    await AttachmentService.remove(id);
    expect(await AttachmentService.list(inv), isEmpty);
    expect(File(path).existsSync(), isFalse);
    expect(await db.query('document_attachments'), hasLength(1));
    expect(
      await db.query('audit_log', where: "action LIKE 'attachment_%'"),
      hasLength(2),
    );
  });

  test('S4-R: a stored path outside the document folder (restored or '
      'edited row) is never deleted nor shared', () async {
    final inv = await DocumentService.createDocument(
      type: 'quotation',
      business: business,
      validUntil: DateTime.now().add(const Duration(days: 7)),
      items: [DocumentItemInput(description: 'x', quantity: 1, price: 5)],
    );
    final victim = File('${tempDir.path}/victim.db')
      ..writeAsBytesSync([9, 9]);
    final other = await AttachmentService.add(
      inv,
      'b.jpg',
      Uint8List.fromList([1]),
    );
    final otherRow = (await AttachmentService.list(inv)).single;
    // rows as a backup could carry them
    final ids = <int>[];
    for (final path in [
      victim.path,
      '${tempDir.path}/attachments/$inv/../../victim.db',
      // a file of another document's folder
      otherRow.storedPath.replaceFirst(
        '/attachments/$inv/',
        '/attachments/${inv + 1}/',
      ),
    ]) {
      ids.add(
        await db.insert('document_attachments', {
          'document_id': inv,
          'file_name': 'x',
          'stored_path': path,
          'size_bytes': 2,
          'created_at': DateTime.now().toIso8601String(),
        }),
      );
    }
    Directory('${tempDir.path}/attachments/${inv + 1}').createSync();
    final foreign = File(
      otherRow.storedPath.replaceFirst(
        '/attachments/$inv/',
        '/attachments/${inv + 1}/',
      ),
    )..writeAsBytesSync([7]);
    for (final row in await AttachmentService.list(inv)) {
      if (row.id == other) {
        expect(await AttachmentService.fileOf(row), isNotNull);
      } else {
        expect(await AttachmentService.fileOf(row), isNull);
      }
    }
    for (final id in ids) {
      await AttachmentService.remove(id);
    }
    expect(victim.existsSync(), isTrue);
    expect(foreign.existsSync(), isTrue);
    // the genuine one is still removed with its file
    await AttachmentService.remove(other);
    expect(File(otherRow.storedPath).existsSync(), isFalse);
  });
}
