// The sync diagnostics report is redacted by construction: secrets and
// personal data are pushed through every source the report reads (sync log
// codes and details, start-up events, status error, discovery result,
// device info, device names, contacts, licence key, group keys) and none
// may come out. Also the diagnostics page: copy and save.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart' hide SessionState;
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/localization/sync_strings.dart';
import 'package:warqatek/screens/sync/sync_diagnostics_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/app_ops_service.dart';
import 'package:warqatek/services/backup_service.dart';
import 'package:warqatek/sync/lan_discovery.dart';
import 'package:warqatek/sync/sync_diag_events.dart';
import 'package:warqatek/sync/sync_diagnostics.dart';
import 'package:warqatek/sync/sync_service.dart';
import 'package:warqatek/widgets/sync_widgets.dart';

final l = AppLocalizations('ar');

class FakeNet extends SyncNet {
  @override
  Future<List<String>> discover({Duration timeout = const Duration(milliseconds: 2500)}) async => const [];
  @override
  Future<NetState> state() async => const NetState(connected: true, local: true, metered: false, powerSave: false);
  @override
  Future<void> setSecure(bool on) async {}
  @override
  Future<bool> ping(String hostPort) async => false;
  @override
  Future<String?> probeSubnet(int port) async => null;
}

/// Secrets and personal data planted in every source.
const planted = [
  'أحمد', // Arabic customer / device name
  'عميل-سري',
  'SECRETCUSTOMER',
  'INV-SECRET-9',
  'shopkeeper@example.com',
  'shopkeeper',
  'example',
  '0912345678',
  'WQ-LIC-SECRET',
  'eyJSECRETTOKEN',
  'Bearer',
  'SECRETBUILD',
  'SN1234567890',
  '1234567890',
  'SECRETNOTE',
  '192.168.1.77',
  'secret-host',
  'token=',
  'https://',
  '/api/v1',
];

const poisonedDevice = {
  'release': '14 SECRETBUILD',
  'model': 'Galaxy A16 SN1234567890 shopkeeper@example.com',
  'abi': 'arm64-v8a; SECRETBUILD',
};

Widget app(Widget home) => LanguageProvider(
  langCode: 'ar',
  onChangeLanguage: (_) async {},
  child: MaterialApp(
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar'), Locale('en')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: home,
  ),
);

