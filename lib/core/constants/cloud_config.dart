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

  static const String publicKey = String.fromEnvironment(
    'ELMAHDI_PUBLIC_KEY',
    defaultValue: placeholderKey,
  );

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
