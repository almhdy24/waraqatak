import 'dart:async';

import 'package:elmahdi_cloud/elmahdi_cloud.dart' show newInstallationKey;
import 'analytics/analytics_service.dart';
import 'package:flutter/foundation.dart' show visibleForTesting, debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../core/feature_gate.dart';
import '../models/entitlement.dart';
import 'access/access_guard.dart';
import 'access/permission_registry.dart';
import 'activation_service.dart';
import 'license_key.dart';
import 'license_notification_service.dart';

/// Key/value storage used by [LicenseService]. Production uses
/// [SecureLicenseStorage]; tests inject an in-memory fake.
abstract class LicenseStorage {
  Future<String?> read({required String key});
  Future<bool> write({required String key, required String value});
  Future<void> delete({required String key});
}

/// Signals a failure in the underlying [LicenseStorage] implementation.
class LicenseStorageException implements Exception {
  final String key;
  final Object cause;
  const LicenseStorageException(this.key, this.cause);
  @override
  String toString() => 'LicenseStorageException($key): $cause';
}

/// Android Keystore-backed storage (EncryptedSharedPreferences).
class SecureLicenseStorage implements LicenseStorage {
  const SecureLicenseStorage();

  // v11 uses RSA-OAEP + AES-GCM via Android Keystore by default (API 23+).
  // resetOnError: false — don't silently wipe data on Keystore errors.
  static const _store = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
  );

  @override
  Future<String?> read({required String key}) async {
    try {
      return await _store.read(key: key);
    } on Object catch (e) {
      throw LicenseStorageException(key, e);
    }
  }

  @override
  Future<bool> write({required String key, required String value}) async {
    try {
      await _store.write(key: key, value: value);
      return true;
    } on Object catch (_) {
      return false;
    }
  }

  @override
  Future<void> delete({required String key}) async {
    try {
      await _store.delete(key: key);
    } on Object catch (e) {
      debugPrint('[Waraqatak] secure storage delete failed for $key: $e');
    }
  }
}

/// Manages device identity, trial tracking, and license persistence.
///
/// All sensitive values are stored in Android EncryptedSharedPreferences
/// (backed by the Android Keystore).
///
/// **Persistence note:** Android's EncryptedSharedPreferences are deleted on
/// uninstall, but device identity is derived deterministically from hardware
/// identifiers (Settings.Secure.ANDROID_ID hashed with SHA-256) and verified
/// against the central licensing server (`app_trials`). Reinstalling or clearing
/// app data does not grant a fresh trial: the server-authoritative trial window
/// and original trial start timestamp are preserved.
class LicenseService {
  LicenseService._(this._store, this._clock);
  static final instance =
      LicenseService._(const SecureLicenseStorage(), DateTime.now);

  /// A service with its own storage and clock. Tests only.
  @visibleForTesting
  factory LicenseService.forTesting({
    required LicenseStorage storage,
    required DateTime Function() clock,
  }) =>
      LicenseService._(storage, clock);

  final LicenseStorage _store;
  final DateTime Function() _clock;

  // Storage keys
  static const _kDeviceId      = 'wq_device_id';
  static const _kTrialStart    = 'wq_trial_start';
  static const _kLastLaunch    = 'wq_last_launch';
  static const _kLicenseKey    = 'wq_license_key';
  static const _kLicenseExpiry = 'wq_license_expiry';
  static const _kLicenseStatus = 'wq_license_status';
  static const _kLicenseType      = 'wq_license_type';
  static const _kLastSeen         = 'wq_last_seen';
  static const _kActivationToken  = 'wq_activation_token';
  static const _kTrialServerStart = 'wq_trial_server_start';
  static const _kTrialServerExpiry = 'wq_trial_server_expiry';
  static const _kTrialServerStatus = 'wq_trial_server_status';
  static const _kDeviceModelCache = 'wq_device_model_cache';
  static const _kInstallationKey = 'wq_cloud_installation';

