import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:warqatek/core/constants/cloud_config.dart';
import 'package:warqatek/services/cloud/cloud_clients.dart';
import 'package:warqatek/services/cloud/config_file.dart';

final _goodKey = 'ecp_${'a1' * 32}';

String _file({String? key, String project = 'waraqatak'}) =>
    '''
{
  "version": 1,
  "kind": "elmahdi-cloud-app-config",
  "project": "$project",
  "environment": "prod",
  "app": "waraqatak",
  "platform": "android",
  "client_id": "com.elmahdi.waraqatak",
  "api_base": "https://api.almhdy24.com/api/v1/",
  "public_key": "${key ?? _goodKey}",
  "services": ["config", "licenses"],
  "scopes": ["config.read", "licenses.use"],
  "generated_at": "2026-12-20T00:00:00.000Z"
}
''';

void main() {
  tearDown(() {
    AppCloudConfig.debugUseFile(null);
    CloudClients.debugReset();
  });

  test('a valid file supplies the key, identity and origin', () async {
    await CloudConfigFile.load(loadAsset: (_) async => _file());
    expect(AppCloudConfig.file, isNotNull);
    expect(AppCloudConfig.publicKey, _goodKey);
    expect(AppCloudConfig.isConfigured, isTrue);
    expect(AppCloudConfig.activeApp, 'waraqatak');
    expect(AppCloudConfig.activeOrigin?.host, 'api.almhdy24.com');
    expect(CloudClients.isConfigured, isTrue);
    expect(CloudClients.app, isNotNull);
  });

  test('the shipped asset is a valid app file for this Android package', () async {
    final text = File('assets/elmahdi-services.json').readAsStringSync();
    await CloudConfigFile.load(loadAsset: (_) async => text);
    expect(AppCloudConfig.file, isNotNull);
    expect(AppCloudConfig.isConfigured, isTrue);
    expect(AppCloudConfig.activeApp, 'waraqatak');
    expect(text, contains('"client_id": "com.elmahdi.waraqatak"'));
    // Device sync over the relay needs the key's sync.use scope (8.2).
    expect(AppCloudConfig.file!.syncScope, isTrue);
  });

  test('the placeholder file never breaks startup and stays offline', () async {
    // The shipped file now holds the real key, so the placeholder shape is built here.
    final placeholder = _file(key: 'ecp_SET_AT_BUILD_TIME_REPLACE_WITH_THE_CONSOLE_FILE');
    await CloudConfigFile.load(loadAsset: (_) async => placeholder);
    expect(AppCloudConfig.file, isNull);
    expect(AppCloudConfig.publicKey, AppCloudConfig.placeholderKey);
    expect(AppCloudConfig.isConfigured, isFalse);
    expect(CloudClients.app, isNull);
    expect(CloudClients.licenses(installationKey: 'a' * 64), isNull);
  });

  test('missing, malformed and server-key files fall back without throwing',
      () async {
    for (final loader in <Future<String> Function(String)>[
      (_) async => throw Exception('asset not found'),
      (_) async => 'not json',
      (_) async => _file(key: 'ecs_${'b2' * 32}'),
      (_) async => _file(project: 'Bad Project'),
    ]) {
      await CloudConfigFile.load(loadAsset: loader);
      expect(AppCloudConfig.file, isNull);
      expect(AppCloudConfig.isConfigured, isFalse);
    }
  });

  test('a failed reload clears a previously loaded file', () async {
    await CloudConfigFile.load(loadAsset: (_) async => _file());
    await CloudConfigFile.load(loadAsset: (_) async => 'not json');
    expect(AppCloudConfig.isConfigured, isFalse);
  });

  test('the bundled asset is declared in pubspec.yaml', () {
    expect(File('pubspec.yaml').readAsStringSync(),
        contains('- assets/elmahdi-services.json'));
  });
}
