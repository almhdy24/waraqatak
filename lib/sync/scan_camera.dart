import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// Where the camera of the pairing scan screen is.
enum ScanCameraPhase { idle, starting, running, failed }

@immutable
class ScanCameraStatus {
  const ScanCameraStatus(this.phase, [this.error]);
  final ScanCameraPhase phase;

  /// Error code (`[a-z0-9_]`) when [phase] is failed.
  final String? error;
}

/// The camera behind the pairing scan screen. The real one wraps
/// mobile_scanner; widget tests use a fake.
abstract class ScanCamera {
  ValueListenable<ScanCameraStatus> get status;

  /// QR texts as they are detected.
  Stream<String> get detected;

  /// Live preview; must be in the tree before [start].
  Widget preview(BuildContext context);
  Future<void> start();
  Future<void> stop();

  /// Decodes a QR code from an image file (gallery, screenshot); null when
  /// none is found. Works without starting the camera.
  Future<String?> analyzeImage(String path);
  Future<void> dispose();
}

/// mobile_scanner 7.x: CameraX preview through a SurfaceProducer (works
/// with Impeller) and the bundled ML Kit barcode model (no download).
class MobileScanCamera implements ScanCamera {
  MobileScanCamera()
    : _c = MobileScannerController(
        autoStart: false,
        formats: const [BarcodeFormat.qrCode],
        detectionSpeed: DetectionSpeed.noDuplicates,
      ) {
    _c.addListener(_onState);
    _sub = _c.barcodes.listen(
      (cap) {
        for (final b in cap.barcodes) {
          final v = b.rawValue;
          if (v != null && v.isNotEmpty) _detected.add(v);
        }
      },
      onError: (Object e) => _fail(e is MobileScannerException ? e.errorCode.name : 'scanner_stream'),
    );
  }

  final MobileScannerController _c;
  late final StreamSubscription<BarcodeCapture> _sub;
  final _status = ValueNotifier(const ScanCameraStatus(ScanCameraPhase.idle));
  final _detected = StreamController<String>.broadcast();

  static String codeOf(MobileScannerException e) => _snake(e.errorCode.name);

  static String _snake(String s) =>
      s.replaceAllMapped(RegExp(r'[A-Z]'), (m) => '_${m[0]!.toLowerCase()}').replaceAll(RegExp(r'[^a-z0-9_]'), '');

  void _fail(String code) => _status.value = ScanCameraStatus(ScanCameraPhase.failed, _snake(code));

  void _onState() {
    final v = _c.value;
    if (v.error != null) {
      _fail(v.error!.errorCode.name);
    } else if (v.isRunning && v.size != Size.zero) {
      _status.value = const ScanCameraStatus(ScanCameraPhase.running);
    }
  }

  @override
  ValueListenable<ScanCameraStatus> get status => _status;

  @override
  Stream<String> get detected => _detected.stream;

  @override
  Widget preview(BuildContext context) => MobileScanner(
    controller: _c,
    // Errors are shown by the scan screen's own panels.
    errorBuilder: (_, __) => const ColoredBox(color: Colors.black),
    placeholderBuilder: (_) => const ColoredBox(color: Colors.black),
  );

  @override
  Future<void> start() async {
    if (_status.value.phase == ScanCameraPhase.running) return;
    _status.value = const ScanCameraStatus(ScanCameraPhase.starting);
    try {
      await _c.start();
      _onState();
    } on MobileScannerException catch (e) {
      _fail(e.errorCode.name);
    } on Object {
      _fail('start_failed');
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _c.stop();
    } on Object {
      // already stopped
    }
    if (_status.value.phase != ScanCameraPhase.failed) {
      _status.value = const ScanCameraStatus(ScanCameraPhase.idle);
    }
  }

  @override
  Future<String?> analyzeImage(String path) async {
    final cap = await _c.analyzeImage(path, formats: const [BarcodeFormat.qrCode]);
    for (final b in cap?.barcodes ?? const <Barcode>[]) {
      final v = b.rawValue;
      if (v != null && v.isNotEmpty) return v;
    }
    return null;
  }

  @override
  Future<void> dispose() async {
    _c.removeListener(_onState);
    await _sub.cancel();
    await _detected.close();
    try {
      await _c.dispose();
    } on Object {
      // best effort
    }
  }
}