  static const int _trialDays = 14;

  /// In-memory cache so entitlement is only computed once per session.
  EntitlementState? _cached;

  bool _storageFault = false;
  bool get hasStorageFault => _storageFault;

  Future<String?> _read(String key) async {
    try {
      return await _store.read(key: key);
    } on LicenseStorageException {
      _storageFault = true;
      return null;
    }
  }

  // ── Device ID & Model ──────────────────────────────────────────────────────

  static const _deviceChannel = MethodChannel('com.elmahdi.waraqatak/device');

  /// Hardware device name / model (e.g. "Samsung Galaxy A16").
  /// Informational metadata for display only — not used as an identity secret.
  Future<String> getDeviceModel() async {
    final cached = await _read(_kDeviceModelCache);
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }
    String model = 'Android Device';
    try {
      final res = await _deviceChannel.invokeMethod<String>('getDeviceModel');
      if (res != null && res.trim().isNotEmpty) {
        model = res.trim();
      }
    } catch (_) {}
    await _store.write(key: _kDeviceModelCache, value: model);
    return model;
  }

  /// Device identifier sent to the licensing server as `machine_id`.
  ///
  /// An already stored id is always kept, so existing activations stay valid.
  /// New installs derive the id from a hash of the Android ID, which is
  /// stable across uninstall/reinstall on the same device, so a reinstall
  /// can re-activate the same key.
  ///
  /// If the platform channel cannot obtain a valid Android ID (e.g. broken emulator
  /// value, restricted OS environment, or platform channel error), this method throws
  /// a [StateError] instead of generating a random transient UUID that would break
  /// device identity stability across reinstallations.
  Future<String> getOrCreateDeviceId() async {
    var id = await _read(_kDeviceId);
    if (id == null || id.isEmpty) {
      final stableId = await _stableDeviceId();
      if (stableId == null || stableId.isEmpty) {
        throw StateError(
          'Stable device identifier could not be retrieved from the operating system.',
        );
      }
      id = stableId;
      await _store.write(key: _kDeviceId, value: id);
    }
    return id;
  }

  Future<String?> _stableDeviceId() async {
    try {
      final hash = await _deviceChannel.invokeMethod<String>('stableIdHash');
      return hash == null ? null : uuidFromHash(hash);
    } catch (_) {
      return null;
    }
  }

  /// Formats the first 128 bits of a hex digest as a UUID (version 8,
  /// RFC 9562 custom), keeping the `machine_id` shape of earlier installs.
  static String? uuidFromHash(String hexDigest) {
    final hex = hexDigest.toLowerCase();
    if (!RegExp(r'^[0-9a-f]{32,}$').hasMatch(hex)) return null;
    final b = List<int>.generate(
        16, (i) => int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16));
    b[6] = (b[6] & 0x0f) | 0x80; // version 8
    b[8] = (b[8] & 0x3f) | 0x80; // variant 10
    return _formatUuid(b);
  }

  // ── Cloud installation key ─────────────────────────────────────────────────

  Future<String?> _installationLock = Future.value(null);

  /// The per-install secret the licence API binds a seat to.
  ///
  /// Created once, persisted and read back BEFORE it is used, never
  /// regenerated (not on startup, not when a licence is removed). Returns null
  /// when it cannot be stored, in which case nothing may be redeemed.
  /// Calls are serialised so two taps cannot create two keys.
  Future<String?> getOrCreateInstallationKey() {
    final next = _installationLock.then((_) => _createInstallationKey());
    _installationLock = next.catchError((_) => null);
    return next;
  }

  Future<String?> _createInstallationKey() async {
    final existing = await _read(_kInstallationKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final key = newInstallationKey();
    final ok = await _store.write(key: _kInstallationKey, value: key);
    if (!ok) return null;
    final back = await _read(_kInstallationKey);
    return back == key ? key : null;
  }

  /// The stored installation key, or null when none was ever created.
  Future<String?> readInstallationKey() async {
    final v = await _read(_kInstallationKey);
    return (v == null || v.isEmpty) ? null : v;
  }

  // ── Entitlement ────────────────────────────────────────────────────────────

  Future<EntitlementState> checkEntitlement({bool force = false}) async {
    if (!force && _cached != null) return _cached!;
    _cached = await _compute();
    FeatureGate.setEntitlement(_cached);
    return _cached!;
  }

  void invalidateCache() {
    _cached = null;
    FeatureGate.setEntitlement(null);
  }

  Future<EntitlementState> _compute() async {
    _storageFault = false;
    String? deviceId;
    try {
      deviceId = await getOrCreateDeviceId();
    } catch (_) {
      // In restricted environments where Android ID cannot be obtained and no ID
      // was previously stored, fall back to an unpersisted placeholder so basic trial
      // evaluation and offline documents flow can continue without crashing.
      deviceId = '00000000-0000-0000-0000-000000000000';
    }
    final now = _clock();

    await _updateLastLaunch(now);

    // ── License ───────────────────────────────────────────────────────────────
    final licenseKey = await _read(_kLicenseKey);
    if (licenseKey != null && licenseKey.isNotEmpty) {
      final statusStr = await _read(_kLicenseStatus);
      if (statusStr == 'revoked') {
        return EntitlementState(
          status: EntitlementStatus.licenseRevoked,
          deviceId: deviceId,
        );
      }
      if (statusStr == 'expired') {
        DateTime? exp;
        final expiryStr = await _read(_kLicenseExpiry);
        if (expiryStr != null && expiryStr.isNotEmpty) {
          exp = DateTime.tryParse(expiryStr);
        }
        return EntitlementState(
          status: EntitlementStatus.licenseExpired,
          deviceId: deviceId,
          licenseExpiresAt: exp,
        );
      }

      // License expiry is compared against a clock that never runs backwards.
      final effectiveNow = await _effectiveNow(now);

      final expiryStr = await _read(_kLicenseExpiry);
      final storedType = await _read(_kLicenseType);
      DateTime? expiry;
      var usable = true;
      if (expiryStr != null && expiryStr.isNotEmpty) {
        expiry = DateTime.tryParse(expiryStr);
        // A stored expiry that cannot be read must never mean "unlimited".
        if (expiry == null) usable = false;
      } else {
        // Licenses stored before expiries were recorded fall back to the
        // expiry signed into the key itself.
        final claims = LicenseKeyClaims.tryParse(licenseKey);
        expiry = claims?.expiresAt;
        if (claims != null && claims.malformed) usable = false;
      }

      // No expiry is only valid for a lifetime or perpetual license. Installs activated
      // before the license type was stored have no type and keep the earlier
      // behaviour (no expiry = lifetime) so existing users are not locked.
      final typeAllowsNoExpiry = storedType == null ||
          storedType.isEmpty ||
          storedType == LicenseKeyClaims.lifetimeType ||
          storedType.toLowerCase() == LicenseKeyClaims.perpetualType;
      if (usable && expiry == null && !typeAllowsNoExpiry) usable = false;

      if (!usable || (expiry != null && expiry.isBefore(effectiveNow))) {
        return EntitlementState(
          status: EntitlementStatus.licenseExpired,
          deviceId: deviceId,
          licenseExpiresAt: expiry,
        );
      }
      return EntitlementState(
        status: EntitlementStatus.licensed,
        deviceId: deviceId,
        licenseExpiresAt: expiry,
      );
    }

    // ── Trial ─────────────────────────────────────────────────────────────────
    final trialStart = await _getOrInitTrialStart(now);
    final effective = await _effectiveNow(now);

    // 1. Authoritative server-side trial status check
    final serverStatus = await _read(_kTrialServerStatus);
    if (serverStatus == 'expired') {
      return EntitlementState(
        status: EntitlementStatus.trialExpired,
        deviceId: deviceId,
      );
    }

    final serverExpiryStr = await _read(_kTrialServerExpiry);
    if (serverExpiryStr != null && serverExpiryStr.isNotEmpty) {
      final serverExpiry = DateTime.tryParse(serverExpiryStr);
      if (serverExpiry != null) {
        final serverRemaining = serverExpiry.difference(effective);
        if (serverRemaining.isNegative) {
          await _store.write(key: _kTrialServerStatus, value: 'expired');
          return EntitlementState(
            status: EntitlementStatus.trialExpired,
            deviceId: deviceId,
          );
        }
        return EntitlementState(
          status: EntitlementStatus.trialActive,
          deviceId: deviceId,
          trialDaysRemaining: (serverRemaining.inDays + 1).clamp(0, _trialDays),
        );
      }
    }

    // 2. Local fallback if server trial not yet retrieved
    final remaining =
        trialStart.add(const Duration(days: _trialDays)).difference(effective);

    if (remaining.isNegative) {
      return EntitlementState(
        status: EntitlementStatus.trialExpired,
        deviceId: deviceId,
      );
    }
    return EntitlementState(
      status: EntitlementStatus.trialActive,
      deviceId: deviceId,
      trialDaysRemaining: (remaining.inDays + 1).clamp(0, _trialDays),
    );
  }

  // ── Trial ──────────────────────────────────────────────────────────────────

  Future<DateTime> _getOrInitTrialStart(DateTime now) async {
    final s = await _read(_kTrialStart);
    if (s != null && s.isNotEmpty) {
      final dt = DateTime.tryParse(s);
      if (dt != null) return dt;
    }

    // If trial start was not recorded (e.g. key was activated on first run
    // or legacy install), derive start from historical evidence if available
    // to prevent granting a fresh trial upon license removal.
    DateTime start = now;
    final seenStr = await _read(_kLastSeen);
    final launchStr = await _read(_kLastLaunch);
    final seen = seenStr != null ? DateTime.tryParse(seenStr) : null;
    if (seen != null && seen.isBefore(start)) {
      start = seen;
    }
    final launch = launchStr != null ? DateTime.tryParse(launchStr) : null;
    if (launch != null && launch.isBefore(start)) {
      start = launch;
    }

    await _store.write(key: _kTrialStart, value: start.toIso8601String());
    return start;
  }

  /// `max(wall clock, last time seen)`. The last-seen time is persisted and
  /// only ever moves forward, so setting the device clock back does not
  /// bring an expired license back.
  Future<DateTime> _effectiveNow(DateTime now) async {
    final s = await _read(_kLastSeen);
    final seen = (s == null || s.isEmpty) ? null : DateTime.tryParse(s);
    if (seen == null || now.isAfter(seen)) {
      await _store.write(key: _kLastSeen, value: now.toUtc().toIso8601String());
      return now;
    }
    return seen;
  }

  /// Clock-rollback protection: if current time is significantly behind the
  /// last recorded launch time, advance the trial start by the rollback delta
  /// so the user cannot gain extra trial days by rewinding the device clock.
  Future<void> _updateLastLaunch(DateTime now) async {
    final nowUtc = now.toUtc();
    final s = await _read(_kLastLaunch);
    if (s != null && s.isNotEmpty) {
      final last = s.endsWith('Z') ? DateTime.tryParse(s) : null; // old local-time values (no Z) are ignored once
      if (last != null) {
        final rollback = last.difference(nowUtc); // positive when clock went back
        if (rollback > const Duration(minutes: 2)) {
          final trialStr = await _read(_kTrialStart);
          if (trialStr != null && trialStr.isNotEmpty) {
            final ts = DateTime.tryParse(trialStr);
            if (ts != null) {
              final adjusted = ts.add(rollback);
              await _store.write(
                  key: _kTrialStart, value: adjusted.toIso8601String());
            }
          }
        }
      }
    }
    await _store.write(key: _kLastLaunch, value: nowUtc.toIso8601String());
  }

  // ── License Persistence ────────────────────────────────────────────────────

  Future<bool> storeLicense({
    required String licenseKey,
    required DateTime? expiresAt,
    required bool isActive,
    String? licenseType,
    String? activationToken,
  }) async {
    AccessGuard.require(PermissionRegistry.licenseManage);
    // Seed trial start if not already set, binding trial lifetime from
    // the installation / activation time.
    await _getOrInitTrialStart(_clock());
    var ok = true;
    ok = await _store.write(key: _kLicenseKey, value: licenseKey) && ok;
    ok = await _store.write(key: _kLicenseType, value: licenseType ?? '') && ok;
    ok = await _store.write(
        key: _kLicenseExpiry, value: expiresAt?.toIso8601String() ?? '') && ok;
    ok = await _store.write(
        key: _kLicenseStatus, value: isActive ? 'active' : 'revoked') && ok;
    if (activationToken != null) {
      ok = await _store.write(key: _kActivationToken, value: activationToken) && ok;
    }
    final back = await _read(_kLicenseKey);
    if (!ok || back != licenseKey) {
      await _store.delete(key: _kLicenseKey);
      await _store.delete(key: _kLicenseExpiry);
      await _store.delete(key: _kLicenseStatus);
      await _store.delete(key: _kLicenseType);
      await _store.delete(key: _kActivationToken);
      invalidateCache();
      return false;
    }
    invalidateCache();
    return true;
  }

  Future<String?> get licenseKey => _read(_kLicenseKey);

  /// Authoritatively syncs free trial status with the licensing API.
  Future<void> syncTrialWithServer({bool force = false}) async {
    try {
      if (!force) {
        final key = await _read(_kLicenseKey);
        final status = await _read(_kLicenseStatus);
        if (key != null && key.isNotEmpty && status == 'active') {
          // Device is actively licensed; avoid claiming stray trial or dispatching trial notifications
          return;
        }
      }

      final deviceId = await getOrCreateDeviceId();
      final model = await getDeviceModel();

      final result = await ActivationService.claimTrial(
        deviceId: deviceId,
        deviceModel: model,
      );

      if (result == null || !result.success) return;

      if (result.eligible) {
        // First successful trial claim on this device (names/outcomes only, no identifiers).
        try {
          AnalyticsService.instance.track(AnalyticsEvent.trialStarted);
        } catch (_) {}
      }

      if (result.startedAt != null) {
        await _store.write(
          key: _kTrialServerStart,
          value: result.startedAt!.toIso8601String(),
        );
      }
      if (result.expiresAt != null) {
        await _store.write(
          key: _kTrialServerExpiry,
          value: result.expiresAt!.toIso8601String(),
        );
      }
      await _store.write(
        key: _kTrialServerStatus,
        value: result.status,
      );

      invalidateCache();

      // Dispatch in-app notifications
      if (result.status == 'expired' || result.daysRemaining <= 0) {
        await LicenseNotificationService.instance.onTrialExpired();
      } else if (result.status == 'active') {
        if (result.daysRemaining <= 3) {
          await LicenseNotificationService.instance.onTrialExpiring(
            daysRemaining: result.daysRemaining,
          );
        } else if (result.eligible) {
          await LicenseNotificationService.instance.onTrialStarted(
            daysRemaining: result.daysRemaining,
          );
        }
      }
    } catch (_) {}
  }

  /// Authoritatively re-verifies stored license against the server.
  ///
  /// Prevents bypass via stale offline state or local tampering.
  /// If the server revoked or expired the key/device, entitlement fails closed.
  /// If the server is offline or unreachable, legitimate paying customers are NOT locked out.
  Future<void> verifyLicenseOnline() async {
    try {
      final key = await _read(_kLicenseKey);
      if (key == null || key.isEmpty) return;

      // A licence stored by the retired server has no cloud seat. It is
      // honoured offline until its own expiry and never revoked by a cloud
      // check, which could not know it. The owner re-issues a cloud code.
      if (!ActivationService.isCloudStoredKey(key)) return;

      final deviceId = await getOrCreateDeviceId();
      final decision = await ActivationService.verifyLicenseDecision(
        deviceId: deviceId,
      );

      switch (decision.outcome) {
        case LicenseVerifyOutcome.unreachable:
          // Network/connectivity failure — preserve offline use, never revoke.
          return;
        case LicenseVerifyOutcome.expired:
          await _store.write(key: _kLicenseStatus, value: 'expired');
          invalidateCache();
          await LicenseNotificationService.instance.onLicenseExpired();
        case LicenseVerifyOutcome.rejected:
          // The API reports a lapsed licence the same way as a revoked one
          // (no Pro grant). The stored end date tells them apart.
          final expiryStr = await _read(_kLicenseExpiry);
          final expiry = (expiryStr == null || expiryStr.isEmpty)
              ? null
              : DateTime.tryParse(expiryStr);
          if (expiry != null && !expiry.isAfter(_clock())) {
            await _store.write(key: _kLicenseStatus, value: 'expired');
            invalidateCache();
            await LicenseNotificationService.instance.onLicenseExpired();
          } else {
            await _store.write(key: _kLicenseStatus, value: 'revoked');
            invalidateCache();
            await LicenseNotificationService.instance
                .onLicenseRevoked(reason: decision.reason ?? '');
          }
        case LicenseVerifyOutcome.valid:
          // Confirmed valid by server; follow its end date (a renewal or a
          // shortened grant), empty means no end.
          await _store.write(key: _kLicenseStatus, value: 'active');
          final expDate = decision.expiresAt;
          await _store.write(
            key: _kLicenseExpiry,
            value: expDate?.toIso8601String() ?? '',
          );
          await _store.write(
            key: _kLicenseType,
            value: expDate == null
                ? LicenseKeyClaims.perpetualType
                : ActivationService.timedType,
          );
          if (expDate != null) {
            final days = expDate.difference(_clock()).inDays;
            if (days > 0 && days <= 7) {
              await LicenseNotificationService.instance
                  .onLicenseExpiring(daysRemaining: days);
            }
          }
          invalidateCache();
      }
    } catch (_) {}
  }

  /// Deletes the stored license from this device.
  ///
  /// Clears `wq_license_key`, `wq_license_expiry`, `wq_license_status`,
  /// `wq_license_type`, and `wq_activation_token` so entitlement falls back to
  /// the trial path (or expired-trial path if the 14-day window has elapsed).
  /// The device identifier and trial start markers are intentionally **not**
  /// touched — removing the key is not meant to grant a fresh trial. The
  /// last-seen time is kept too, so removing a key cannot be used to rewind
  /// the clock guard.
  Future<void> clearLicense() async {
    AccessGuard.require(PermissionRegistry.licenseManage);
    await _store.delete(key: _kLicenseKey);
    await _store.delete(key: _kLicenseExpiry);
    await _store.delete(key: _kLicenseStatus);
    await _store.delete(key: _kLicenseType);
    await _store.delete(key: _kActivationToken);
    invalidateCache();
  }

  // ── UUID Formatting ────────────────────────────────────────────────────────

  static String _formatUuid(List<int> b) {
    String h(int v) => v.toRadixString(16).padLeft(2, '0');
    return '${h(b[0])}${h(b[1])}${h(b[2])}${h(b[3])}-'
        '${h(b[4])}${h(b[5])}-'
        '${h(b[6])}${h(b[7])}-'
        '${h(b[8])}${h(b[9])}-'
        '${h(b[10])}${h(b[11])}${h(b[12])}${h(b[13])}${h(b[14])}${h(b[15])}';
  }
}
