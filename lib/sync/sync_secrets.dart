import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';

/// Device key and group keyring in Windows secure storage (DPAPI, per
/// Windows user; contract 6.2). Never in SQLite, files, backups, logs or
/// crash reports: nothing here is printed, and errors carry no values.
class SecureSyncSecrets implements SyncSecrets {
  const SecureSyncSecrets([this._store = const FlutterSecureStorage()]);

  final FlutterSecureStorage _store;

  static const _device = 'wq_sync_device';
  static const _keyring = 'wq_sync_keyring';

  @override
  Future<Uint8List?> readDevice() async {
    final v = await _store.read(key: _device);
    return v == null || v.isEmpty ? null : base64Decode(v);
  }

  @override
  Future<void> writeDevice(Uint8List secret) async {
    await _store.write(key: _device, value: base64Encode(secret));
    final back = await readDevice();
    if (back == null || back.length != secret.length) {
      throw const SyncException('secret_storage');
    }
  }

  @override
  Future<String?> readKeyring() => _store.read(key: _keyring);

  @override
  Future<void> writeKeyring(String canonicalJson) async {
    await _store.write(key: _keyring, value: canonicalJson);
    if (await readKeyring() != canonicalJson) {
      throw const SyncException('secret_storage');
    }
  }

  /// Leaving the group: a new device key is made next time, because the
  /// relay keeps the old one as a tombstone forever (contract 8.4).
  Future<void> forget() async {
    await _store.delete(key: _keyring);
    await _store.delete(key: _device);
  }
}
