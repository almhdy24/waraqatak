import 'package:flutter/services.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart' show protocolVersion, minProtocolVersion, syncSchemaVersion;

import '../core/constants/app_constants.dart';
import '../core/constants/cloud_config.dart';
import 'camera_access.dart';
import 'sync_crypto.dart';
import 'sync_diag_events.dart';
import 'sync_gate.dart';
import 'sync_service.dart';

/// Contract the vendored package implements (packages/waraqatak_sync/VENDORED_FROM.txt).
const String vendoredContract = 'v1.0.0-rc.2';

/// Plain-text diagnostics report for support (contract 12, "sync log").
///
/// Redacted **by construction**: every line is a version number, a count,
/// a time, a yes/no, a code from `[a-z0-9_]`, the first 6 characters of a
/// device id, or the relay host. Nothing is read from document, contact,
/// product, user or licence data, and free text (device names, error
/// messages, details) is never copied in. Tests feed secrets and personal
/// data through every source and check none comes out.
abstract final class SyncDiagnostics {
  static const MethodChannel _device = MethodChannel('com.elmahdi.waraqatak/device');
  static const MethodChannel _net = MethodChannel('com.elmahdi.waraqatak/sync_net');

  static final RegExp _codeChars = RegExp(r'^[a-z0-9_]{1,40}$');
  static final RegExp _msDetail = RegExp(r'^ms=(\d{1,9})$');

  static String _code(Object? v) => v is String && _codeChars.hasMatch(v) ? v : 'other';

  static String _time(Object? v) {
    final t = v is DateTime ? v : DateTime.tryParse('${v ?? ''}');
    return t == null ? '-' : t.toUtc().toIso8601String().substring(0, 19);
  }

  /// Brand and series words a device model class may contain.
  static const Set<String> _modelWords = {
    'samsung', 'galaxy', 'note', 'xiaomi', 'redmi', 'poco', 'mi', 'oppo', 'reno', 'vivo', 'realme',
    'tecno', 'spark', 'camon', 'pova', 'infinix', 'hot', 'smart', 'zero', 'itel', 'huawei', 'nova',
    'honor', 'nokia', 'motorola', 'moto', 'google', 'pixel', 'oneplus', 'nord', 'lenovo', 'zte',
    'blade', 'sony', 'xperia', 'lg', 'alcatel', 'pro', 'plus', 'lite', 'max', 'ultra', 'mini', 'prime',
    'neo', 'play', 'power', 'android', 'emulator', 'sdk', 'gphone',
  };

  /// Device model class (e.g. "Samsung Galaxy A16"), from an allow-list:
  /// brand and series words from [_modelWords], and short model codes that
  /// contain a digit (A16, SM-A165F) without long digit runs. Anything else
  /// is dropped, so free text can never come through. At most 5 words.
  static String modelClass(Object? raw) {
    final code = RegExp(r'^[A-Za-z0-9-]{1,12}$');
    final words = '${raw ?? ''}'.split(RegExp(r'\s+')).where((w) {
      if (_modelWords.contains(w.toLowerCase())) return true;
      return code.hasMatch(w) && RegExp(r'\d').hasMatch(w) && !RegExp(r'\d{5,}').hasMatch(w);
    }).take(5);
    final s = words.join(' ');
    return s.isEmpty ? 'unknown' : s;
  }

  static String _short(Object? id) {
    final s = '${id ?? ''}';
    return RegExp(r'^[0-9a-f]{6}').hasMatch(s) ? s.substring(0, 6) : '------';
  }

  static Future<Map<String, String>> _deviceInfo() async {
    final out = <String, String>{};
    try {
      final m = await _device.invokeMapMethod<String, Object?>('getDeviceInfo');
      out['release'] = '${m?['release'] ?? ''}';
      out['model'] = '${m?['formattedName'] ?? ''}';
    } on Object {
      // not on Android
    }
    try {
      out['abi'] = await _net.invokeMethod<String>('abi') ?? '';
    } on Object {
      // not on Android
    }
    return out;
  }

  static String _release(Object? v) {
    final s = '${v ?? ''}';
    return RegExp(r'^[0-9]{1,2}(\.[0-9]{1,2}){0,2}$').hasMatch(s) ? s : '?';
  }

  static String _abi(Object? v) {
    final s = '${v ?? ''}';
    return RegExp(r'^[a-z0-9_-]{1,20}$').hasMatch(s) ? s : '?';
  }

