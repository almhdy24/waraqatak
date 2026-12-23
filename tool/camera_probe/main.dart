// Camera probe for the emulator workflow (.github/workflows/camera-emulator.yml).
//
// Built as a minified release APK (`flutter build apk --release -t
// tool/camera_probe/main.dart`): the same Android side, plugins, R8 rules
// and native libraries as the app, with this Dart entry point instead of the
// app's. It proves, in the release configuration, that
//   1. the scanner's image-analysis API decodes a QR (bundled ML Kit model,
//      no Play services, offline), and
//   2. the pairing scan screen starts the camera preview (or shows the
//      Arabic permission panel when the permission is denied).
// Results go to logcat under the tag WaraqatakSync (codes only).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr/qr.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/screens/sync/sync_qr_scan_screen.dart';
import 'package:warqatek/sync/camera_access.dart';
import 'package:warqatek/sync/scan_camera.dart';

const probeText = 'WQS1PROBE0123456789';

/// A QR of [text] as a PNG file: 10 px modules, 4-module quiet zone.
Future<String> writeQrPng(String text) async {
  final qr = QrImage(QrCode.fromData(data: text, errorCorrectLevel: QrErrorCorrectLevel.M));
  const m = 10.0;
  final n = qr.moduleCount;
  final side = (n + 8) * m;
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.drawRect(Rect.fromLTWH(0, 0, side, side), Paint()..color = const Color(0xFFFFFFFF));
  final black = Paint()..color = const Color(0xFF000000);
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      if (qr.isDark(y, x)) c.drawRect(Rect.fromLTWH((x + 4) * m, (y + 4) * m, m, m), black);
    }
  }
  final img = await rec.endRecording().toImage(side.toInt(), side.toInt());
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  final f = File('${(await getTemporaryDirectory()).path}/probe_qr.png');
  await f.writeAsBytes(png!.buffer.asUint8List(), flush: true);
  return f.path;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final log = CameraAccess.instance.log;
  await log('probe_start');
  try {
    final path = await writeQrPng(probeText);
    final cam = MobileScanCamera();
    final v = await cam.analyzeImage(path);
    await log(v == probeText ? 'probe_decode_ok' : (v == null ? 'probe_decode_none' : 'probe_decode_wrong'));
    await cam.dispose();
  } on Object {
    await log('probe_decode_error');
  }
  runApp(
    LanguageProvider(
      langCode: 'ar',
      onChangeLanguage: (_) async {},
      child: const MaterialApp(
        locale: Locale('ar'),
        supportedLocales: [Locale('ar'), Locale('en')],
        localizationsDelegates: [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: SyncQrScanScreen(testOnly: true, noPreviewAfter: Duration(seconds: 10)),
      ),
    ),
  );
}
