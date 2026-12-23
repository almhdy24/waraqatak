import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Camera permission as the pairing scan screen needs it.
enum CameraPermission { granted, denied, permanentlyDenied, restricted, unknown }

class CameraState {
  const CameraState({required this.permission, this.cameras = -1, this.privacyToggle = false});
  final CameraPermission permission;

  /// Number of cameras the system reports (-1 unknown).
  final int cameras;

  /// The device has the system camera privacy switch (Android 12+). Apps
  /// cannot read whether it is on: with it on, the preview stays black.
  final bool privacyToggle;
}

/// Native camera helpers (`SyncCameraChannel.kt`). Tests replace [instance].
class CameraAccess {
  CameraAccess();

  static CameraAccess instance = CameraAccess();
  static const MethodChannel _ch = MethodChannel('com.elmahdi.waraqatak/sync_camera');
  static final RegExp _code = RegExp(r'^[a-z0-9_]{1,48}$');

  /// Scanner in use, for the diagnostics report.
  static const String scannerLibrary = 'mobile_scanner 7.5.0, ML Kit barcode 17.3.0 (bundled model)';

  static const String lastErrorKey = 'sync_camera_last_error';

  static CameraPermission parse(Object? v) => switch (v) {
    'granted' => CameraPermission.granted,
    'denied' => CameraPermission.denied,
    'permanently_denied' => CameraPermission.permanentlyDenied,
    'restricted' => CameraPermission.restricted,
    _ => CameraPermission.unknown,
  };

  Future<CameraState> state() async {
    try {
      final m = await _ch.invokeMapMethod<String, Object?>('state');
      return CameraState(
        permission: parse(m?['permission']),
        cameras: (m?['cameras'] as int?) ?? -1,
        privacyToggle: m?['privacyToggle'] == true,
      );
    } on Object {
      return const CameraState(permission: CameraPermission.unknown);
    }
  }

  /// Shows the system permission dialog when it can still be shown.
  Future<CameraPermission> request() async {
    try {
      return parse(await _ch.invokeMethod<String>('request'));
    } on Object {
      return CameraPermission.unknown;
    }
  }

  Future<bool> openSettings() async {
    try {
      return await _ch.invokeMethod<bool>('openSettings') ?? false;
    } on Object {
      return false;
    }
  }

  /// One logcat line under the tag `WaraqatakSync`: a code from
  /// `[a-z0-9_]` only (anything else becomes `other`).
  Future<void> log(String code) async {
    final c = _code.hasMatch(code) ? code : 'other';
    try {
      await _ch.invokeMethod<void>('log', {'code': c});
    } on Object {
      // Not on Android (tests).
    }
  }

  /// Remembers the last camera error code for the diagnostics report.
  Future<void> recordError(String code) async {
    final c = _code.hasMatch(code) ? code : 'other';
    await log('camera_error_$c');
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(lastErrorKey, '${DateTime.now().toUtc().toIso8601String().substring(0, 19)} $c');
    } on Object {
      // best effort
    }
  }

  static Future<String?> lastError() async {
    try {
      final v = (await SharedPreferences.getInstance()).getString(lastErrorKey);
      return v != null && RegExp(r'^[0-9T:-]{19} [a-z0-9_]{1,48}$').hasMatch(v) ? v : null;
    } on Object {
      return null;
    }
  }
}
