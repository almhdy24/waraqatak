import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:warqatek/services/cloud/cloud_clients.dart';
import 'package:warqatek/services/cloud/push_service.dart';

void main() {
  final installation = 'a' * 64;
  final publicKey = 'ecp_${'c' * 64}';
  final fcmToken = 'f' * 64;
  late List<http.Request> requests;

  void serve(http.Response Function(http.Request) handler) {
    CloudClients.debugUse(
      publicKey: publicKey,
      client: MockClient((request) async {
        requests.add(request);
        return handler(request);
      }),
    );
  }

  setUp(() => requests = []);
  tearDown(() {
    PushService.debugReset();
    CloudClients.debugReset();
  });

  test('without a token provider nothing is sent', () async {
    serve((r) => http.Response('{}', 200));
    expect(await PushService.register(installationKey: installation), isFalse);
    expect(requests, isEmpty);
  });

  test('a token from the provider is registered with the version and platform', () async {
    serve((r) => http.Response(jsonEncode({'ok': true, 'topics': <String>[], 'devices': 1}), 200,
        headers: {'content-type': 'application/json'}));
    PushService.tokenProvider = () async => fcmToken;
    expect(await PushService.register(installationKey: installation), isTrue);
    expect(requests.single.url.path, endsWith('/push/register'));
    expect(requests.single.body, contains(fcmToken));
  });

  test('a failing server or a missing token never throws', () async {
    serve((r) => http.Response('{"ok":false,"code":"unavailable"}', 503, headers: {'content-type': 'application/json'}));
    PushService.tokenProvider = () async => fcmToken;
    expect(await PushService.register(installationKey: installation), isFalse);
    PushService.tokenProvider = () async => null;
    expect(await PushService.register(installationKey: installation), isFalse);
    PushService.tokenProvider = () async => throw StateError('no firebase');
    expect(await PushService.register(installationKey: installation), isFalse);
  });
}
