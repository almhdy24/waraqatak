import 'dart:async';
import 'dart:io';

import 'package:elmahdi_cloud/elmahdi_cloud.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/constants/cloud_config.dart';
import 'access/access_guard.dart';
import 'access/permission_registry.dart';
import 'cloud/cloud_clients.dart';
import 'license_key.dart';
import 'license_notification_service.dart';
import 'license_service.dart';

/// Deterministic result of an activation attempt.
///
/// The screen maps each outcome to one user-facing sentence (see
/// `AppLocalizations`). The result never leaks server internals (status
/// codes, validation errors) and never varies with locale.
enum ActivationOutcome {
  /// Server accepted the code; the license has been stored locally.
  success,

  /// Code is malformed or the API refused it as unknown (`invalid_invite`).
  /// The API answers wrong, already used, older than 24 hours and cancelled
  /// codes the same way on purpose, so the app cannot tell them apart either.
  invalid,

  /// Every seat of the licence is taken, or another device just took it
  /// (`seat_limit`, `already_bound`, `claimed`, `stale`).
  alreadyInUse,

  /// The licence is pinned to another device (`hardware_mismatch`).
  wrongDevice,

  /// The licence was revoked, cancelled or has ended (`inactive_license`).
  licenseEnded,

  /// The user cannot fix this from the app: an account licence, Licenses
  /// switched off for the app, or missing install data (`auth_required`,
  /// `disabled`, `installation_required`, `fingerprint_required`).
  needsSupport,

  /// Server returned HTTP 429. Caller should ask the user to wait.
  tooManyAttempts,

  /// Network error, timeout, 5xx, a response that could not be parsed, or no
  /// cloud key compiled into this build. Never shown as "invalid key": the
  /// code may well be valid.
  serverUnreachable,

  /// Device identity could not be verified securely by the operating system.
  deviceUnavailable,

  /// The server accepted the code but it could not be saved on this device.
  storageFailed,
}

/// Detailed result of an activation attempt containing the user-safe outcome
/// and an optional reference (the API's public error code) for support.
class DetailedActivationResult {
  final ActivationOutcome outcome;

  /// Public error code returned by the API (for example `invalid_invite`).
  /// Safe to show to the user for support lookup. Null on success.
  final String? referenceId;

  const DetailedActivationResult({required this.outcome, this.referenceId});
}

enum LicenseVerifyOutcome { valid, expired, rejected, unreachable }

class LicenseVerifyDecision {
  final LicenseVerifyOutcome outcome;

  /// Server-side end of the Pro grant, or null for a grant that never ends.
  /// Only meaningful when [outcome] is [LicenseVerifyOutcome.valid].
  final DateTime? expiresAt;
  final String? reason;
  const LicenseVerifyDecision(this.outcome, {this.expiresAt, this.reason});
}

/// Server-side free trial state (the answer of [CloudTrialAuthority]).
class TrialSnapshot {
  final bool success;
  final bool eligible;
  final DateTime? startedAt;
  final DateTime? expiresAt;

  /// `active` or `expired`.
  final String status;
  final int daysRemaining;
  const TrialSnapshot({
    required this.success,
    required this.eligible,
    required this.status,
    required this.daysRemaining,
    this.startedAt,
    this.expiresAt,
  });
}

/// Adapter for a server-enforced one-time trial. [CloudTrialAuthority] asks
/// Elmahdi Cloud; [LocalOnlyTrialAuthority] keeps the local rules computed by
/// `LicenseService` (a reinstall starts the local trial again).
abstract class TrialAuthority {
  Future<TrialSnapshot?> claim({required String deviceId, String? deviceModel});
}

/// No server involved, the local trial rules apply. Used by tests.
class LocalOnlyTrialAuthority implements TrialAuthority {
  const LocalOnlyTrialAuthority();

  @override
  Future<TrialSnapshot?> claim({
    required String deviceId,
    String? deviceModel,
  }) async => null;
}

