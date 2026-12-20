import '../localization/app_localizations.dart';
import '../localization/license_strings.dart';
import 'activation_service.dart';

/// What the user sees for one activation failure: a short message and a tip.
class LicenseMessage {
  final String message;
  final String tip;

  /// True when the user cannot fix it and the text sends them to support.
  final bool needsSupport;

  const LicenseMessage(this.message, this.tip, {this.needsSupport = false});
}

/// The only place where an activation outcome becomes user-facing text. No
/// exception text, server text or API code is ever shown through this.
class LicenseMessages {
  LicenseMessages._();

  static LicenseMessage forOutcome(
    ActivationOutcome outcome,
    AppLocalizations l10n,
  ) => switch (outcome) {
    ActivationOutcome.success => const LicenseMessage('', ''),
    ActivationOutcome.invalid => LicenseMessage(
      l10n.activationInvalidKey,
      l10n.activationInvalidKeyTip,
      needsSupport: true,
    ),
    ActivationOutcome.alreadyInUse => LicenseMessage(
      l10n.activationAlreadyInUse,
      l10n.activationAlreadyInUseTip,
      needsSupport: true,
    ),
    ActivationOutcome.wrongDevice => LicenseMessage(
      l10n.activationWrongDevice,
      l10n.activationWrongDeviceTip,
      needsSupport: true,
    ),
    ActivationOutcome.licenseEnded => LicenseMessage(
      l10n.activationLicenseEnded,
      l10n.activationLicenseEndedTip,
      needsSupport: true,
    ),
    ActivationOutcome.needsSupport => LicenseMessage(
      l10n.activationNeedsSupport,
      l10n.activationNeedsSupportTip,
      needsSupport: true,
    ),
    ActivationOutcome.tooManyAttempts => LicenseMessage(
      l10n.activationTooMany,
      l10n.activationTooManyTip,
    ),
    ActivationOutcome.serverUnreachable => LicenseMessage(
      l10n.activationOffline,
      l10n.activationOfflineTip,
    ),
    ActivationOutcome.deviceUnavailable => LicenseMessage(
      l10n.activationDeviceUnavailable,
      l10n.activationDeviceUnavailableTip,
      needsSupport: true,
    ),
    ActivationOutcome.storageFailed => LicenseMessage(
      l10n.activationStorageFailed,
      l10n.activationStorageFailedTip,
      needsSupport: true,
    ),
  };

  /// For an exception the activation code did not expect.
  static LicenseMessage unexpected(AppLocalizations l10n) => LicenseMessage(
    l10n.activationUnexpected,
    l10n.activationUnexpectedTip,
    needsSupport: true,
  );

  /// Value sent to analytics. Must stay inside the analytics allow-list.
  static String analyticsReason(ActivationOutcome outcome) => switch (outcome) {
    ActivationOutcome.success => 'success',
    ActivationOutcome.serverUnreachable => 'network_error',
    ActivationOutcome.invalid => 'invalid_key',
    ActivationOutcome.tooManyAttempts ||
    ActivationOutcome.alreadyInUse ||
    ActivationOutcome.wrongDevice => 'device_limit',
    ActivationOutcome.licenseEnded => 'revoked',
    ActivationOutcome.deviceUnavailable ||
    ActivationOutcome.storageFailed ||
    ActivationOutcome.needsSupport => 'unknown',
  };
}
