// The pairing QR scan screen (ANDROID_SYNC_NOTES.md "QR scanning"): the
// permission states, the camera start and lifecycle, the no-preview help
// panel, the paste and picture fallbacks, and FLAG_SECURE (never set on the
// scan screen; set on the join screen only while a secret is shown).
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/localization/sync_strings.dart';
import 'package:warqatek/screens/sync/sync_qr_scan_screen.dart';
import 'package:warqatek/sync/camera_access.dart';
import 'package:warqatek/sync/lan_discovery.dart';
import 'package:warqatek/sync/scan_camera.dart';

final l = AppLocalizations('ar');

class FakeAccess extends CameraAccess {
  FakeAccess(this.perm, {this.afterRequest});
  CameraPermission perm;
  CameraPermission? afterRequest;
  int states = 0;
  int requests = 0;
  int settings = 0;
  final logs = <String>[];

  @override
  Future<CameraState> state() async {
    states++;
    return CameraState(permission: perm, cameras: 2, privacyToggle: true);
  }

  @override
  Future<CameraPermission> request() async {
    requests++;
    if (afterRequest != null) perm = afterRequest!;
    return perm;
  }

  @override
  Future<bool> openSettings() async {
    settings++;
    return true;
  }

  @override
  Future<void> log(String code) async => logs.add(code);
}

class FakeCamera implements ScanCamera {
  FakeCamera({this.runs = true, this.failWith, this.imageText});
  final bool runs;
  final String? failWith;
  final String? imageText;
  int starts = 0;
  int stops = 0;
  final _status = ValueNotifier(const ScanCameraStatus(ScanCameraPhase.idle));
  final _detected = StreamController<String>.broadcast();

  void detect(String v) => _detected.add(v);

  @override
  ValueListenable<ScanCameraStatus> get status => _status;
  @override
  Stream<String> get detected => _detected.stream;
  @override
  Widget preview(BuildContext context) => const ColoredBox(key: ValueKey('fake_preview'), color: Colors.grey);
  @override
  Future<void> start() async {
    starts++;
    _status.value = const ScanCameraStatus(ScanCameraPhase.starting);
    if (failWith != null) {
      _status.value = ScanCameraStatus(ScanCameraPhase.failed, failWith);
    } else if (runs) {
      _status.value = const ScanCameraStatus(ScanCameraPhase.running);
    }
  }

  @override
  Future<void> stop() async {
    stops++;
    _status.value = const ScanCameraStatus(ScanCameraPhase.idle);
  }

  @override
  Future<String?> analyzeImage(String path) async => imageText;
  @override
  Future<void> dispose() async => _detected.close();
}

class SecureNet extends SyncNet {
  final secure = <bool>[];
  @override
  Future<void> setSecure(bool on) async => secure.add(on);
}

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

/// Opens the scan screen from a host page and records what it returned.
class Host extends StatefulWidget {
  const Host(this.screen, {super.key});
  final Widget screen;
  @override
  State<Host> createState() => HostState();
}

class HostState extends State<Host> {
  QrScanResult? result;
  bool returned = false;
  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: TextButton(
        key: const ValueKey('open'),
        onPressed: () async {
          final r = await Navigator.push<QrScanResult>(context, MaterialPageRoute(builder: (_) => widget.screen));
          setState(() {
            result = r;
            returned = true;
          });
        },
        child: const Text('open'),
      ),
    ),
  );
}

