import 'dart:io';

import '../constants/cloud_config.dart';

/// Configuration constants and injection points for Elmahdi Cloud telemetry.
class AnalyticsConfig {
  AnalyticsConfig._();

  /// Public Elmahdi Cloud key from the build (`--dart-define=ELMAHDI_PUBLIC_KEY`).
  /// Empty when no valid key was compiled in, which keeps telemetry off.
  static String get defaultProjectKey =>
      AppCloudConfig.isConfigured ? AppCloudConfig.publicKey : '';

  /// Maximum number of offline events retained on disk (FIFO eviction).
  static const int defaultMaxQueueSize = 500;

  static String? _injectedKey;

  /// Returns the active project key.
  ///
  /// If an explicit key was injected via [injectKey], it is returned.
  /// Otherwise, when running inside unit tests (`FLUTTER_TEST` environment variable),
  /// returns `''` (empty string) so analytics stays disabled in unit tests by default.
  /// In normal runtime environments, returns [defaultProjectKey].
  static String get projectKey {
    if (_injectedKey != null) {
      return _injectedKey!;
    }
    try {
      if (Platform.environment.containsKey('FLUTTER_TEST')) {
        return '';
      }
    } catch (_) {}
    return defaultProjectKey;
  }

  /// Injects a custom key (or empty string `''` to disable telemetry in tests).
  static void injectKey(String? key) {
    _injectedKey = key;
  }

  /// Resets any injected test key back to null.
  static void reset() {
    _injectedKey = null;
  }
}