/// Every line is printable ASCII: no Arabic names, no free text from data.
void expectRedacted(String report, {List<String> also = const []}) {
  expect(RegExp(r'^[\x20-\x7E\n]*$').hasMatch(report), isTrue, reason: report);
  for (final s in [...planted, ...also]) {
    expect(report.contains(s), isFalse, reason: 'leaked "$s" in:\n$report');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final s = SyncService.instance;
  late Directory dir;
  late Database db;
  late MemorySecrets secrets;

  setUpAll(() async {
    FlutterSecureStorage.setMockInitialValues({'license_key': 'WQ-LIC-SECRET-1234'});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    dir = Directory.systemTemp.createTempSync('sync-diag-');
    BackupService.safetyBackupOverride = () async => 'test-safety-backup';
  });

  tearDown(() async {
    await s.debugReset();
    await db.close();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'license_key': 'WQ-LIC-SECRET-1234',
      // A tampered events list: free text, unknown keys, non-numbers.
      DiagEvents.key: jsonEncode([
        {'at': 'shopkeeper@example.com', 'code': 'shopkeeper@example.com', 'note': 'SECRETNOTE', 'phone_0912345678': 5},
        {'at': '2026-12-01T10:00:00Z', 'code': 'premigration_copy_skipped_low_space', 'db_mib': 90, 'free_mib': 40, 'ms': 'SECRETNOTE'},
        {'at': '2026-12-01T10:00:05Z', 'code': 'db_upgrade_done', 'ms': 3210},
      ]),
    });
    await s.debugReset();
    db = await databaseFactoryFfi.openDatabase(
      p.join(dir.path, 'diag-${DateTime.now().microsecondsSinceEpoch}.db'),
      options: OpenDatabaseOptions(
        version: DatabaseHelper.dbVersion,
        onConfigure: (d) => d.execute('PRAGMA foreign_keys = ON'),
        onCreate: (d, v) => DatabaseHelper.instance.createTablesForTest(d, v),
      ),
    );
    await db.insert('contacts', {'name': 'عميل-سري أحمد SECRETCUSTOMER', 'phone': '0912345678'});
    secrets = MemorySecrets();
    s.debugConfigure(db: db, secrets: secrets, net: FakeNet(), licenceActive: true);
    AppOpsService.instance.debugSetConfig({'sync_enabled': true, 'sync_relay_enabled': false});
  });

  test('start-up report (no database): versions, codes and numbers only', () async {
    final r = await SyncDiagnostics.startupReport(deviceInfo: poisonedDevice);
    expectRedacted(r);
    expect(r, contains('app: '));
    expect(r, contains('android: ?'));
    expect(r, contains('device: Galaxy A16\n'));
    expect(r, contains('abi: ?'));
    expect(r, contains('sync contract: v1.0.0-rc.3, protocol $protocolVersion'));
    expect(r, contains('relay host: api.almhdy24.com'));
    expect(r, contains('premigration_copy_skipped_low_space db_mib=90 free_mib=40'));
    expect(r, contains('db_upgrade_done ms=3210'));
    expect(r, contains(' other'));
  });

  test('clean device info is kept as is', () async {
    final r = await SyncDiagnostics.startupReport(
      deviceInfo: {'release': '14', 'model': 'samsung SM-A165F', 'abi': 'arm64-v8a'},
    );
    expect(r, contains('android: 14\n'));
    expect(r, contains('device: samsung SM-A165F\n'));
    expect(r, contains('abi: arm64-v8a\n'));
  });

  test('sync log: successful sessions read as successes, not as errors', () {
    expect(l.syncLogText('session_lan_ok'), 'تمت المزامنة عبر الواي فاي');
    expect(l.syncLogText('session_relay_ok'), 'تمت المزامنة عبر الإنترنت');
    expect(l.syncLogText('session_lan_ok'), isNot(l.syncErrorText('session_lan_ok')));
    expect(l.syncLogText('clock_skew'), l.syncErrorText('clock_skew'));
    // Informational events never read as failures.
    expect(l.syncLogLine('info', 'baseline_done'), isNot(l.syncErrorText('baseline_done')));
    expect(l.syncLogLine('info', 'baseline_done'), 'سُجّل نشاط للمزامنة');
    expect(l.syncLogLine('info', 'baseline_done'), isNot(contains('baseline_done')));
    expect(l.syncLogLine('info', 'stock_baseline'), 'اكتمل تجهيز بيانات المخزون');
    expect(l.syncLogLine('info', 'link_delivered_to_pc'), 'أُرسلت دعوة الربط إلى الكمبيوتر');
    expect(l.syncLogLine('info', 'key_delivery'), 'تم تحديث الاتصال الآمن');
    expect(l.syncLogLine('info', 'snapshot_not_newer'), 'البيانات الحالية أحدث أو مماثلة');
    expect(l.syncLogLine('warn', 'flags_missing'), l.syncErrorText('flags_missing'));
    expect(l.syncLogLine('warn', 'flags_offline'), l.syncErrorText('offline'));
    expect(l.syncLogLine('warn', 'short_code_server_busy'), l.syncErrorText('server_busy'));
    expect(l.syncLogLine('error', 'clock_skew'), l.syncErrorText('clock_skew'));
  });

  test('device model class: allow-listed words and model codes only', () {
    expect(SyncDiagnostics.modelClass('samsung SM-A165F'), 'samsung SM-A165F');
    expect(SyncDiagnostics.modelClass('Xiaomi Redmi Note 12 Pro'), 'Xiaomi Redmi Note 12 Pro');
    expect(SyncDiagnostics.modelClass('Google Pixel 7a'), 'Google Pixel 7a');
    expect(SyncDiagnostics.modelClass('Galaxy A16 shopkeeper@example.com Ahmed shop'), 'Galaxy A16');
    expect(SyncDiagnostics.modelClass('SN1234567890 0912345678'), 'unknown');
    expect(SyncDiagnostics.modelClass('هاتف أحمد'), 'unknown');
    expect(SyncDiagnostics.modelClass(null), 'unknown');
  });

  test('full report of a linked phone: everything poisoned, nothing leaks', () async {
    await s.found(name: 'هاتف أحمد shopkeeper@example.com');
    await s.idle();
    expect(s.isLinked, isTrue);
    final store = db;
    await store.insert('sync_log', {
      'at': DateTime.now().toUtc().toIso8601String(),
      'level': 'error',
      'code': 'Bearer eyJSECRETTOKEN',
      'detail': 'licence WQ-LIC-SECRET-1234 contact عميل-سري',
    });
    await store.insert('sync_log', {
      'at': DateTime.now().toUtc().toIso8601String(),
      'level': 'info',
      'code': 'session_lan_ok',
      'detail': 'ms=412',
    });
    await store.insert('sync_log', {
      'at': DateTime.now().toUtc().toIso8601String(),
      'level': 'SECRETNOTE',
      'code': 'relay_timeout',
      'detail': 'ms=12 token=eyJSECRETTOKEN',
    });
    s.status.value = s.status.value.copyWith(error: 'token=eyJSECRETTOKEN shopkeeper@example.com');
    s.lastDiscovery = 'secret-host 192.168.1.77';
    s.lastDiscoveryNsd = 2;

    final r = await SyncDiagnostics.fullReport(service: s, deviceInfo: poisonedDevice);

    // Key material, the full device id and the group id never appear.
    final id = s.engine!.deviceId;
    final keyish = <String>[
      id,
      s.engine!.group!,
      for (final m in RegExp(r'[A-Za-z0-9+/=_-]{16,}').allMatches(secrets.keyring ?? '')) m.group(0)!,
      base64.encode(secrets.device!),
      secrets.device!.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
    ].where((x) => x.length >= 16).toList();
    expectRedacted(r, also: keyish);
    // Synthetic sample for the docs (inputs above are planted test values).
    Directory('build/sync-reports').createSync(recursive: true);
    File('build/sync-reports/diagnostics_sample.txt').writeAsStringSync(r);
    // ignore: avoid_print
    print('[diagnostics sample]\n$r[end sample]');

    expect(r, contains('this device: ${id.substring(0, 6)}\n'));
    expect(r, contains('${id.substring(0, 6)} android admin (this)'));
    expect(r, contains('devices: 1 active, 0 unlinked'));
    expect(r, contains('linked: true'));
    expect(r, contains('last error: other'));
    expect(r, contains('PC discovery: other, NSD services seen: 2'));
    expect(r, contains('flags: sync_enabled=true relay_enabled=false'));
    expect(r, matches(RegExp(r'counts: pending marks \d+, unsent changes \d+, open conflicts \d+')));
    expect(r, contains('info session_lan_ok 412 ms'));
    expect(r, contains('other relay_timeout\n'));
    expect(r, contains('error other\n'));
    expect(r, contains('relay host: api.almhdy24.com'));
    // At most 50 sync events.
    final events = r.split('sync events (newest first):\n').last.trim().split('\n');
    expect(events.length, lessThanOrEqualTo(50));
  });

  test('more than 50 log rows: only the newest 50 are reported', () async {
    await s.found(name: 'x');
    await s.idle();
    final store = db;
    for (var i = 0; i < 80; i++) {
      await store.insert('sync_log', {'at': DateTime.now().toUtc().toIso8601String(), 'level': 'info', 'code': 'filler_$i'});
    }
    final r = await SyncDiagnostics.fullReport(service: s, deviceInfo: const {});
    final events = r.split('sync events (newest first):\n').last.trim().split('\n');
    expect(events, hasLength(50));
    expect(events.first, contains('filler_79'));
    expect(r, isNot(contains('filler_29\n')));
  });

  testWidgets('Copy details keeps the unknown issue code out of ordinary text', (tester) async {
    String? clip;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clip = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(app(Scaffold(body: SyncIssueView('strange_thing', service: s))));
    expect(find.textContaining('strange_thing'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('issue_copy')));
    for (var i = 0; i < 30 && clip == null; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump();
    }
    expect(clip, startsWith('code: strange_thing\n'));
    expectRedacted(clip!);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('diagnostics page: shows the report, copy and save write exactly it', (tester) async {
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    String? clip;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clip = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    String? savedName;
    List<int>? savedBytes;
    await tester.pumpWidget(app(SyncDiagnosticsScreen(
      service: s,
      deviceInfo: poisonedDevice,
      saveFile: (name, bytes) async {
        savedName = name;
        savedBytes = bytes;
        return true;
      },
    )));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump();
    }
    expect(find.text(l.diagTitle), findsOneWidget);
    final shown = tester.widget<SelectableText>(find.byKey(const ValueKey('diag_report'))).data!;
    expectRedacted(shown);

    await tester.tap(find.byKey(const ValueKey('diag_copy')));
    await tester.pump();
    expect(clip, shown);
    expect(find.text(l.copied), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));

    await tester.tap(find.byKey(const ValueKey('diag_save')));
    await tester.pump();
    expect(savedName, matches(RegExp(r'^waraqatak-sync-diagnostics-\d{4}-\d{2}-\d{2}\.txt$')));
    expect(utf8.decode(savedBytes!), shown);
    expect(find.text(l.diagSaved), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });
}
