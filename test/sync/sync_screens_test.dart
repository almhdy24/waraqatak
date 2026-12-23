// A stuck test fails after 90 s instead of the 10-minute default, so the
// tests after it still run and CI reports which one hung.
@Timeout(Duration(seconds: 90))
library;

// Widget tests for the Android sync screens (contract 12), RTL Arabic on a
// phone-sized screen: status, joining the PC by scan or pasted text,
// inviting a PC with the link text, conflicts, errors, Wi-Fi help, mobile
// data and the flags-off path.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart' hide SessionState;
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/localization/sync_strings.dart';
import 'package:warqatek/screens/sync/join_group_screen.dart';
import 'package:warqatek/screens/sync/link_device_screen.dart';
import 'package:warqatek/screens/sync/sync_screen.dart';
import 'package:warqatek/screens/sync/sync_qr_scan_screen.dart';
import 'package:warqatek/services/access/session_manager.dart';
import 'package:warqatek/services/app_ops_service.dart';
import 'package:warqatek/services/backup_service.dart';
import 'package:warqatek/services/license_service.dart';
import 'package:warqatek/sync/invite_delivery.dart';
import 'package:warqatek/sync/lan_discovery.dart';
import 'package:warqatek/sync/sync_gate.dart';
import 'package:warqatek/sync/sync_service.dart';
import 'package:warqatek/widgets/app_confirm_dialog.dart';
import 'package:warqatek/widgets/sync_presentation.dart';
import 'package:warqatek/widgets/sync_widgets.dart';

final l = AppLocalizations('ar');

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

/// Lets real database I/O finish and the UI catch up (several round trips).
Future<void> io(WidgetTester tester, [int rounds = 12]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump();
  }
}

