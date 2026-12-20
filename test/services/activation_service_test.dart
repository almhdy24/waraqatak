import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:elmahdi_cloud/elmahdi_cloud.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:warqatek/core/constants/cloud_config.dart';
import 'package:warqatek/services/activation_service.dart';
import 'package:warqatek/services/cloud/cloud_clients.dart';
import 'package:warqatek/services/license_service.dart';

import 'test_keys.dart';

/// Activation through the Elmahdi Cloud SDK with a fake HTTP client (no
/// network). The fake asserts the on-the-wire contract: URL, headers, body.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final publicKey = 'ecp_${'c' * 64}';
  final code = 'lic_${'0123456789abcdef' * 3}';
  const deviceId = '00000000-0000-4000-8000-000000000000';

  late FakeLicenseStorage storage;
  late LicenseService service;
  late List<http.Request> requests;
  late List<Map<String, String>> storageAtRequest;

  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  http.Response access({int? expires, List<String> features = const ['pro']}) =>
      json({
        'ok': true,
        'active': features.isNotEmpty,
        'features': features,
        'grants': features.isEmpty
            ? []
            : [
                {
                  'id': 'g1',
                  'mode': 'device',
                  'features': features,
                  'expires': expires,
                },
              ],
        'server_time': 1800000000,
      });

  void serve(FutureOr<http.Response> Function(http.Request) handler) {
    CloudClients.debugUse(
      publicKey: publicKey,
      client: MockClient((request) async {
        requests.add(request);
        storageAtRequest.add(Map.of(storage.data));
        return handler(request);
      }),
    );
  }

  setUp(() {
    storage = FakeLicenseStorage();
    service = LicenseService.forTesting(
      storage: storage,
      clock: () => DateTime.utc(2026, 10, 25, 12),
    );
    ActivationService.debugOverrideLicenseService(service);
    requests = [];
    storageAtRequest = [];
  });

  tearDown(() {
    ActivationService.debugReset();
    CloudClients.debugReset();
  });

  group('wire contract', () {
    test('redeem posts the code with public key, installation key and fingerprint',
        () async {
      serve((r) => access());

      final result = await ActivationService.activateDetailed(code, deviceId);

      expect(result.outcome, ActivationOutcome.success);
      final r = requests.single;
      expect(r.method, 'POST');
      expect(
        r.url.toString(),
        'https://api.almhdy24.com/api/v1/projects/waraqatak/envs/prod/apps/waraqatak/licenses/redeem',
      );
      expect(r.headers['Content-Type'], startsWith('application/json'));
      expect(r.headers['X-Project-Key'], publicKey);
      final installation = storage.data['wq_cloud_installation']!;
      expect(installation, matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(r.headers['X-Installation-Key'], installation);
      expect(
        r.headers['X-Hardware-Fingerprint'],
        CloudLicenses.fingerprint(
          AppCloudConfig.project,
          AppCloudConfig.environment,
          deviceId,
        ),
      );
      expect(r.headers.containsKey('Authorization'), isFalse);
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      expect(body['code'], code);
      expect(body['name'], isNotEmpty);
    });

    test('the installation key is persisted BEFORE the request and reused',
        () async {
      serve((r) => access());

      await ActivationService.activateDetailed(code, deviceId);
      expect(storageAtRequest.single['wq_cloud_installation'], isNotNull);
      final first = storage.data['wq_cloud_installation'];

      await ActivationService.activateDetailed(code, deviceId);
      expect(storage.data['wq_cloud_installation'], first);
      expect(requests.last.headers['X-Installation-Key'], first);
    });

    test('two simultaneous activations create one installation key', () async {
      serve((r) => access());
      await Future.wait([
        ActivationService.activateDetailed(code, deviceId),
        ActivationService.activateDetailed(code, deviceId),
      ]);
      expect(
        requests.map((r) => r.headers['X-Installation-Key']).toSet().length,
        1,
      );
    });

    test('upper case pasted by a keyboard is lowered before sending', () async {
      serve((r) => access());
      await ActivationService.activateDetailed(
        '  ${code.toUpperCase()}\n',
        deviceId,
      );
      expect((jsonDecode(requests.single.body) as Map)['code'], code);
    });
  });

  group('success', () {
    test('a grant without end stores a perpetual licence and not the code',
        () async {
      serve((r) => access());

      final outcome = await ActivationService.activate(code, deviceId);

      expect(outcome, ActivationOutcome.success);
      expect(storage.data['wq_license_status'], 'active');
      expect(storage.data['wq_license_type'], 'perpetual');
      expect(storage.data['wq_license_expiry'], '');
      expect(storage.data['wq_license_key'], startsWith('lic_'));
      expect(storage.data['wq_license_key'], isNot(contains(code)));
      expect(storage.data.values.any((v) => v.contains(code)), isFalse);
      expect(
        ActivationService.isCloudStoredKey(storage.data['wq_license_key']!),
        isTrue,
      );
    });

    test('a timed grant stores its end date and a timed type', () async {
      final end = DateTime.utc(2027, 3, 1);
      serve((r) => access(expires: end.millisecondsSinceEpoch ~/ 1000));

      await ActivationService.activate(code, deviceId);

      expect(storage.data['wq_license_type'], 'timed');
      expect(storage.data['wq_license_expiry'], end.toIso8601String());
    });

    test('a lost reply after the server accepted the redeem is recovered by check',
        () async {
      var calls = 0;
      serve((r) {
        calls++;
        if (r.url.path.endsWith('/redeem')) throw const SocketException('lost');
        return access();
      });

      final outcome = await ActivationService.activate(code, deviceId);

      expect(calls, 2);
      expect(requests.last.url.path, endsWith('/licenses/check'));
      expect(outcome, ActivationOutcome.success);
      expect(storage.data['wq_license_status'], 'active');
    });
  });

  group('failures store nothing', () {
    void expectNothingStored() {
      expect(storage.data.containsKey('wq_license_key'), isFalse);
      expect(storage.data.containsKey('wq_license_status'), isFalse);
    }

    final badFormats = {
      'empty': '',
      'retired short key': 'ABCD-EFGH-JKM5',
      'retired signed long key': legacyLifetimeKey(),
      'too short': 'lic_abcd',
      'not hex': 'lic_${'z' * 48}',
      'too long': '${code}0',
    };
    badFormats.forEach((name, value) {
      test('$name is rejected locally without a request', () async {
        serve((r) => access());
        final result = await ActivationService.activateDetailed(value, deviceId);
        expect(result.outcome, ActivationOutcome.invalid);
        expect(requests, isEmpty);
        expect(storage.data.containsKey('wq_cloud_installation'), isFalse);
        expectNothingStored();
      });
    });

    final byStatus = <int, ActivationOutcome>{
      400: ActivationOutcome.invalid,
      401: ActivationOutcome.invalid,
      403: ActivationOutcome.invalid,
      404: ActivationOutcome.invalid,
      409: ActivationOutcome.invalid,
      429: ActivationOutcome.tooManyAttempts,
      500: ActivationOutcome.serverUnreachable,
      503: ActivationOutcome.serverUnreachable,
    };
    byStatus.forEach((status, expected) {
      test('HTTP $status maps to $expected', () async {
        serve((r) => json({
              'ok': false,
              'code': 'invalid_invite',
              'message_key': 'invalid_invite',
            }, status));
        final result = await ActivationService.activateDetailed(code, deviceId);
        expect(result.outcome, expected);
        expect(result.referenceId, 'invalid_invite');
        expectNothingStored();
      });
    });

    test('a network error is serverUnreachable, never invalid', () async {
      serve((r) => throw const SocketException('offline'));
      final outcome = await ActivationService.activate(code, deviceId);
      expect(outcome, ActivationOutcome.serverUnreachable);
      expectNothingStored();
    });

    test('a 200 that is not the API envelope is serverUnreachable', () async {
      serve((r) => http.Response('<html>captive portal</html>', 200));
      final outcome = await ActivationService.activate(code, deviceId);
      expect(outcome, ActivationOutcome.serverUnreachable);
      expectNothingStored();
    });

    test('a grant without the Pro feature is invalid', () async {
      serve((r) => access(features: ['other']));
      final outcome = await ActivationService.activate(code, deviceId);
      expect(outcome, ActivationOutcome.invalid);
      expectNothingStored();
    });

    test('an empty grant list is invalid', () async {
      serve((r) => access(features: const []));
      final outcome = await ActivationService.activate(code, deviceId);
      expect(outcome, ActivationOutcome.invalid);
      expectNothingStored();
    });

    test('no public key in the build means no request and serverUnreachable',
        () async {
      CloudClients.debugUse(publicKey: AppCloudConfig.placeholderKey);
      final outcome = await ActivationService.activate(code, deviceId);
      expect(outcome, ActivationOutcome.serverUnreachable);
      expect(requests, isEmpty);
      expect(storage.data.containsKey('wq_cloud_installation'), isFalse);
    });

    test('an empty device id is deviceUnavailable', () async {
      serve((r) => access());
      final outcome = await ActivationService.activate(code, '');
      expect(outcome, ActivationOutcome.deviceUnavailable);
      expect(requests, isEmpty);
    });

    test('an installation key that cannot be stored blocks the redeem',
        () async {
      final failing = _FailingStorage('wq_cloud_installation');
      ActivationService.debugOverrideLicenseService(
        LicenseService.forTesting(storage: failing, clock: DateTime.now),
      );
      serve((r) => access());
      final outcome = await ActivationService.activate(code, deviceId);
      expect(outcome, ActivationOutcome.storageFailed);
      expect(requests, isEmpty);
    });

    test('a licence that cannot be stored is storageFailed', () async {
      final failing = _FailingStorage('wq_license_key');
      ActivationService.debugOverrideLicenseService(
        LicenseService.forTesting(storage: failing, clock: DateTime.now),
      );
      serve((r) => access());
      final outcome = await ActivationService.activate(code, deviceId);
      expect(outcome, ActivationOutcome.storageFailed);
      expect(failing.data.containsKey('wq_license_key'), isFalse);
    });
  });

  group('helpers', () {
    test('normalizeKey strips whitespace and zero-width characters', () {
      expect(
        ActivationService.normalizeKey('​ lic_ab\ncd‍‌⁠﻿ '),
        'lic_abcd',
      );
    });

    test('isCodeFormat accepts only lic_ plus 48 hex characters', () {
      expect(ActivationService.isCodeFormat(code), isTrue);
      expect(ActivationService.isCodeFormat(code.toUpperCase()), isTrue);
      expect(ActivationService.isCodeFormat('ABCD-EFGH-JKM5'), isFalse);
      expect(ActivationService.isCodeFormat(''), isFalse);
    });

    test('keyCharacter allows only the characters of a code', () {
      for (final c in code.split('')) {
        expect(ActivationService.keyCharacter.hasMatch(c), isTrue);
      }
      expect(ActivationService.keyCharacter.hasMatch('-'), isFalse);
      expect(ActivationService.keyCharacter.hasMatch(' '), isFalse);
    });

    test('maskedLabel keeps only the prefix and the last four characters', () {
      final label = ActivationService.maskedLabel(code);
      expect(label, 'lic_••••cdef');
      expect(label.contains(code.substring(4, 20)), isFalse);
    });

    test('proExpiry is the latest end, and null when any Pro grant never ends',
        () async {
      serve((r) => json({
            'ok': true,
            'active': true,
            'features': ['pro'],
            'grants': [
              {'features': ['pro'], 'expires': 1800000000},
              {'features': ['pro'], 'expires': 1900000000},
              {'features': ['other'], 'expires': null},
            ],
            'server_time': 1,
          }));
      await ActivationService.activate(code, deviceId);
      expect(
        storage.data['wq_license_expiry'],
        DateTime.fromMillisecondsSinceEpoch(1900000000 * 1000, isUtc: true)
            .toIso8601String(),
      );
    });

    test('deactivate cannot release the seat from the app and says so', () async {
      expect(await ActivationService.deactivate('x', deviceId), isFalse);
    });

    test('without a cloud key the trial falls back to the local rules', () async {
      CloudClients.debugUse(publicKey: null);
      expect(
        await ActivationService.claimTrial(deviceId: deviceId),
        isNull,
      );
    });

    test('the server trial is claimed once and mapped to a snapshot', () async {
      serve((request) {
        expect(request.url.path, endsWith('/licenses/trial/start'));
        expect(request.headers['x-installation-key'], isNotEmpty);
        return http.Response(
          jsonEncode({
            'ok': true,
            'state': 'active',
            'started': 1800000000,
            'expires': 1800000000 + 14 * 86400,
            'features': ['pro'],
            'remaining_seconds': 13 * 86400 + 100,
            'days': 14,
            'server_time': 1800000100,
            'created': true,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final snapshot = await ActivationService.claimTrial(deviceId: deviceId);
      expect(snapshot, isNotNull);
      expect(snapshot!.success, isTrue);
      expect(snapshot.eligible, isTrue);
      expect(snapshot.status, 'active');
      expect(snapshot.daysRemaining, 14);
      expect(requests, hasLength(1));
    });

    test('a disabled, converted or failing trial leaves the local rules', () async {
      for (final state in ['disabled', 'converted']) {
        serve((request) => http.Response(
              jsonEncode({
                'ok': true,
                'state': state,
                'features': <String>[],
                'remaining_seconds': 0,
                'days': 0,
                'server_time': 1800000000,
              }),
              200,
              headers: {'content-type': 'application/json'},
            ));
        expect(await ActivationService.claimTrial(deviceId: deviceId), isNull);
      }
      // Trials switched off in the console answer 403 trial_disabled: the local rules apply, nothing is shown.
      serve((request) => http.Response('{"ok":false,"code":"trial_disabled"}', 403,
          headers: {'content-type': 'application/json'}));
      expect(await ActivationService.claimTrial(deviceId: deviceId), isNull);
      serve((request) => http.Response('{"ok":false,"code":"unavailable"}', 503,
          headers: {'content-type': 'application/json'}));
      expect(await ActivationService.claimTrial(deviceId: deviceId), isNull);
    });
  });
}

class _FailingStorage extends FakeLicenseStorage {
  _FailingStorage(this.failKey);
  final String failKey;

  @override
  Future<bool> write({required String key, required String value}) async {
    if (key == failKey) return false;
    return super.write(key: key, value: value);
  }
}