/// Thin wrapper around the Elmahdi Cloud SDK used only for key activation.
///
/// Nothing is bought, priced, or paid for inside the app. The user enters a
/// previously obtained activation code (`lic_` + 48 hex characters, issued
/// in the cloud console) here to unlock Pro features. The data sent to the
/// server is the code, the per-install secret key (created once, kept in
/// secure storage) and a SHA-256 fingerprint derived from the device id.
class ActivationService {
  /// The device fingerprint the licence server sees (a SHA-256 of the project,
  /// environment and device id, never the raw id). The owner needs it to issue
  /// a licence pinned to this phone. Null when the device id is unavailable.
  static Future<String?> deviceFingerprint() async {
    try {
      final deviceId = await _license.getOrCreateDeviceId();
      if (deviceId.trim().isEmpty) return null;
      return CloudLicenses.fingerprint(
        AppCloudConfig.activeProject,
        AppCloudConfig.activeEnvironment,
        deviceId,
      );
    } catch (_) {
      return null;
    }
  }

  ActivationService._();

  /// App identifier the cloud console issues Waraqatak licences under.
  static const String appSlug = AppCloudConfig.appId;

  /// Shape of an activation code issued by Elmahdi Cloud.
  static final RegExp codeFormat = RegExp(r'^lic_[a-f0-9]{48}$');

  /// Characters an activation code may contain.
  static final RegExp keyCharacter = RegExp(r'[A-Za-z0-9_]');

  /// Prefix of the value stored locally for a cloud-bound licence. The real
  /// code is single use and is not kept; only a masked label is.
  static const String storedKeyPrefix = 'lic_';

  /// Stored `license_type` of a licence that ends on a date.
  static const String timedType = 'timed';

  /// True when the stored licence value was created by a cloud activation.
  /// Anything else is a licence from the retired server and is only honoured
  /// offline (see docs/CLOUD-SDK-MIGRATION.md).
  static bool isCloudStoredKey(String stored) =>
      stored.startsWith(storedKeyPrefix);

  /// Adapter for a server-enforced trial. Tests only may replace it.
  static TrialAuthority trialAuthority = const CloudTrialAuthority();

  static LicenseService? _licenseOverride;
  static LicenseService get _license =>
      _licenseOverride ?? LicenseService.instance;

  /// Use [service] instead of `LicenseService.instance`. Tests only.
  @visibleForTesting
  static void debugOverrideLicenseService(LicenseService? service) {
    _licenseOverride = service;
  }

  /// Restore defaults. Tests should call this in tearDown.
  @visibleForTesting
  static void debugReset() {
    _licenseOverride = null;
    trialAuthority = const CloudTrialAuthority();
  }

  /// Normalize a pasted code.
  ///
  /// Clipboard paste on Android commonly injects leading/trailing whitespace,
  /// newlines and invisible zero-width characters (ZWSP, ZWNJ, ZWJ, WJ, BOM).
  /// These are stripped from the entire string. Visible characters are never
  /// altered.
  static String normalizeKey(String input) {
    const zeroWidth = <String>[
      '\u200B', // ZERO WIDTH SPACE
      '\u200C', // ZERO WIDTH NON-JOINER
      '\u200D', // ZERO WIDTH JOINER
      '\u2060', // WORD JOINER
      '\uFEFF', // ZERO WIDTH NO-BREAK SPACE / BOM
    ];
    var s = input;
    for (final c in zeroWidth) {
      s = s.replaceAll(c, '');
    }
    return s.replaceAll(RegExp(r'[\s\r\n]+'), '');
  }

  /// Cheap local format check. Codes are lowercase hex; upper case produced
  /// by a keyboard is accepted and lowered.
  static bool isCodeFormat(String rawKey) =>
      codeFormat.hasMatch(normalizeKey(rawKey).toLowerCase());

  /// Activate [rawKey] on this device, returning the deterministic outcome.
  static Future<ActivationOutcome> activate(
    String rawKey,
    String deviceId,
  ) async {
    final result = await activateDetailed(rawKey, deviceId);
    return result.outcome;
  }

