import 'package:elmahdi_cloud/elmahdi_cloud.dart' as sdk;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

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

  /// Bundled app config file (docs/CLOUD-CONFIG.md in the cloud repo).
  static const String assetPath = 'assets/elmahdi-services.json';

  /// Placeholder returned when no key was supplied at build time. It is
  /// deliberately not a valid key, so the SDK is never constructed with it.
  static const String placeholderKey = 'ecp_SET_AT_BUILD_TIME_WITH_DART_DEFINE';

  /// Build-time override: `--dart-define=ELMAHDI_PUBLIC_KEY=ecp_...`.
  static const String _definedKey = String.fromEnvironment(
    'ELMAHDI_PUBLIC_KEY',
    defaultValue: placeholderKey,
  );

  /// The parsed `assets/elmahdi-services.json`, or null when it is missing,
  /// still the placeholder, or invalid. Never throws.
  static sdk.CloudConfig? _file;

  static sdk.CloudConfig? get file => _file;

  /// Reads the bundled config file once at startup. A missing, placeholder or
  /// invalid file leaves the app unconfigured; it never breaks startup.
  /// [loadAsset] is injectable for tests.
  static Future<void> load({Future<String> Function(String path)? loadAsset}) async {
    try {
      final text = await (loadAsset ?? rootBundle.loadString)(assetPath);
      _file = sdk.CloudConfig.fromJson(text);
    } catch (e) {
      _file = null;
      if (kDebugMode) {
        debugPrint('Cloud config file not used: ${e is sdk.CloudConfigError ? e.reason : e.runtimeType}');
      }
    }
  }

  /// Tests only: set or clear the parsed file.
  @visibleForTesting
  static void debugUseFile(sdk.CloudConfig? config) => _file = config;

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
