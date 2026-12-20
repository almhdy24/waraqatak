import 'dart:io';

import 'package:elmahdi_cloud/elmahdi_cloud.dart';
import 'package:elmahdi_cloud/elmahdi_cloud_app.dart';
import 'package:elmahdi_cloud/elmahdi_cloud_feedback.dart';
import 'package:elmahdi_cloud/elmahdi_cloud_push.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/constants/app_constants.dart';
import '../../core/constants/cloud_config.dart';

/// Single place that builds Elmahdi Cloud SDK clients for the app.
///
/// Services depend on this instead of constructing SDK objects, so tests can
/// inject an `http` mock client (no network) through [debugUse].
class CloudClients {
  CloudClients._();

  static CloudApp? _app;
  static http.Client? _testClient;
  static String? _testKey;

  /// Public key in use: a test key when injected, otherwise the build-time key.
  static String get _key => _testKey ?? AppCloudConfig.publicKey;

  /// True when calls to the cloud are possible at all.
  static bool get isConfigured => AppCloudConfig.isValidKey(_key);

  /// Shared app client (config ETag cache, notices, events, crash reports).
  /// Null when no public key was compiled in.
  static CloudApp? get app {
    if (!isConfigured) return null;
    return _app ??= CloudApp(
      project: AppCloudConfig.activeProject,
      environment: AppCloudConfig.activeEnvironment,
      app: AppCloudConfig.activeApp,
      publicKey: _key,
      platform: _platform,
      version: AppConstants.appVersion,
      origin: AppCloudConfig.activeOrigin,
      client: _testClient,
    );
  }

  static String get _platform {
    try {
      return Platform.operatingSystem;
    } catch (_) {
      return 'android';
    }
  }

  /// A licence client for one operation. The caller closes it with
  /// [CloudLicenses.close]. Null when no public key was compiled in.
  static CloudLicenses? licenses({
    required String installationKey,
    String? hardwareFingerprint,
  }) {
    if (!isConfigured) return null;
    return CloudLicenses(
      project: AppCloudConfig.activeProject,
      environment: AppCloudConfig.activeEnvironment,
      app: AppCloudConfig.activeApp,
      publicKey: _key,
      origin: AppCloudConfig.activeOrigin,
      installationKey: installationKey,
      hardwareFingerprint: hardwareFingerprint,
      client: _testClient == null ? null : _NonClosingClient(_testClient!),
    );
  }

  /// A push client. Null when no public key was compiled in.
  static CloudPush? push({required String installationKey}) {
    if (!isConfigured) return null;
    return CloudPush(
      project: AppCloudConfig.activeProject,
      environment: AppCloudConfig.activeEnvironment,
      app: AppCloudConfig.activeApp,
      publicKey: _key,
      installationKey: installationKey,
      origin: AppCloudConfig.activeOrigin,
      client: _testClient == null ? null : _NonClosingClient(_testClient!),
    );
  }

  /// A feedback client. Null when no public key was compiled in.
  static CloudFeedback? feedback({required String installationKey}) {
    if (!isConfigured) return null;
    return CloudFeedback(
      project: AppCloudConfig.activeProject,
      environment: AppCloudConfig.activeEnvironment,
      app: AppCloudConfig.activeApp,
      publicKey: _key,
      installationKey: installationKey,
      origin: AppCloudConfig.activeOrigin,
      client: _testClient == null ? null : _NonClosingClient(_testClient!),
    );
  }

  /// Tests only: use [client] for every SDK call and [publicKey] as the key.
  @visibleForTesting
  static void debugUse({http.Client? client, String? publicKey}) {
    _app = null;
    _testClient = client;
    _testKey = publicKey;
  }

  /// Tests only: forget injected clients.
  @visibleForTesting
  static void debugReset() => debugUse();
}

/// Lets a single test client serve several short-lived SDK clients: the SDK
/// closes its client after each licence call.
class _NonClosingClient extends http.BaseClient {
  _NonClosingClient(this._inner);
  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _inner.send(request);

  @override
  void close() {}
}