  /// Redeems [rawKey] for this installation.
  ///
  /// The installation key is created and persisted BEFORE the request, and
  /// is never regenerated, as the SDK requires. [deviceId] is the stable
  /// device id; its SHA-256 fingerprint is sent with every licence call.
  ///
  /// Codes that do not match [codeFormat] (including the retired 12-character
  /// and signed long keys) are rejected as [ActivationOutcome.invalid]
  /// without contacting the server.
  static Future<DetailedActivationResult> activateDetailed(
    String rawKey,
    String deviceId,
  ) async {
    AccessGuard.require(PermissionRegistry.licenseManage);
    final code = normalizeKey(rawKey).toLowerCase();
    if (!codeFormat.hasMatch(code)) {
      return const DetailedActivationResult(outcome: ActivationOutcome.invalid);
    }
    if (!CloudClients.isConfigured) {
      return const DetailedActivationResult(
        outcome: ActivationOutcome.serverUnreachable,
      );
    }
    if (deviceId.trim().isEmpty) {
      return const DetailedActivationResult(
        outcome: ActivationOutcome.deviceUnavailable,
      );
    }

    final installation = await _license.getOrCreateInstallationKey();
    if (installation == null) {
      return const DetailedActivationResult(
        outcome: ActivationOutcome.storageFailed,
      );
    }

    LicenseAccess access;
    try {
      final deviceModel = await _license.getDeviceModel();
      access = await _withLicenses(installation, deviceId, (licenses) async {
        try {
          return await licenses.redeem(code, deviceName: deviceModel);
        } on Object catch (e) {
          // A reply lost after the server accepted the redeem must not be read
          // as failure: ask the server what this installation holds now.
          if (_isTransient(e)) {
            try {
              final held = await licenses.check();
              if (held.allows(AppCloudConfig.proFeature)) return held;
            } on Object {
              // fall through to the original error
            }
          }
          rethrow;
        }
      });
    } on CloudError catch (e) {
      if (e.status == 429) {
        return DetailedActivationResult(
          outcome: ActivationOutcome.tooManyAttempts,
          referenceId: e.code,
        );
      }
      if (e.retryable || e.status == 0) {
        return DetailedActivationResult(
          outcome: ActivationOutcome.serverUnreachable,
          referenceId: e.code,
        );
      }
      return DetailedActivationResult(
        outcome: outcomeForApiCode(e.code),
        referenceId: e.code,
      );
    } on Object {
      // Network, timeout, malformed answer: nothing is confirmed, store nothing.
      return const DetailedActivationResult(
        outcome: ActivationOutcome.serverUnreachable,
      );
    }

    if (!access.allows(AppCloudConfig.proFeature)) {
      return const DetailedActivationResult(outcome: ActivationOutcome.invalid);
    }

    final expiresAt = proExpiry(access);
    final licenseType = expiresAt == null
        ? LicenseKeyClaims.perpetualType
        : timedType;
    final stored = await _license.storeLicense(
      licenseKey: maskedLabel(code),
      expiresAt: expiresAt,
      isActive: true,
      licenseType: licenseType,
    );
    if (!stored) {
      return const DetailedActivationResult(
        outcome: ActivationOutcome.storageFailed,
      );
    }
    await LicenseNotificationService.instance.onLicenseActivated(
      expiresAt: expiresAt,
      licenseType: licenseType,
    );
    return const DetailedActivationResult(outcome: ActivationOutcome.success);
  }

  /// The only thing kept of a redeemed code: `lic_` and its last 4 characters.
  @visibleForTesting
  static String maskedLabel(String code) =>
      '$storedKeyPrefix••••${code.substring(code.length - 4)}';

