import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/backup_service.dart';
import 'package:warqatek/services/business_alerts_service.dart';
import 'package:warqatek/services/document_service.dart';

/// UX-1 X-09: «backup overdue» business alert.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await DatabaseHelper.instance.closeDatabase();
    tempDir = Directory.systemTemp.createTempSync('ux_backup_alert_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await DatabaseHelper.instance.database;
    await DatabaseHelper.instance.insertBusiness(
      const Business(
        name: 'x',
        ownerName: 'y',
        phone: '1',
        address: 'a',
        currencyCode: 'SDG',
      ),
    );
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<BusinessAlert?> backupAlert(DateTime now) async =>
      (await BusinessAlertsService.instance.compute(
        now: now,
      )).where((a) => a.type == BusinessAlertType.backupOverdue).firstOrNull;

  Future<void> addInvoice() async => DocumentService.createDocument(
    type: 'invoice',
    business: (await DatabaseHelper.instance.getFirstBusiness())!,
    items: const [DocumentItemInput(description: 'S', quantity: 1, price: 5)],
  );

  test('fresh install with no documents: no alert', () async {
    expect(await backupAlert(DateTime.now()), isNull);
  });

  test('data but never backed up: alert without a date', () async {
    await addInvoice();
    final a = await backupAlert(DateTime.now());
    expect(a, isNotNull);
    expect(a!.date, isNull);
    final ar = AppLocalizations('ar');
    expect(
      ar.alertMessage('backupOverdue', '1', '—'),
      contains('لا توجد نسخة احتياطية'),
    );
  });

  test('recent backup: none; older than 7 days: alert with its date', () async {
    await addInvoice();
    final last = DateTime(2026, 12, 1, 10);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      BackupService.settingLastBackupAt,
      last.toIso8601String(),
    );
    expect(await backupAlert(DateTime(2026, 12, 5)), isNull);
    final a = await backupAlert(DateTime(2026, 12, 12));
    expect(a?.date, last);
  });
}