  /// Report available before the database is open (start-up failures).
  static Future<String> startupReport({Map<String, String>? deviceInfo}) async {
    final d = deviceInfo ?? await _deviceInfo();
    final b = StringBuffer()
      ..writeln('Waraqatak diagnostics (redacted)')
      ..writeln('app: ${AppConstants.appVersion}+${AppConstants.appBuild}')
      ..writeln('android: ${_release(d['release'])}')
      ..writeln('device: ${modelClass(d['model'])}')
      ..writeln('abi: ${_abi(d['abi'])}')
      ..writeln('sync contract: $vendoredContract, protocol $protocolVersion (min $minProtocolVersion), schema $syncSchemaVersion')
      ..writeln('crypto self-test: ${_crypto()}')
      ..writeln('relay host: ${Uri.tryParse(AppCloudConfig.apiBaseUrl)?.host ?? '-'}')
      ..writeln('start-up events:');
    for (final e in (await DiagEvents.all()).reversed.take(50)) {
      final nums = [
        for (final k in e.entries)
          if (DiagEvents.numberKeys.contains(k.key) && k.value is int) '${k.key}=${k.value}',
      ];
      b.writeln('  ${_time(e['at'])} ${_code(e['code'])}${nums.isEmpty ? '' : ' ${nums.join(' ')}'}');
    }
    return b.toString();
  }

  static String _crypto() {
    final ok = SyncCrypto.nativeVerified;
    if (ok == null) return 'not run';
    if (ok) return 'platform backend passed';
    final step = (SyncCrypto.lastFailure ?? '').split(' ').first;
    return 'fell back to pure Dart (step ${_code(step.replaceAll(RegExp(r'[^a-z0-9]'), '_'))})';
  }

  /// Full report: start-up part plus sync state, counts and the last 50
  /// sync events.
  /// Camera part (pairing QR scan): permission state, number of cameras,
  /// whether the system privacy switch exists (its state is not readable),
  /// the scanner library and model, and the last camera error code.
  static Future<String> cameraSection({CameraAccess? access}) async {
    final st = await (access ?? CameraAccess.instance).state();
    final last = await CameraAccess.lastError();
    return 'camera: permission ${st.permission.name}, cameras ${st.cameras}, '
        'privacy switch ${st.privacyToggle ? 'present (state not readable)' : 'absent'}\n'
        'scanner: ${CameraAccess.scannerLibrary}\n'
        'last camera error: ${last ?? '-'}\n';
  }

  static Future<String> fullReport({SyncService? service, Map<String, String>? deviceInfo, CameraAccess? camera}) async {
    final s = service ?? SyncService.instance;
    final b = StringBuffer(await startupReport(deviceInfo: deviceInfo))..write(await cameraSection(access: camera));
    b.write('sync connection:\n${await s.connectionSummary()}');
    final f = RemoteSyncFlags.read();
    final st = s.status.value;
    b
      ..writeln('flags: sync_enabled=${f.syncEnabled} relay_enabled=${f.relayEnabled} '
          'min_protocol=${f.minProtocol ?? 'invalid'}')
      ..writeln('linked: ${st.linked}, state: ${st.block.name}, transport: ${st.link.name}, '
          'admin: ${st.admin}, needs resync: ${st.needsSnapshot}')
      ..writeln('last error: ${st.error == null ? '-' : _code(st.error)}')
      ..writeln('last sync: ${_time(st.lastSync)}, last LAN: ${_time(s.lastLanAt)}, last internet: ${_time(s.lastRelayAt)}')
      ..writeln('PC discovery: ${s.lastDiscovery == null ? 'not run' : _code(s.lastDiscovery)}, '
          'NSD services seen: ${s.lastDiscoveryNsd}, at ${_time(s.lastDiscoveryAt)}');
    if (!s.isLinked) return b.toString();
    try {
      final e = s.engine!;
      b.writeln('this device: ${_short(e.deviceId)}');
      final devices = await s.devices();
      b.writeln('devices: ${devices.where((d) => !d.revoked).length} active, ${devices.where((d) => d.revoked).length} unlinked');
      for (final d in devices) {
        final platform = d.platform == 'windows' || d.platform == 'android' ? d.platform : 'other';
        b.writeln('  ${_short(d.id)} $platform${d.admin ? ' admin' : ''}${d.revoked ? ' unlinked' : ''}${d.me ? ' (this)' : ''}');
      }
      final c = await s.diagnosticCounts();
      b.writeln('counts: pending marks ${c['pending_marks']}, unsent changes ${c['unsent_changes']}, '
          'open conflicts ${c['open_conflicts']}');
      b.writeln('sync events (newest first):');
      for (final r in (await s.recentLog()).take(50)) {
        final m = _msDetail.firstMatch('${r['detail'] ?? ''}');
        final level = r['level'] == 'error' || r['level'] == 'warn' || r['level'] == 'info' ? r['level'] : 'other';
        b.writeln('  ${_time(r['at'])} $level ${_code(r['code'])}${m == null ? '' : ' ${m.group(1)} ms'}');
      }
    } on Object catch (e) {
      b.writeln('sync state unavailable: ${_code(e.runtimeType.toString().toLowerCase())}');
    }
    return b.toString();
  }
}