  /// Latest end of the grants that include the Pro feature, or null when one
  /// of them never ends (or none could be read).
  @visibleForTesting
  static DateTime? proExpiry(LicenseAccess access) {
    int? latest;
    for (final grant in access.grants) {
      final features = grant['features'];
      if (features is! List || !features.contains(AppCloudConfig.proFeature)) {
        continue;
      }
      final expires = grant['expires'];
      if (expires is! num) return null;
      final seconds = expires.toInt();
      if (latest == null || seconds > latest) latest = seconds;
    }
    if (latest == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(latest * 1000, isUtc: true);
  }

  /// Maps a public API error code from `licenses/redeem` to an outcome. Codes
  /// the app does not know stay [ActivationOutcome.invalid]. Pure, so it is
  /// unit tested for every code in docs/LICENSE_FLOWS_NEW_SYSTEM.md.
  static ActivationOutcome outcomeForApiCode(String? code) => switch (code) {
    'seat_limit' ||
    'already_bound' ||
    'claimed' ||
    'stale' => ActivationOutcome.alreadyInUse,
    'hardware_mismatch' => ActivationOutcome.wrongDevice,
    'inactive_license' => ActivationOutcome.licenseEnded,
    'auth_required' ||
    'disabled' ||
    'installation_required' ||
    'fingerprint_required' => ActivationOutcome.needsSupport,
    _ => ActivationOutcome.invalid,
  };

  static bool _isTransient(Object e) =>
      e is TimeoutException ||
      e is SocketException ||
      e is http.ClientException ||
      e is FormatException ||
      e is TypeError ||
      (e is CloudError && (e.retryable || e.status == 0));

  static Future<T> _withLicenses<T>(
    String installation,
    String deviceId,
    Future<T> Function(CloudLicenses) body,
  ) async {
    final licenses = CloudClients.licenses(
      installationKey: installation,
      hardwareFingerprint: CloudLicenses.fingerprint(
        AppCloudConfig.activeProject,
        AppCloudConfig.activeEnvironment,
        deviceId,
      ),
    );
    if (licenses == null) throw const CloudError(0, 'not_configured');
    try {
      return await body(licenses);
    } finally {
      licenses.close();
    }
  }

  /// Asks the server what this installation currently holds.
  ///
  /// `valid`: Pro is granted. `rejected`: the server answered and Pro is not
  /// granted any more (revoked, seat released, expired). Anything that is not
  /// a clear answer, including every error answer, is `unreachable`, which
  /// never changes local state: a paying user is not locked out by an outage.
  static Future<LicenseVerifyDecision> verifyLicenseDecision({
    required String deviceId,
  }) async {
    if (!CloudClients.isConfigured) {
      return const LicenseVerifyDecision(LicenseVerifyOutcome.unreachable);
    }
    try {
      final installation = await _license.readInstallationKey();
      if (installation == null || deviceId.trim().isEmpty) {
        return const LicenseVerifyDecision(LicenseVerifyOutcome.unreachable);
      }
      final access = await _withLicenses(
        installation,
        deviceId,
        (licenses) => licenses.check(),
      );
      if (access.allows(AppCloudConfig.proFeature)) {
        return LicenseVerifyDecision(
          LicenseVerifyOutcome.valid,
          expiresAt: proExpiry(access),
        );
      }
      return const LicenseVerifyDecision(
        LicenseVerifyOutcome.rejected,
        reason: 'license_inactive',
      );
    } on Object {
      return const LicenseVerifyDecision(LicenseVerifyOutcome.unreachable);
    }
  }

  /// Claims the one-time free trial through [trialAuthority]. Null when there
  /// is no server-side trial (the current state, see [TrialAuthority]).
  static Future<TrialSnapshot?> claimTrial({
    required String deviceId,
    String? deviceModel,
  }) async {
    try {
      return await trialAuthority.claim(
        deviceId: deviceId,
        deviceModel: deviceModel,
      );
    } catch (_) {
      return null;
    }
  }
}


/// Server-enforced trial through Elmahdi Cloud (`CloudLicenses.startTrial`).
///
/// The server keeps the clock and allows one trial per installation key, per
/// hardware fingerprint and per account, so a reinstall gets the same trial
/// back. Returns null (the local rules apply) when the app has no cloud key,
/// the device is offline, the owner has not enabled trials for this app, or
/// the licence already replaced the trial.
class CloudTrialAuthority implements TrialAuthority {
  const CloudTrialAuthority();

  @override
  Future<TrialSnapshot?> claim({
    required String deviceId,
    String? deviceModel,
  }) async {
    if (!CloudClients.isConfigured) return null;
    final installation =
        await ActivationService._license.getOrCreateInstallationKey();
    if (installation == null) return null;
    final trial = await ActivationService._withLicenses(
      installation,
      deviceId,
      (licenses) => licenses.startTrial(),
    );
    return snapshotOf(trial);
  }

  /// Maps the server answer. `disabled` and `converted` leave the decision
  /// to the local rules and the licence.
  @visibleForTesting
  static TrialSnapshot? snapshotOf(CloudTrial trial) {
    if (trial.state != 'active' && trial.state != 'expired') return null;
    final expired = trial.state == 'expired';
    return TrialSnapshot(
      success: true,
      eligible: trial.created,
      status: trial.state,
      daysRemaining: expired ? 0 : (trial.remainingSeconds / 86400).ceil(),
      startedAt: trial.started,
      expiresAt: trial.expires,
    );
  }
}