Future<void> tapKey(WidgetTester tester, String key) async {
  final control = find.byKey(ValueKey(key));
  await tester.ensureVisible(control);
  await tester.pump();
  await tester.tap(control);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> cancelConfirmation(WidgetTester tester, String title, String message) async {
  final dialog = find.byType(AppConfirmDialog);
  expect(dialog, findsOneWidget);
  expect(tester.widget<AppConfirmDialog>(dialog).title, title);
  expect(tester.widget<AppConfirmDialog>(dialog).message, message);
  expect(tester.widget<AppConfirmDialog>(dialog).isDestructive, isTrue);
  await tester.tap(find.descendant(of: dialog, matching: find.text(l.cancel)));
  // Bounded pumps, not pumpAndSettle: a sync running in the background keeps
  // the status spinner animating, so "settled" may never come.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  expect(dialog, findsNothing);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final s = SyncService.instance;
  late Directory dir;
  late Database db;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SessionManager.instance.setMultiUserEnabledForTesting(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    dir = Directory.systemTemp.createTempSync('sync-ui-');
    db = await databaseFactoryFfi.openDatabase(
      p.join(dir.path, 'ui.db'),
      options: OpenDatabaseOptions(
        version: DatabaseHelper.dbVersion,
        onConfigure: (d) => d.execute('PRAGMA foreign_keys = ON'),
        onCreate: (d, v) => DatabaseHelper.instance.createTablesForTest(d, v),
      ),
    );
    BackupService.safetyBackupOverride = () async => 'test-safety-backup';
  });

  tearDownAll(() async {
    await s.debugReset();
    await db.close();
  });

  setUp(() async {
    await s.debugReset();
    s.debugConfigure(db: db, secrets: MemorySecrets(), net: FakeNet(), licenceActive: true, client: fakeRelay);
    AppOpsService.instance.debugSetConfig({});
  });

  /// A phone screen (contract 12: designed for the phone).
  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  testWidgets('not linked: plain intro, link and start blocked while the service is off', (tester) async {
    phone(tester);
    // Switched off by the server (received), not "never received".
    AppOpsService.instance.debugSetConfig({'sync_enabled': false, 'sync_relay_enabled': false});
    await tester.pumpWidget(app(const SyncScreen()));
    await io(tester);
    expect(find.text(l.syncIntro), findsOneWidget);
    expect(find.text(l.syncBlockText(SyncBlock.serviceOff)), findsOneWidget);
    final join = tester.widget<ButtonStyleButton>(find.byKey(const ValueKey('sync_join')));
    expect(join.onPressed, isNull);
    final start = tester.widget<ButtonStyleButton>(find.byKey(const ValueKey('sync_start')));
    expect(start.onPressed, isNull);
    expect(find.text(l.syncLinkToPc), findsWidgets);
    expect(find.text(l.syncReplaceSummary), findsOneWidget);
    expect(find.text(l.syncLimits), findsNothing);
    await tapKey(tester, 'sync_limits');
    expect(find.text(l.syncLimits), findsOneWidget);
    expect(find.text(l.syncPrivacy), findsNothing);
    await tapKey(tester, 'sync_more');
    expect(find.byKey(const ValueKey('sync_diagnostics')), findsOneWidget);
    await tapKey(tester, 'sync_privacy');
    await tester.scrollUntilVisible(find.text(l.syncPrivacy), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text(l.syncPrivacy), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fresh install, flags never received: says so instead of "switched off"', (tester) async {
    phone(tester);
    AppOpsService.instance.debugSetConfig({});
    await tester.pumpWidget(app(const SyncScreen()));
    await io(tester);
    expect(find.text(l.syncBlockText(SyncBlock.serviceOff)), findsNothing);
    expect(find.text(l.syncErrorText('flags_missing')), findsOneWidget);
    expect(s.lastFlagsIssue, 'flags_missing');
    // A way forward: retry, not only disabled buttons.
    expect(find.byKey(const ValueKey('sync_flags_retry')), findsOneWidget);
  });

  testWidgets('join: an unconfirmed licence does not disable the buttons that confirm it', (tester) async {
    phone(tester);
    AppOpsService.instance.debugSetConfig({'sync_enabled': true, 'sync_relay_enabled': true});
    // Licence active locally, never confirmed online (fresh install).
    expect(await tester.runAsync(s.startBlock), SyncBlock.licenceNeedsInternet);
    await tester.pumpWidget(app(JoinGroupScreen(scanner: (_) async => null)));
    await io(tester);
    final scan = tester.widget<ButtonStyleButton>(find.byKey(const ValueKey('join_scan')));
    expect(scan.onPressed, isNotNull);
  });

  testWidgets('join: empty paste says so; a code mismatch has its own guidance', (tester) async {
    phone(tester);
    AppOpsService.instance.debugSetConfig({'sync_enabled': true, 'sync_relay_enabled': true});
    s.debugLicenceConfirmedAt = DateTime.now();
    await tester.pumpWidget(app(JoinGroupScreen(scanner: (_) async => const QrScanResult.paste())));
    await io(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('join_scan')));
    await tester.tap(find.byKey(const ValueKey('join_scan')));
    await io(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('join_continue')));
    await tester.tap(find.byKey(const ValueKey('join_continue')));
    await io(tester);
    expect(find.text(l.syncErrorText('paste_empty')), findsOneWidget);
    expect(l.syncErrorText('code_mismatch'), contains('ألغِ ربط هذا الهاتف'));
    expect(l.syncErrorText('qr_expired_join'), contains('على الكمبيوتر'));
  });

  testWidgets('switches on but no licence: licence message', (tester) async {
    phone(tester);
    s.debugConfigure(licenceActive: false);
    AppOpsService.instance.debugSetConfig({'sync_enabled': true, 'sync_relay_enabled': true});
    await tester.pumpWidget(app(const SyncScreen()));
    await io(tester);
    expect(find.text(l.syncBlockText(SyncBlock.licenceNeeded)), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_open_licence')), findsOneWidget);
  });

  testWidgets('switches on and licence active: linking to the PC is offered', (tester) async {
    phone(tester);
    AppOpsService.instance.debugSetConfig({'sync_enabled': true, 'sync_relay_enabled': true});
    await tester.pumpWidget(app(const SyncScreen()));
    await io(tester);
    expect(find.byKey(const ValueKey('sync_check_licence')), findsOneWidget);
    // The licence was never confirmed by the server yet: linking still
    // starts (it confirms online first), the message is not an error.
    final join = tester.widget<ButtonStyleButton>(find.byKey(const ValueKey('sync_join')));
    expect(join.onPressed, isNotNull);
  });

  testWidgets('linked over the local network: status, last sync, actions, conflicts', (tester) async {
    s.status.value = SyncStatus(
      linked: true,
      block: SyncBlock.none,
      link: SyncLink.local,
      admin: true,
      conflicts: 2,
      lastSync: DateTime(2026, 12, 1, 10, 30),
    );
    await tester.pumpWidget(app(const SyncScreen()));
    await io(tester);
    expect(find.byKey(const ValueKey('sync_status_text')), findsOneWidget);
    expect(find.text(l.syncStatusReview), findsOneWidget);
    expect(find.text(l.syncConflicts), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_conflicts_tile')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_pause')), findsNothing);
    expect(find.byKey(const ValueKey('sync_leave')), findsNothing);
    expect(find.text(l.syncStatusLocal), findsOneWidget);
    expect(find.textContaining(l.syncLastAt('').trim()), findsOneWidget);
    await tapKey(tester, 'sync_more');
    expect(find.text(l.syncNow), findsOneWidget);
    expect(find.text(l.linkDevice), findsOneWidget);
    expect(find.text(l.syncPause), findsOneWidget);
    expect(find.text('2'), findsWidgets);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('sync_mobile_data')), 300, scrollable: find.byType(Scrollable).first);
    expect(find.byKey(const ValueKey('sync_mobile_data')), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('sync_lan_help')), 300, scrollable: find.byType(Scrollable).first);
    expect(find.byKey(const ValueKey('sync_lan_help')), findsOneWidget);
    await tapKey(tester, 'sync_danger');
    await tester.scrollUntilVisible(find.text(l.leaveGroup), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text(l.leaveGroup), findsOneWidget);
  });

  test('status priorities distinguish an unloaded roster, active peers and temporary issues', () {
    const status = SyncStatus(linked: true, admin: true, block: SyncBlock.none, link: SyncLink.internet);
    const pc = SyncDevice(id: 'pc', name: 'PC', platform: 'windows', admin: false, revoked: false, me: false);
    const old = SyncDevice(id: 'old', name: 'Old', platform: 'windows', admin: false, revoked: true, me: false);
    expect(SyncPresentation.resolve(status).headline, SyncHeadline.active);
    expect(SyncPresentation.resolve(status, devices: [pc]).headline, SyncHeadline.active);
    expect(SyncPresentation.resolve(status, devices: [old]).primary, SyncPrimary.link);
    final offline = status.copyWith(error: 'server_unreachable');
    expect(SyncPresentation.resolve(offline, devices: []).headline, SyncHeadline.waiting);
    expect(SyncPresentation.resolve(offline.copyWith(conflicts: 2)).primary, SyncPrimary.review);
    final incomplete = offline.copyWith(conflicts: 2, needsSnapshot: true);
    expect(SyncPresentation.resolve(incomplete).headline, SyncHeadline.waitingData);
    expect(SyncPresentation.resolve(incomplete.copyWith(error: 'paid_mismatch')).primary, SyncPrimary.openHealth);
    expect(SyncPresentation.resolve(incomplete.copyWith(firstSync: true)).headline, SyncHeadline.receiving);
    expect(SyncPresentation.resolve(status.copyWith(link: SyncLink.paused)).primary, SyncPrimary.resume);
    expect(SyncPresentation.resolve(status.copyWith(error: 'mobile_data_off')).primary, SyncPrimary.mobileData);
    expect(SyncPresentation.resolve(status.copyWith(block: SyncBlock.serviceOff)).primary, SyncPrimary.none);
    expect(SyncPresentation.resolve(status.copyWith(block: SyncBlock.serviceOff),
        lastFlagsIssue: 'offline').primary, SyncPrimary.retryFlags);
    final stale = status.copyWith(block: SyncBlock.licenceNeedsInternet);
    expect(SyncPresentation.resolve(stale, lastLicenceIssue: 'licence_invalid').primary, SyncPrimary.openLicence);
    expect(SyncPresentation.resolve(stale, lastLicenceIssue: 'offline').explanation(l), l.syncErrorText('offline'));
  });

  testWidgets('sync is labelled Beta, with a backup note on its home', (tester) async {
    phone(tester);
    s.status.value = const SyncStatus(linked: true, block: SyncBlock.none, link: SyncLink.offline, admin: true);
    await tester.pumpWidget(app(const SyncScreen()));
    await io(tester);
    expect(find.byKey(const ValueKey('sync_beta_badge')), findsOneWidget);
    expect(find.text(l.syncBetaBadge), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_beta_note')), findsOneWidget);
    expect(find.text(l.syncBetaNote), findsOneWidget);
    expect(l.syncBetaBadge, 'تجريبي');
  });

  testWidgets('zero conflicts hide review and no safety backup hides restore even in the danger zone', (tester) async {
    phone(tester);
    s.status.value = const SyncStatus(linked: true, block: SyncBlock.none, link: SyncLink.offline, admin: true);
    await tester.pumpWidget(app(const SyncScreen()));
    expect(find.text(l.syncStatusReady), findsNothing, reason: 'wait for the roster');
    await io(tester);
    expect(find.text(l.syncStatusReady), findsOneWidget);
    expect(find.text(l.syncNoPcYet), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_link')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_now')), findsNothing);
    expect(find.byKey(const ValueKey('sync_conflicts_tile')), findsNothing);
    await tapKey(tester, 'sync_more');
    expect(find.byKey(const ValueKey('sync_now')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_link')), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byKey(const ValueKey('sync_mobile_data'))).value, isTrue);
    await tapKey(tester, 'sync_danger');
    expect(await tester.runAsync(s.safetyBackupPath), isNull);
    expect(find.byKey(const ValueKey('sync_rollback')), findsNothing);
    expect(find.byKey(const ValueKey('sync_conflicts_tile')), findsNothing);
    await tapKey(tester, 'sync_leave');
    await cancelConfirmation(tester, l.leaveGroup, l.leaveExplain);
    expect(s.status.value.linked, isTrue);
  });

  testWidgets('a safety backup makes restore available only inside the danger zone', (tester) async {
    phone(tester);
    s.debugLicenceConfirmedAt = DateTime.now();
    // The same environment as the invitation test, so the sync that
    // found() starts in the background completes (relay reachable through
    // the fake, a fingerprint without a device id, an installation key).
    s.debugRelayAvailable = true;
    s.debugHardwareFingerprint = 'f' * 64;
    await tester.runAsync(LicenseService.instance.getOrCreateInstallationKey);
    await tester.runAsync(() => s.found(name: 'هاتف'));
    expect(await tester.runAsync(s.safetyBackupPath), 'test-safety-backup');
    await tester.pumpWidget(app(const SyncScreen()));
    await io(tester);
    expect(find.byKey(const ValueKey('sync_rollback')), findsNothing);
    await tapKey(tester, 'sync_danger');
    expect(find.byKey(const ValueKey('sync_rollback')), findsOneWidget);
    await tapKey(tester, 'sync_rollback');
    await cancelConfirmation(tester, l.rollbackTitle, l.rollbackExplain);
    expect(s.isLinked, isTrue);
    expect(await tester.runAsync(s.safetyBackupPath), 'test-safety-backup');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(s.leave);
  });

  testWidgets('pending receipt stays visible through pause and a blocking licence check', (tester) async {
    phone(tester);
    s.status.value = const SyncStatus(
      linked: true, block: SyncBlock.none, link: SyncLink.internet, needsSnapshot: true, conflicts: 1,
    );
    await tester.pumpWidget(app(const SyncScreen()));
    await io(tester);
    expect(find.text(l.syncStatusWaitingData), findsOneWidget);
    expect(find.text(l.syncStatusInternet), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_conflicts_tile')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_restore_notice')), findsOneWidget);
    expect(find.text(l.syncRestoreBanner), findsOneWidget);
    expect(find.text(l.joinComplete), findsNothing);
    s.status.value = s.status.value.copyWith(block: SyncBlock.paused, link: SyncLink.paused);
    await tester.pump();
    expect(find.text(l.syncStatusPaused), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_restore_notice')), findsOneWidget);
    s.status.value = s.status.value.copyWith(block: SyncBlock.licenceNeeded, link: SyncLink.attention);
    await tester.pump();
    expect(find.byKey(const ValueKey('sync_open_licence')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_restore_notice')), findsOneWidget);
    s.status.value = s.status.value.copyWith(block: SyncBlock.none, link: SyncLink.syncing, needsSnapshot: false);
    await tester.pump();
    expect(find.byKey(const ValueKey('sync_restore_notice')), findsNothing);
    expect(tester.widget<ButtonStyleButton>(find.byKey(const ValueKey('sync_now'))).onPressed, isNull);
    await io(tester);
  });

  testWidgets('phone setup discloses backup and stock preparation before starting', (tester) async {
    phone(tester);
    AppOpsService.instance.debugSetConfig({'sync_enabled': true, 'sync_relay_enabled': true});
    s.debugLicenceConfirmedAt = DateTime.now();
    await tester.pumpWidget(app(const SyncScreen()));
    await io(tester);
    await tapKey(tester, 'sync_start');
    final dialog = tester.widget<AppConfirmDialog>(find.byType(AppConfirmDialog));
    expect(dialog.message, contains(l.syncStartNote));
    expect(dialog.message, contains(l.syncPrivacy));
    await tester.tap(find.text(l.cancel));
    await tester.pumpAndSettle();
    expect(s.isLinked, isFalse);
  });

  testWidgets('errors and paused state in plain words', (tester) async {
    s.status.value = const SyncStatus(
      linked: true,
      block: SyncBlock.paused,
      link: SyncLink.paused,
      error: 'clock_skew',
    );
    await tester.pumpWidget(app(const SyncScreen()));
    await io(tester);
    expect(find.text(l.syncStatusPaused), findsOneWidget);
    expect(find.text(l.syncErrorText('clock_skew')), findsNothing);
    await tapKey(tester, 'sync_more');
    await tester.ensureVisible(find.text(l.syncViewDetails));
    await tester.tap(find.text(l.syncViewDetails));
    await tester.pumpAndSettle();
    expect(find.text(l.syncErrorText('clock_skew')), findsOneWidget);
    expect(find.text(l.syncResume), findsOneWidget);
    expect(l.syncErrorText('licence_required'), isNot(l.syncErrorText('anything')));
    // A stale licence stamp (428) and an inactive licence (402) are
    // different problems with different messages.
    expect(l.syncErrorText('hello_required'), l.syncErrorText('licence_stale'));
    expect(l.syncErrorText('licence_required'), l.syncErrorText('licence_invalid'));
    expect(l.syncErrorText('hello_required'), isNot(l.syncErrorText('licence_required')));
  });

  testWidgets('status chip: hidden while off, shows the link and opens sync', (tester) async {
    final n = ValueNotifier(const SyncStatus());
    Widget? opened;
    await tester.pumpWidget(app(Scaffold(body: SyncStatusChip(notifier: n, onOpen: (w) async => opened = w))));
    expect(find.byKey(const ValueKey('sync_status_chip')), findsNothing);
    n.value = const SyncStatus(linked: true, block: SyncBlock.none, link: SyncLink.internet);
    await tester.pump();
    expect(find.text(l.syncStatusActive), findsOneWidget);
    expect(tester.widget<Text>(find.text(l.syncStatusActive)).maxLines, 1);
    await tester.tap(find.byKey(const ValueKey('sync_status_chip')));
    await tester.pump();
    expect(opened, isA<SyncHomeRoute>());
    n.value = const SyncStatus(linked: true, block: SyncBlock.serviceOff, link: SyncLink.attention);
    await tester.pump();
    expect(find.text(l.syncServiceUnavailable), findsOneWidget);
    n.value = const SyncStatus(linked: true, block: SyncBlock.none, link: SyncLink.attention);
    await tester.pump();
    expect(find.text(l.syncStatusAttention), findsOneWidget);
  });

  testWidgets('Wi-Fi help explains the same network and the internet fallback', (tester) async {
    await tester.pumpWidget(app(Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => showLanHelp(c), child: const Text('x'))))));
    await tester.tap(find.text('x'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('lan_help_steps')), findsOneWidget);
    expect(find.text(l.lanHelpSteps), findsOneWidget);
  });

  testWidgets('invite a PC: QR, copy link text, request with code, approve', (tester) async {
    phone(tester);
    s.debugRelayAvailable = true;
    s.debugHardwareFingerprint = 'f' * 64;
    // An activated device has its installation key (the relay's licence
    // check needs it); without one the invite says so (licence_not_activated).
    await tester.runAsync(LicenseService.instance.getOrCreateInstallationKey);
    await tester.runAsync(() => s.found(name: 'هاتف'));
    expect(s.isLinked, isTrue);
    final rec = FakeNet();
    final before = SyncNet.instance;
    SyncNet.instance = rec;
    addTearDown(() => SyncNet.instance = before);
    QrScanResult? result;
    await tester.pumpWidget(app(LinkDeviceScreen(scanner: (_) async {
      await rec.setSecure(false);
      return result;
    })));
    // Invite setup does real database and secure-storage work. The QR is hidden.
    for (var i = 0; i < 60 && find.byKey(const ValueKey('link_scan_pc')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    expect(find.byKey(const ValueKey('link_error')), findsNothing);
    expect(find.byKey(const ValueKey('link_scan_pc')), findsOneWidget);
    expect(find.text(l.linkStep1), findsOneWidget);
    expect(find.byKey(const ValueKey('link_qr')), findsNothing);
    expect(find.byKey(const ValueKey('link_short_code')), findsNothing);
    expect(find.byKey(const ValueKey('link_copy_text')), findsNothing);
    expect(rec.secure, [true], reason: 'the QR and the code are secret: FLAG_SECURE on');
    await tapKey(tester, 'link_scan_pc');
    expect(rec.secure, [true, false, true], reason: 'Back restores the secure invitation');
    expect(find.byKey(const ValueKey('link_short_code')), findsNothing);
    await tapKey(tester, 'link_alternatives');
    expect(find.byKey(const ValueKey('link_short_code')), findsOneWidget);
    expect(find.byKey(const ValueKey('link_qr')), findsNothing);
    await tapKey(tester, 'link_show_qr');
    expect(find.byKey(const ValueKey('link_qr')), findsOneWidget);
    expect(find.byKey(const ValueKey('link_copy_text')), findsOneWidget);
    expect(find.text(l.invitePcNote), findsOneWidget);
    final qrText = tester.widget<SyncQr>(find.byType(SyncQr)).data;
    await tester.ensureVisible(find.text(l.linkOtherMethods));
    await tester.tap(find.text(l.linkOtherMethods));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('link_short_code')), findsNothing);
    result = const QrScanResult.alternatives();
    await tapKey(tester, 'link_scan_pc');
    expect(rec.secure, [true, false, true, false, true]);
    expect(find.byKey(const ValueKey('link_short_code')), findsOneWidget);
    expect(find.byKey(const ValueKey('link_copy_text')), findsOneWidget);
    final inv0 = s.debugInvite!;
    expect(inv0.shortCode, hasLength(10));
    final shortCode = tester.widget<SelectableText>(find.byKey(const ValueKey('link_short_code')));
    expect(shortCode.data, InviteDelivery.formatCode(inv0.shortCode!));
    expect(shortCode.textDirection, TextDirection.ltr);
    final codeSlot = await tester.runAsync(() => InviteDelivery.fromCode(inv0.shortCode!));
    final codePost = relayPosts.lastWhere((p) => p['rendezvous'] == codeSlot!.slot);
    expect(codePost['slot'], 'acc');
    expect(await tester.runAsync(() => InviteDelivery.open(codeSlot!.identity, b64uDecode(codePost['box'] as String))), inv0.text,
        reason: 'the short code opens the link on the PC');
    // A scanned PC ticket gets the same link, sealed for the PC's key.
    final ticket = await tester.runAsync(() => InviteDelivery.newTicket(nowMs: DateTime.now().millisecondsSinceEpoch));
    result = QrScanResult.text(ticket!.text);
    await tapKey(tester, 'link_scan_pc');
    for (var i = 0; i < 60 && !inv0.deliveredToPc; i++) {
      await io(tester, 1);
    }
    expect(rec.secure, [true, false, true, false, true, false, true]);
    final ticketPost = relayPosts.lastWhere((p) => p['rendezvous'] == ticket.slot);
    expect(await tester.runAsync(() => InviteDelivery.open(ticket.identity, b64uDecode(ticketPost['box'] as String))), inv0.text);
    expect(inv0.deliveredToPc, isTrue);
    await tester.pump();
    expect(find.byKey(const ValueKey('link_delivered')), findsOneWidget);
    expect(find.byKey(const ValueKey('link_countdown')), findsOneWidget);
    expect(find.text(l.linkStep1), findsNothing);
    expect(find.byKey(const ValueKey('link_scan_pc')), findsNothing);
    expect(find.byKey(const ValueKey('link_refresh')), findsOneWidget);
    expect(find.byKey(const ValueKey('link_cancel')), findsOneWidget);
    expect(find.byKey(const ValueKey('link_alternatives')), findsOneWidget);
    expect(find.byKey(const ValueKey('link_copy_text')), findsOneWidget);
    expect(find.text(l.invitePcNote), findsOneWidget);
    // The PC pastes the same invitation and posts its request.
    final qr = QrPayload.decode(qrText);
    expect(qr.inviterDevice, s.engine!.deviceId);
    final pc = await tester.runAsync(DeviceIdentity.generate);
    final req = await tester.runAsync(() => PairingJoiner.buildRequest(qr, pc!, name: 'PC', platform: 'windows', nowMs: DateTime.now().millisecondsSinceEpoch));
    await tester.runAsync(() async => s.debugPairRequest(await qr.rendezvous(), req!));
    await tester.pump();
    expect(find.byKey(const ValueKey('link_request')), findsOneWidget);
    expect(find.byKey(const ValueKey('link_countdown')), findsNothing);
    expect(find.byKey(const ValueKey('link_qr')), findsNothing);
    expect(find.text(l.linkCompare), findsOneWidget);
    final code = await tester.runAsync(() => pairingCode(qr, pc!.signPublic, s.engine!.identity.signPublic));
    expect(find.text('${code!.substring(0, 3)} ${code.substring(3)}'), findsOneWidget);
    expect(find.byKey(const ValueKey('link_approve')), findsOneWidget);
    // Approve through the service in real time (the button calls the same
    // method); database work must not start inside the fake test clock.
    await tester.runAsync(() async {
      await s.approve(s.debugInvite!);
      await s.idle();
    });
    await tester.pump();
    expect(find.byKey(const ValueKey('link_approved')), findsOneWidget);
    // The answer went to the (fake) relay's pairing slot.
    expect(relayCalls, contains('pair/post'));
    // Every relay request carries the licence's hardware fingerprint, so a
    // hardware-bound licence passes the relay's licence check (402 before).
    expect(relayFingerprints, isNotEmpty);
    expect(relayFingerprints.toSet(), {'f' * 64});
    expect(find.text(l.linkApprovedCheck), findsOneWidget);
    expect(find.byKey(const ValueKey('link_unlink_now')), findsOneWidget);
    expect(find.text('${code.substring(0, 3)} ${code.substring(3)}'), findsOneWidget);
    await tapKey(tester, 'link_unlink_now');
    await cancelConfirmation(tester, l.unlinkConfirmTitle('PC'), l.unlinkExplain);
    expect(find.byKey(const ValueKey('link_approved')), findsOneWidget);
    final devices = await tester.runAsync(s.devices);
    expect(devices!.where((d) => d.platform == 'windows'), hasLength(1));
    expect(devices.singleWhere((d) => d.platform == 'windows').revoked, isFalse);
    await tester.pumpWidget(app(const SyncScreen()));
    await io(tester);
    expect(rec.secure.last, isFalse);
    expect(find.byKey(const ValueKey('sync_link')), findsNothing, reason: 'only one PC is eligible');
    final id = pc!.deviceId;
    expect(find.byKey(ValueKey('sync_unlink_$id')), findsNothing);
    await tapKey(tester, 'sync_device_$id');
    await tapKey(tester, 'sync_unlink_$id');
    await cancelConfirmation(tester, l.unlinkConfirmTitle('PC'), l.unlinkExplain);
    expect((await tester.runAsync(s.devices))!.singleWhere((d) => d.id == id).revoked, isFalse);

    // Security: once unlinked, the same PC identity pairing again must not
    // be admitted again nor receive the current group keys.
    await tester.pumpWidget(const SizedBox());
    late String againRendezvous;
    await tester.runAsync(() async {
      await s.engine!.revokeDevice(pc.deviceId);
      final again = await s.startInvite();
      againRendezvous = again.rendezvous;
      final qr2 = QrPayload.decode(again.text);
      final req2 = await PairingJoiner.buildRequest(qr2, pc, name: 'PC', platform: 'windows', nowMs: DateTime.now().millisecondsSinceEpoch);
      await s.debugPairRequest(await qr2.rendezvous(), req2);
      await s.approve(again);
      expect(again.state, InviteState.failed);
      expect(again.error, 'device_revoked');
      expect((await s.engine!.roster())[pc.deviceId]!.isRevoked, isTrue);
      s.cancelInvite();
    });
    // The answer (with the group keys) would go to this invite's own slot;
    // its short-code slot (sealed link only) is a different rendezvous.
    expect(relayPosts.where((p) => p['rendezvous'] == againRendezvous && p['slot'] == 'acc'), isEmpty,
        reason: 'no answer (keys) sent to a revoked identity');

    await tester.runAsync(() async {
      await s.idle();
      await s.leave();
    });
  });

  testWidgets('invite screen without the relay explains it and offers a new code', (tester) async {
    phone(tester);
    await tester.pumpWidget(app(const LinkDeviceScreen()));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    expect(find.byKey(const ValueKey('link_error')), findsOneWidget);
    expect(find.text(l.linkNewCode), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('join the PC: blocked until switches and licence allow', (tester) async {
    phone(tester);
    await tester.pumpWidget(app(const JoinGroupScreen()));
    await io(tester);
    expect(find.text(l.joinStep1), findsOneWidget);
    expect(find.text(l.joinCameraNote), findsOneWidget);
    expect(find.byKey(const ValueKey('join_blocked')), findsOneWidget);
    final scan = tester.widget<ButtonStyleButton>(find.byKey(const ValueKey('join_scan')));
    expect(scan.onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('join the PC: a photographed old QR is refused, paste is offered', (tester) async {
    phone(tester);
    AppOpsService.instance.debugSetConfig({'sync_enabled': true, 'sync_relay_enabled': true});
    s.debugLicenceConfirmedAt = DateTime.now();
    final inviter = await tester.runAsync(DeviceIdentity.generate);
    final old = PairingInvite.create(group: 'a' * 32, inviter: inviter!, nowMs: DateTime.now().millisecondsSinceEpoch - 10 * 60 * 1000);
    var scans = 0;
    await tester.pumpWidget(app(JoinGroupScreen(scanner: (_) async {
      scans++;
      return QrScanResult.text(old.qr.encode());
    })));
    await io(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('join_scan')));
    await tester.tap(find.byKey(const ValueKey('join_scan')));
    await io(tester);
    expect(scans, 1);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('join_error')).first, 300, scrollable: find.byType(Scrollable).first);
    expect(find.text(l.syncErrorText('qr_expired_join')), findsOneWidget);
    expect(find.text(l.syncErrorText('qr_expired')), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('join_paste_toggle')));
    await tester.tap(find.byKey(const ValueKey('join_paste_toggle')));
    await tester.pump();
    expect(find.byKey(const ValueKey('join_text')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('join_text')));
    await tester.enterText(find.byKey(const ValueKey('join_text')), 'WQS1NOTVALID');
    await tester.ensureVisible(find.byKey(const ValueKey('join_continue')));
    await tester.tap(find.byKey(const ValueKey('join_continue')));
    await io(tester);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('join_error')).first, 300, scrollable: find.byType(Scrollable).first);
    expect(find.text(l.syncErrorText('qr_invalid')), findsOneWidget);
    expect(s.isLinked, isFalse);
  });

  testWidgets('FLAG_SECURE: join screen only while the link text or the 6 digits show; invite screen always', (tester) async {
    phone(tester);
    final rec = FakeNet();
    final before = SyncNet.instance;
    SyncNet.instance = rec;
    addTearDown(() => SyncNet.instance = before);
    AppOpsService.instance.debugSetConfig({'sync_enabled': true, 'sync_relay_enabled': true});
    s.debugLicenceConfirmedAt = DateTime.now();
    await tester.pumpWidget(app(JoinGroupScreen(scanner: (_) async => const QrScanResult.paste())));
    await io(tester);
    expect(rec.secure, isEmpty, reason: 'nothing secret on the first step');
    // "Paste instead" from the scan screen opens the link text field.
    await tester.ensureVisible(find.byKey(const ValueKey('join_scan')));
    await tester.tap(find.byKey(const ValueKey('join_scan')));
    await io(tester);
    expect(find.byKey(const ValueKey('join_text')), findsOneWidget);
    expect(rec.secure.last, isTrue);
    await tester.pumpWidget(app(const SizedBox()));
    expect(rec.secure.last, isFalse);
  });

  testWidgets('join cancellation is quiet, mismatch stops import, and only confirmation begins receipt', (tester) async {
    phone(tester);
    final service = _JoinService();
    final rec = FakeNet();
    final before = SyncNet.instance;
    SyncNet.instance = rec;
    addTearDown(() => SyncNet.instance = before);
    QrScanResult? result = const QrScanResult.paste();
    await tester.pumpWidget(app(Scaffold(
      body: Builder(builder: (context) => TextButton(
        onPressed: () => Navigator.push<bool>(context, MaterialPageRoute(
          builder: (_) => JoinGroupScreen(
            service: service,
            scanOnOpen: true,
            scanner: (_) async {
              await rec.setSecure(false);
              return result;
            },
          ),
        )),
        child: const Text('open'),
      )),
    )));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('join_import_warning')), findsOneWidget);
    expect(find.byKey(const ValueKey('join_text')), findsOneWidget);
    expect(rec.secure, [false, true]);
    result = null;
    await tapKey(tester, 'join_scan');
    expect(rec.secure, [false, true, false, true], reason: 'Back restores protection for visible link text');
    result = const QrScanResult.text('WQS1TEST');
    await tapKey(tester, 'join_scan');
    expect(service.calls, ['licence', 'request']);
    expect(rec.secure, [false, true, false, true, false, true, false]);
    expect(find.text(l.joinWaiting), findsOneWidget);
    await tapKey(tester, 'join_cancel');
    expect(service.calls.last, 'cancel');
    expect(find.byKey(const ValueKey('join_error')), findsNothing);
    expect(find.byKey(const ValueKey('join_text')), findsOneWidget);
    expect(rec.secure.last, isTrue);

    await tapKey(tester, 'join_scan');
    service.attempt.change(JoinState.confirm);
    await tester.pump();
    expect(rec.secure.last, isTrue);
    final digits = tester.widget<Text>(find.byKey(const ValueKey('join_code')));
    expect(digits.data, '384 291');
    expect(digits.textDirection, TextDirection.ltr);
    expect(find.byKey(const ValueKey('join_import_warning')), findsOneWidget);
    expect(find.text(l.joinReplaceNote), findsOneWidget);
    await tapKey(tester, 'join_mismatch');
    expect(rec.secure.last, isFalse);
    expect(service.calls.last, 'mismatch');
    expect(service.calls, isNot(contains('confirm')));
    expect(find.text(l.syncErrorText('code_mismatch')), findsOneWidget);
    await tapKey(tester, 'join_retry');
    expect(tester.widget<TextField>(find.byKey(const ValueKey('join_text'))).controller!.text, isEmpty);

    await tapKey(tester, 'join_scan');
    service.attempt.change(JoinState.confirm);
    await tester.pump();
    await tapKey(tester, 'join_confirm');
    expect(service.calls.last, 'confirm');
    expect(find.text(l.syncImportingNote), findsOneWidget);
    expect(find.byKey(const ValueKey('join_confirm')), findsNothing);
    expect(find.byKey(const ValueKey('join_cancel')), findsNothing);
    expect(find.byKey(const ValueKey('join_mismatch')), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text(l.syncImportingNote), findsOneWidget);
    service.status.value = const SyncStatus(
      linked: true, link: SyncLink.offline, block: SyncBlock.none, needsSnapshot: true,
    );
    service.attempt.change(JoinState.done);
    await tester.pump();
    expect(find.text(l.joinComplete), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
    expect(rec.secure.last, isFalse);
  });

  testWidgets('unlink requires an authorised owner in multi-user mode', (tester) async {
    final session = SessionManager.instance;
    final user = session.currentUser!;
    addTearDown(() => session.setMultiUserEnabledForTesting(false));
    await tester.pumpWidget(app(const Scaffold(body: SizedBox())));
    final context = tester.element(find.byType(Scaffold));
    session.setSessionForTesting(user.copyWith(isOwner: false));
    expect(await confirmSyncUnlink(context, 'PC'), isFalse);
    expect(find.byType(AppConfirmDialog), findsNothing);
    session.setSessionForTesting(user);
    final confirmation = confirmSyncUnlink(tester.element(find.byType(Scaffold)), 'PC');
    await tester.pumpAndSettle();
    expect(find.text(l.unlinkConfirmTitle('PC')), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    await tester.tap(find.text(l.cancel));
    await tester.pumpAndSettle();
    expect(await confirmation, isFalse);
  });

  testWidgets('conflicts: listed with the document number, keep current resolves', (tester) async {
    await tester.runAsync(() async {
      await db.delete('sync_conflicts');
      await db.insert('sync_conflicts', {
        'conflict_id': 'revision/${'a' * 32}:3',
        'tbl': 'documents',
        'row_id': 'b' * 32,
        'kind': 'concurrent_edit',
        'detail': '{"loser":{"f":{"document_number":"INV-KM-00042"}}}',
        'created_at': '2026-12-01T10:00:00Z',
      });
    });
    await tester.pumpWidget(app(const SyncConflictsScreen()));
    await io(tester);
    expect(find.text(l.conflictDocument('INV-KM-00042')), findsOneWidget);
    expect(find.text(l.conflictKindEdit), findsOneWidget);
    expect(find.text(l.conflictReapply), findsOneWidget);
    expect(find.text(l.conflictKeep), findsOneWidget);
    // "Keep current" (the button's action) resolves the item.
    await tester.runAsync(() => s.keepCurrent('revision/${'a' * 32}:3'));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app(const SyncConflictsScreen()));
    await io(tester);
    expect(find.byKey(const ValueKey('conflicts_empty')), findsOneWidget);
  });

  testWidgets('read-only banner text for admin-only pages', (tester) async {
    await tester.pumpWidget(app(const Scaffold(body: SyncReadOnlyBanner())));
    expect(find.text(l.adminOnlyReadOnly), findsOneWidget);
    expect(s.canWriteAdminOnly, isTrue);
  });
}

