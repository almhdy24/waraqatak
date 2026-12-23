import 'package:waraqatak_sync/waraqatak_sync.dart' show protocolVersion, SyncFlags;

import '../services/activation_service.dart';
import '../services/app_ops_service.dart';
import '../services/cloud/cloud_clients.dart';
import '../services/license_service.dart';

/// Why sync does not run right now (shown in plain Arabic, contract 12).
enum SyncBlock {
  none,

  /// `sync_enabled` is off or missing in the remote config (kill switch).
  serviceOff,

  /// `sync_min_protocol` is above this build (or not a whole number).
  updateRequired,

  /// No server-confirmed licence or trial.
  licenceNeeded,

  /// The licence was not confirmed online in the last 7 days.
  licenceNeedsInternet,

  /// The owner has not turned sync on (default).
  ownerOff,

  /// The owner paused sync.
  paused,
}

/// Remote switches as this device last received them (contract 11).
class RemoteSyncFlags {
  const RemoteSyncFlags({
    required this.syncEnabled,
    required this.relayEnabled,
    required this.minProtocol,
  });

  final bool syncEnabled;
  final bool relayEnabled;

  /// Null when the value is not a whole number (fail closed).
  final int? minProtocol;

  /// Missing keys are off (contract 11).
  static RemoteSyncFlags read([AppOpsService? ops]) {
    final o = ops ?? AppOpsService.instance;
    final raw = o.getString('sync_min_protocol');
    int? min = 1;
    if (raw != null) {
      final d = double.tryParse(raw.trim());
      min = d != null && d == d.roundToDouble() && d >= 0 ? d.toInt() : null;
    }
    return RemoteSyncFlags(
      syncEnabled: o.getBool('sync_enabled'),
      relayEnabled: o.getBool('sync_relay_enabled'),
      minProtocol: min,
    );
  }

  bool get protocolOk => minProtocol != null && minProtocol! <= protocolVersion;

  /// What the PC tells LAN peers in `hello` (its cached copy).
  SyncFlags toWire() => SyncFlags(
    syncEnabled: syncEnabled && protocolOk,
    relayEnabled: relayEnabled,
    minProtocol: minProtocol ?? (protocolVersion + 1),
  );
}

abstract final class SyncGate {
  /// A cached confirmation older than this does not count (contract 11).
  static const Duration maxConfirmationAge = Duration(days: 7);

  /// Android: the licence code keeps no "last confirmed by the server"
  /// time, so sync keeps its own stamp ([SyncLicence]); fresh when it is
  /// at most [maxConfirmationAge] old and not in the future.
  static bool licenceFresh(DateTime? confirmedAt, DateTime now) =>
      confirmedAt != null &&
      !confirmedAt.toUtc().isAfter(now.toUtc().add(const Duration(minutes: 5))) &&
      now.toUtc().difference(confirmedAt.toUtc()) <= maxConfirmationAge;

  static SyncBlock evaluate({
    required RemoteSyncFlags flags,
    required bool licenceActive,
    required bool licenceFresh,
    required bool ownerOn,
    required bool paused,
  }) {
    if (!ownerOn) return SyncBlock.ownerOff;
    if (!flags.syncEnabled) return SyncBlock.serviceOff;
    if (!flags.protocolOk) return SyncBlock.updateRequired;
    if (!licenceActive) return SyncBlock.licenceNeeded;
    if (!licenceFresh) return SyncBlock.licenceNeedsInternet;
    if (paused) return SyncBlock.paused;
    return SyncBlock.none;
  }

  /// Current block for this device.
  static SyncBlock current({
    required bool ownerOn,
    required bool paused,
    required bool licenceActive,
    required DateTime? licenceConfirmedAt,
    DateTime? now,
  }) =>
      evaluate(
        flags: RemoteSyncFlags.read(),
        licenceActive: licenceActive,
        licenceFresh: licenceFresh(licenceConfirmedAt, now ?? DateTime.now()),
        ownerOn: ownerOn,
        paused: paused,
      );
}

/// Server confirmation of the licence or trial for sync (contract 11),
/// using the app's existing read-only checks; the licence code is not
/// changed. A successful relay `hello` also counts: the relay re-checks
/// the licence server-side (8.2.1).
abstract final class SyncLicence {
  /// True when this device may use Pro features now (local state).
  static Future<bool> active([LicenseService? l]) async {
    try {
      return (await (l ?? LicenseService.instance).checkEntitlement()).isSubscriptionActive;
    } catch (_) {
      return false;
    }
  }

  /// Asks the server once; true only when it answered "active".
  static Future<bool> confirmOnline([LicenseService? l]) async => await check(l) == LicenceCheck.confirmed;

  /// Asks the server once and says why the licence was not confirmed:
  /// the server said no ([LicenceCheck.invalid]), the key is a legacy
  /// offline key the server cannot confirm ([LicenceCheck.legacyKey]), or no
  /// answer came back ([LicenceCheck.unreachable]). These used to collapse
  /// into one "connect to the internet" message.
  static Future<LicenceCheck> check([LicenseService? l]) async {
    final s = l ?? LicenseService.instance;
    try {
      final key = await s.licenseKey;
      final deviceId = await s.getOrCreateDeviceId();
      if (key != null && key.isNotEmpty && ActivationService.isCloudStoredKey(key)) {
        // These answer "unreachable" without any request: name them.
        if (!CloudClients.isConfigured) return LicenceCheck.notConfigured;
        if (await s.readInstallationKey() == null) return LicenceCheck.notActivated;
        final d = await ActivationService.verifyLicenseDecision(deviceId: deviceId);
        return switch (d.outcome) {
          LicenseVerifyOutcome.valid => LicenceCheck.confirmed,
          LicenseVerifyOutcome.unreachable => LicenceCheck.unreachable,
          LicenseVerifyOutcome.expired || LicenseVerifyOutcome.rejected => LicenceCheck.invalid,
        };
      }
      if (key != null && key.isNotEmpty) return LicenceCheck.legacyKey; // no server answer for these
      final t = await ActivationService.claimTrial(deviceId: deviceId, deviceModel: await s.getDeviceModel());
      if (t == null) return LicenceCheck.unreachable;
      return t.success && t.status == 'active' && t.daysRemaining > 0 ? LicenceCheck.confirmed : LicenceCheck.invalid;
    } catch (_) {
      return LicenceCheck.unreachable;
    }
  }
}

/// Outcome of [SyncLicence.check].
enum LicenceCheck { confirmed, invalid, legacyKey, notConfigured, notActivated, unreachable }
