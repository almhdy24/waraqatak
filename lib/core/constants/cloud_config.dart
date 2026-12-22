import 'package:flutter/foundation.dart' show visibleForTesting;

/// Plain values of the bundled config file (no SDK types in core).
class CloudFileValues {
  final String project, environment, app, publicKey;
  final Uri? origin;

  /// True when the bundled key holds `sync.use` (relay sync allowed).
  final bool syncScope;
  const CloudFileValues({
    required this.project,
    required this.environment,
    required this.app,
    required this.publicKey,
    this.origin,
    this.syncScope = false,
  });
}

/// Elmahdi Cloud connection settings for Waraqatak.
///
/// The public key is a client key (`ecp_` + 64 hex characters). It is NOT a
/// server secret, but it is still supplied at build time and never committed:
///
///     flutter build apk --dart-define=ELMAHDI_PUBLIC_KEY=ecp_...
///
/// Without it the app runs fully offline: no licence redeem or check, no
/// remote config, no notices, no events and no crash reports are sent.
class AppCloudConfig {
  AppCloudConfig._();

  /// Placeholder returned when no key was supplied at build time. It is
  /// deliberately not a valid key, so the SDK is never constructed with it.
  static const String placeholderKey = 'ecp_SET_AT_BUILD_TIME_WITH_DART_DEFINE';

  /// Build-time override: `--dart-define=ELMAHDI_PUBLIC_KEY=ecp_...`.
  static const String _definedKey = String.fromEnvironment(
    'ELMAHDI_PUBLIC_KEY',
    defaultValue: placeholderKey,
  );

  /// Values read from `assets/elmahdi-services.json` by
  /// `services/cloud/config_file.dart`, or null when the file is missing, still
  /// the placeholder or invalid.
  static CloudFileValues? _file;

  static CloudFileValues? get file => _file;

  /// Called by the config file loader; null clears it.
  static void applyFile(CloudFileValues? values) => _file = values;

  /// Tests only: set or clear the file values.
  @visibleForTesting
  static void debugUseFile(CloudFileValues? values) => _file = values;

  /// The key in use: the build-time define wins when it is a valid key,
  /// otherwise the key from the config file, otherwise the placeholder.
  static String get publicKey {
    if (isValidKey(_definedKey)) return _definedKey;
    final fromFile = _file?.publicKey;
    if (fromFile != null && isValidKey(fromFile)) return fromFile;
    return placeholderKey;
  }

  /// Identity in use. The file wins when present; otherwise the constants.
  static String get activeProject => _file?.project ?? project;
  static String get activeEnvironment => _file?.environment ?? environment;
  static String get activeApp => _file?.app ?? appId;

  /// API origin from the file, or null for the SDK default.
  static Uri? get activeOrigin => _file?.origin;

  /// Cloud project, environment and app slugs (Console: Waraqatak / prod).
  static const String project = 'waraqatak';
  static const String environment = 'prod';
  static const String appId = 'waraqatak';

  /// Host the SDK talks to. The SDK fixes it; it is listed here only so the
  /// play-compliance and privacy docs have one place to point at.
  static const String apiBaseUrl = 'https://api.almhdy24.com';

  /// Licence feature that unlocks Pro. The owner picks the same feature name
  /// when issuing a licence in the console.
  static const String proFeature = 'pro';

  static final RegExp _keyShape = RegExp(r'^ecp_[a-f0-9]{64}$');

  /// True when [key] has the shape the SDK accepts.
  static bool isValidKey(String key) => _keyShape.hasMatch(key);

  /// True when a usable public key was compiled in.
  static bool get isConfigured => isValidKey(publicKey);
}