void main() {
  late SecureNet net;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    net = SecureNet();
    SyncNet.instance = net;
  });

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  Future<HostState> open(WidgetTester tester, SyncQrScanScreen screen, {bool settle = true}) async {
    phone(tester);
    await tester.pumpWidget(const SizedBox()); // a fresh navigator each time
    await tester.pumpWidget(app(Host(screen)));
    await tester.tap(find.byKey(const ValueKey('open')));
    // A camera still starting animates its spinner until the watchdog fires.
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
    }
    // The host page is offstage under the scan screen.
    return tester.state<HostState>(find.byType(Host, skipOffstage: false));
  }

  testWidgets('granted: the camera starts after the first frame, preview shown, FLAG_SECURE cleared and never set', (tester) async {
    final cam = FakeCamera();
    final acc = FakeAccess(CameraPermission.granted);
    await open(tester, SyncQrScanScreen(camera: () => cam, access: acc));
    expect(cam.starts, 1);
    expect(acc.requests, 0);
    expect(find.byKey(const ValueKey('fake_preview')), findsOneWidget);
    expect(tester.state<SyncQrScanScreenState>(find.byType(SyncQrScanScreen)).phase, ScanPhase.running);
    expect(acc.logs, containsAll(['scan_open', 'perm_granted', 'camera_started']));
    expect(net.secure, [false]);
    // Fallbacks are always there, with the validity note.
    expect(find.byKey(const ValueKey('scan_paste')), findsOneWidget);
    expect(find.byKey(const ValueKey('scan_image')), findsOneWidget);
    expect(find.text(l.scanValidity), findsOneWidget);
  });

  testWidgets('not yet granted: the request fires when the screen opens; granted then starts', (tester) async {
    final cam = FakeCamera();
    final acc = FakeAccess(CameraPermission.denied, afterRequest: CameraPermission.granted);
    await open(tester, SyncQrScanScreen(camera: () => cam, access: acc));
    expect(acc.requests, 1);
    expect(cam.starts, 1);
    expect(find.byKey(const ValueKey('fake_preview')), findsOneWidget);
  });

  testWidgets('denied: plain Arabic explanation and "allow camera" asks again', (tester) async {
    final cam = FakeCamera();
    final acc = FakeAccess(CameraPermission.denied);
    await open(tester, SyncQrScanScreen(camera: () => cam, access: acc));
    expect(find.byKey(const ValueKey('scan_perm_denied')), findsOneWidget);
    expect(find.text(l.scanPermDenied), findsOneWidget);
    expect(cam.starts, 0);
    acc.afterRequest = CameraPermission.granted;
    await tester.tap(find.byKey(const ValueKey('scan_allow')));
    await tester.pumpAndSettle();
    expect(acc.requests, 2);
    expect(cam.starts, 1);
  });

  testWidgets('permanently denied: settings button, then coming back with the permission starts the camera', (tester) async {
    final cam = FakeCamera();
    final acc = FakeAccess(CameraPermission.permanentlyDenied);
    await open(tester, SyncQrScanScreen(camera: () => cam, access: acc));
    expect(find.byKey(const ValueKey('scan_perm_permanent')), findsOneWidget);
    expect(find.text(l.scanPermPermanent), findsOneWidget);
    expect(acc.requests, 0, reason: 'the system dialog cannot show any more');
    expect(acc.logs, contains('perm_permanently_denied'));
    await tester.tap(find.byKey(const ValueKey('scan_settings')));
    await tester.pump();
    expect(acc.settings, 1);
    // The owner allows it in settings and comes back.
    acc.perm = CameraPermission.granted;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(cam.starts, 1);
    expect(find.byKey(const ValueKey('fake_preview')), findsOneWidget);
  });

  testWidgets('restricted by device policy: explanation, fallbacks still offered', (tester) async {
    final acc = FakeAccess(CameraPermission.restricted);
    await open(tester, SyncQrScanScreen(camera: FakeCamera.new, access: acc));
    expect(find.byKey(const ValueKey('scan_perm_restricted')), findsOneWidget);
    expect(find.text(l.scanPermRestricted), findsOneWidget);
    expect(find.byKey(const ValueKey('scan_paste')), findsOneWidget);
    expect(find.byKey(const ValueKey('scan_image')), findsOneWidget);
  });

  testWidgets('no preview within 5 s: help panel with causes, settings, retry and copy (codes only)', (tester) async {
    final cam = FakeCamera(runs: false);
    final acc = FakeAccess(CameraPermission.granted);
    String? clip;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clip = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await open(tester, SyncQrScanScreen(camera: () => cam, access: acc), settle: false);
    expect(find.byKey(const ValueKey('scan_help')), findsNothing);
    expect(find.text(l.scanStarting), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(find.byKey(const ValueKey('scan_help')), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const ValueKey('scan_help')), findsOneWidget);
    expect(find.text(l.scanHelpCauses), findsOneWidget);
    expect(acc.logs, contains('camera_error_no_preview'));
    expect(await CameraAccess.lastError(), endsWith(' no_preview'));
    expect(find.byKey(const ValueKey('scan_copy_details')), findsNothing);
    await tester.ensureVisible(find.text(l.syncViewDetails));
    await tester.tap(find.text(l.syncViewDetails));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('scan_copy_details')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('scan_copy_details')));
    await tester.pumpAndSettle();
    expect(clip, 'camera: noPreview, error: -, permission: granted, cameras: 2, privacy switch: present');
    await tester.pump(const Duration(seconds: 5)); // the "copied" note goes away
    await tester.ensureVisible(find.byKey(const ValueKey('scan_retry')));
    await tester.tap(find.byKey(const ValueKey('scan_retry')));
    await tester.pump();
    await tester.pump();
    expect(cam.starts, 2);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('camera error: the help panel shows at once and the code is kept for diagnostics', (tester) async {
    final acc = FakeAccess(CameraPermission.granted);
    await open(tester, SyncQrScanScreen(camera: () => FakeCamera(failWith: 'controller_already_initialized'), access: acc));
    expect(find.byKey(const ValueKey('scan_help')), findsOneWidget);
    expect(acc.logs, contains('camera_error_controller_already_initialized'));
    expect(await CameraAccess.lastError(), endsWith(' controller_already_initialized'));
  });

  testWidgets('a detected code returns its text', (tester) async {
    final cam = FakeCamera();
    final host = await open(tester, SyncQrScanScreen(camera: () => cam, access: FakeAccess(CameraPermission.granted)));
    cam.detect('WQS1ABC');
    await tester.pumpAndSettle();
    expect(host.returned, isTrue);
    expect(host.result?.text, 'WQS1ABC');
  });

  testWidgets('a QR that is not a link code keeps the scanner open and says so', (tester) async {
    final cam = FakeCamera();
    final host = await open(tester, SyncQrScanScreen(camera: () => cam, access: FakeAccess(CameraPermission.granted)));
    cam.detect('https://example.com/menu');
    await tester.pumpAndSettle();
    expect(host.returned, isFalse);
    expect(find.text(l.syncErrorText('not_link_code')), findsOneWidget);
    cam.detect('WQS1REAL');
    await tester.pumpAndSettle();
    expect(host.result?.text, 'WQS1REAL');
  });

  testWidgets('paste instead returns the paste choice', (tester) async {
    final host = await open(tester, SyncQrScanScreen(camera: FakeCamera.new, access: FakeAccess(CameraPermission.denied)));
    await tester.tap(find.byKey(const ValueKey('scan_paste')));
    await tester.pumpAndSettle();
    expect(host.result?.paste, isTrue);
  });

  testWidgets('ticket mode returns to invitation methods even without camera access', (tester) async {
    final host = await open(tester, SyncQrScanScreen(
      mode: SyncScanMode.ticket,
      camera: FakeCamera.new,
      access: FakeAccess(CameraPermission.restricted),
    ));
    expect(find.byKey(const ValueKey('scan_perm_restricted')), findsOneWidget);
    expect(find.byKey(const ValueKey('scan_paste')), findsNothing);
    expect(find.byKey(const ValueKey('scan_image')), findsOneWidget);
    expect(find.text(l.scanTicketValidity), findsOneWidget);
    expect(find.text(l.scanValidity), findsNothing);
    await tester.tap(find.byKey(const ValueKey('scan_ticket_alternatives')));
    await tester.pumpAndSettle();
    expect(host.result?.alternatives, isTrue);
    expect(host.result?.paste, isFalse);
    expect(host.result?.text, isNull);
  });

  testWidgets('ticket scanner rejects an invitation and accepts a PC ticket', (tester) async {
    final camera = FakeCamera();
    final host = await open(tester, SyncQrScanScreen(
      mode: SyncScanMode.ticket,
      camera: () => camera,
      access: FakeAccess(CameraPermission.granted),
    ));
    camera.detect('WQS1INVITATION');
    await tester.pumpAndSettle();
    expect(host.returned, isFalse);
    expect(find.text(l.syncErrorText('not_link_code')), findsOneWidget);
    camera.detect('WQD1TICKET');
    await tester.pumpAndSettle();
    expect(host.result?.text, 'WQD1TICKET');
    expect(net.secure, [false]);
  });

  testWidgets('ticket gallery uses the same filter as the camera', (tester) async {
    for (final text in ['WQS1INVITATION', 'WQD1TICKET']) {
      final host = await open(tester, SyncQrScanScreen(
        mode: SyncScanMode.ticket,
        camera: () => FakeCamera(imageText: text),
        access: FakeAccess(CameraPermission.denied),
        pickImagePath: () async => '/tmp/ticket.png',
      ));
      await tester.tap(find.byKey(const ValueKey('scan_image')));
      await tester.pumpAndSettle();
      if (text == 'WQS1INVITATION') {
        expect(host.returned, isFalse);
        expect(find.text(l.syncErrorText('not_link_code')), findsOneWidget);
      } else {
        expect(host.result?.text, text);
      }
    }
  });

  testWidgets('a picture of the code decodes; a picture without one says so', (tester) async {
    final host = await open(
      tester,
      SyncQrScanScreen(
        camera: () => FakeCamera(imageText: null),
        access: FakeAccess(CameraPermission.permanentlyDenied),
        pickImagePath: () async => '/tmp/x.png',
      ),
    );
    await tester.tap(find.byKey(const ValueKey('scan_image')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('scan_image_none')), findsOneWidget);
    expect(host.returned, isFalse);

    final host2 = await open(
      tester,
      SyncQrScanScreen(
        camera: () => FakeCamera(imageText: 'WQS1FROMIMAGE'),
        access: FakeAccess(CameraPermission.denied),
        pickImagePath: () async => '/tmp/y.png',
      ),
    );
    await tester.tap(find.byKey(const ValueKey('scan_image')));
    await tester.pumpAndSettle();
    expect(host2.result?.text, 'WQS1FROMIMAGE');
  });

  testWidgets('background stops the camera, return starts it again', (tester) async {
    final cam = FakeCamera();
    await open(tester, SyncQrScanScreen(camera: () => cam, access: FakeAccess(CameraPermission.granted)));
    expect(cam.starts, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(cam.stops, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(cam.starts, 2);
  });

  testWidgets('camera test mode: preview and "works" note, no fallbacks', (tester) async {
    await open(tester, SyncQrScanScreen(camera: FakeCamera.new, access: FakeAccess(CameraPermission.granted), testOnly: true));
    expect(find.byKey(const ValueKey('camera_test_ok')), findsOneWidget);
    expect(find.byKey(const ValueKey('scan_paste')), findsNothing);
    expect(net.secure, [false]);
  });
}