/// No native side in widget tests: no PC on the network, Wi-Fi, not
/// metered, battery saver off.
/// The relay as these screens need it, never the network: no pairing
/// request waiting, every other route answers ok.
final relayCalls = <String>[];
final relayFingerprints = <String?>[];
final relayPosts = <Map<String, Object?>>[];
http.Client fakeRelay() => MockClient((req) async {
  final route = req.url.path.split('/sync/').last;
  relayCalls.add(route);
  if (route == 'pair/post') relayPosts.add((jsonDecode(req.body) as Map).cast<String, Object?>());
  relayFingerprints.add(req.headers['X-Hardware-Fingerprint']);
  final body = switch (route) {
    'pair/get' => {'ok': true, 'box': null},
    'devices/list' => {'ok': true, 'devices': <Object>[]},
    _ => {'ok': true},
  };
  return http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json', 'date': 'Wed, 23 Dec 2026 01:00:00 GMT'});
});

class FakeNet extends SyncNet {
  final secure = <bool>[];
  @override
  Future<List<String>> discover({Duration timeout = const Duration(milliseconds: 2500)}) async => const [];
  @override
  Future<NetState> state() async => const NetState(connected: true, local: true, metered: false, powerSave: false);
  @override
  Future<void> setSecure(bool on) async => secure.add(on);
  @override
  Future<bool> ping(String hostPort) async => false;
  @override
  Future<String?> probeSubnet(int port) async => null;
}


