import 'dart:async';
import 'dart:io';

import 'package:elmahdi_cloud/elmahdi_cloud.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../core/constants/app_constants.dart';
import '../license_service.dart';
import 'cloud_clients.dart';

/// Gives the current FCM token, or null when push is not set up. The app does
/// not depend on Firebase today, so nothing is registered until the owner
/// adds firebase_messaging and sets this (see docs/CLOUD-SDK-MIGRATION.md,
/// "Turning on push").
typedef PushTokenProvider = Future<String?> Function();

/// Registers this device's push token with Elmahdi Cloud. Inert by default:
/// without a [tokenProvider] every call returns false and sends nothing.
class PushService {
  PushService._();

  static PushTokenProvider? tokenProvider;

  /// Call on start and whenever the token refreshes. Returns true when the
  /// cloud accepted the token. Never throws and never blocks startup.
  static Future<bool> register({String locale = 'ar', @visibleForTesting String? installationKey}) async {
    final provider = tokenProvider;
    if (provider == null || !CloudClients.isConfigured) return false;
    try {
      final token = await provider();
      if (token == null || token.isEmpty) return false;
      final installation = installationKey ?? await LicenseService.instance.getOrCreateInstallationKey();
      if (installation == null) return false;
      final push = CloudClients.push(installationKey: installation);
      if (push == null) return false;
      try {
        await push.register(token, platform: _platform, appVersion: AppConstants.appVersion, locale: locale);
        return true;
      } finally {
        push.close();
      }
    } on CloudError {
      return false;
    } on SocketException {
      return false;
    } on TimeoutException {
      return false;
    } on ArgumentError {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Stops pushes to this installation (for example when the user turns them off).
  static Future<bool> disable({@visibleForTesting String? installationKey}) async {
    if (!CloudClients.isConfigured) return false;
    try {
      final installation = installationKey ?? await LicenseService.instance.getOrCreateInstallationKey();
      if (installation == null) return false;
      final push = CloudClients.push(installationKey: installation);
      if (push == null) return false;
      try {
        await push.unregister();
        return true;
      } finally {
        push.close();
      }
    } catch (_) {
      return false;
    }
  }

  static String get _platform {
    try {
      return Platform.isIOS ? 'ios' : 'android';
    } catch (_) {
      return 'android';
    }
  }

  @visibleForTesting
  static void debugReset() => tokenProvider = null;
}