// Drive only the UI transitions. The invitation test above uses the real service.
class _JoinService extends Fake implements SyncService {
  final calls = <String>[];
  late _JoinAttempt attempt;

  @override
  final status = ValueNotifier(const SyncStatus());

  @override
  bool get isLinked => status.value.linked;

  @override
  String? get lastLicenceIssue => null;

  @override
  Future<SyncBlock> startBlock() async => SyncBlock.none;

  @override
  Future<SyncBlock> confirmLicenceForLinking() async {
    calls.add('licence');
    return SyncBlock.none;
  }

  @override
  Future<JoinAttempt> startJoin(String text) async {
    calls.add('request');
    return attempt = _JoinAttempt();
  }

  @override
  void abandonJoin(JoinAttempt a, {bool mismatch = false}) {
    calls.add(mismatch ? 'mismatch' : 'cancel');
    attempt.error = mismatch ? 'code_mismatch' : 'pairing_rejected';
    attempt.change(JoinState.failed);
  }

  @override
  Future<void> confirmJoin(JoinAttempt a) async {
    calls.add('confirm');
    attempt.change(JoinState.joining);
  }
}

class _JoinAttempt extends Fake with ChangeNotifier implements JoinAttempt {
  @override
  JoinState state = JoinState.waiting;
  @override
  String? error;
  @override
  String? code = '384291';

  void change(JoinState next) {
    state = next;
    notifyListeners();
  }
}
