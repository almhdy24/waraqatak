import 'dart:convert';
import 'dart:io';

import 'package:elmahdi_cloud/elmahdi_cloud.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:warqatek/models/entitlement.dart';
import 'package:warqatek/core/constants/cloud_config.dart';
import 'package:warqatek/services/activation_service.dart';
import 'package:warqatek/services/cloud/cloud_clients.dart';
import 'package:warqatek/services/license_service.dart';

import 'test_keys.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeLicenseStorage storage;
  late DateTime now;
  late LicenseService service;

  final publicKey = 'ecp_${'a' * 64}';
  final installation = 'b' * 64;
  const deviceId = 'test-lic-uuid';
  late List<http.Request> requests;

  setUp(() {
    storage = FakeLicenseStorage();
    now = DateTime.utc(2026, 10, 25, 12, 0, 0);
    service = LicenseService.forTesting(storage: storage, clock: () => now);
    ActivationService.debugOverrideLicenseService(service);
    requests = [];
  });

  tearDown(() {
    ActivationService.debugReset();
    CloudClients.debugReset();
  });

  /// Serves [handler] as the licence API through a fake HTTP client.
  void serve(http.Response Function(http.Request) handler) {
    CloudClients.debugUse(
      publicKey: publicKey,
      client: MockClient((request) async {
        requests.add(request);
        return handler(request);
      }),
    );
  }

  http.Response access(List<Map<String, dynamic>> grants) {
    final features = {for (final g in grants) ...(g['features'] as List)};
    return http.Response(
      jsonEncode({
        'ok': true,
        'active': grants.isNotEmpty,
        'features': features.toList(),
        'grants': grants,
        'server_time': now.millisecondsSinceEpoch ~/ 1000,
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
  }

  Map<String, dynamic> grant({int? expires}) => {
    'id': 'g1',
    'mode': 'device',
    'features': ['pro'],
    'expires': expires,
  };

  void storeCloudLicense({String? expiry, String type = 'perpetual'}) {
    storage.data['wq_device_id'] = deviceId;
    storage.data['wq_cloud_installation'] = installation;
    storage.data['wq_license_key'] = 'lic_••••abcd';
    storage.data['wq_license_type'] = type;
    storage.data['wq_license_status'] = 'active';
    if (expiry != null) storage.data['wq_license_expiry'] = expiry;
  }

  group('Server-authoritative Trial Enforcement', () {
    test('Server-reported active trial governs entitlement', () async {
      storage.data['wq_device_id'] = 'test-device-uuid';
      storage.data['wq_trial_server_status'] = 'active';
      storage.data['wq_trial_server_expiry'] =
          DateTime.utc(2026, 11, 8, 12, 0, 0).toIso8601String();

      final s = await service.checkEntitlement(force: true);
      expect(s.status, EntitlementStatus.trialActive);
      expect(s.trialDaysRemaining, 14);
    });

    test('Server-reported expired trial immediately blocks Pro access', () async {
      storage.data['wq_device_id'] = 'test-device-uuid';
      storage.data['wq_trial_server_status'] = 'expired';
      storage.data['wq_trial_server_expiry'] =
          DateTime.utc(2026, 10, 20, 12, 0, 0).toIso8601String();

      final s = await service.checkEntitlement(force: true);
      expect(s.status, EntitlementStatus.trialExpired);
    });

    test('Server expiry in past automatically transitions status to trialExpired',
        () async {
      storage.data['wq_device_id'] = 'test-device-uuid';
      storage.data['wq_trial_server_status'] = 'active';
      // Server expiry was yesterday
      storage.data['wq_trial_server_expiry'] =
          DateTime.utc(2026, 10, 24, 12, 0, 0).toIso8601String();

      final s = await service.checkEntitlement(force: true);
      expect(s.status, EntitlementStatus.trialExpired);
      expect(storage.data['wq_trial_server_status'], 'expired');
    });

    test('syncTrialWithServer records the snapshot of a trial authority',
        () async {
      storage.data['wq_device_id'] = 'test-claim-uuid';
      ActivationService.trialAuthority = _FakeTrialAuthority(
        TrialSnapshot(
          success: true,
          eligible: true,
          status: 'active',
          daysRemaining: 14,
          startedAt: DateTime.utc(2026, 10, 25, 12),
          expiresAt: DateTime.utc(2026, 11, 8, 12),
        ),
      );

      await service.syncTrialWithServer(force: true);

      expect(storage.data['wq_trial_server_status'], 'active');
      expect(storage.data['wq_trial_server_expiry'], '2026-11-08T12:00:00.000Z');
      expect(storage.data['wq_trial_server_start'], '2026-10-25T12:00:00.000Z');

      final s = await service.checkEntitlement(force: true);
      expect(s.status, EntitlementStatus.trialActive);
    });

    test('without a trial authority the local 14-day trial still applies',
        () async {
      storage.data['wq_device_id'] = 'test-claim-uuid';
      await service.syncTrialWithServer(force: true);
      expect(storage.data.containsKey('wq_trial_server_status'), isFalse);
      final s = await service.checkEntitlement(force: true);
      expect(s.status, EntitlementStatus.trialActive);
    });
  });

  group('Online licence verification with Elmahdi Cloud', () {
    test('sends the public key, installation key and hardware fingerprint',
        () async {
      storeCloudLicense();
      serve((_) => access([grant()]));

      await service.verifyLicenseOnline();

      final r = requests.single;
      expect(r.method, 'POST');
      expect(
        r.url.toString(),
        'https://api.almhdy24.com/api/v1/projects/waraqatak/envs/prod/apps/waraqatak/licenses/check',
      );
      expect(r.headers['X-Project-Key'], publicKey);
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
      expect(storage.data['wq_license_status'], 'active');
    });

    test('a check without Pro marks the licence revoked', () async {
      storeCloudLicense();
      serve((_) => access([]));

      await service.verifyLicenseOnline();

      expect(storage.data['wq_license_status'], 'revoked');
      final s = await service.checkEntitlement(force: true);
      expect(s.status, EntitlementStatus.licenseRevoked);
    });

    test('a check without Pro after the stored end date marks it expired',
        () async {
      storeCloudLicense(
        expiry: DateTime.utc(2026, 10, 1).toIso8601String(),
        type: 'timed',
      );
      serve((_) => access([]));

      await service.verifyLicenseOnline();

      expect(storage.data['wq_license_status'], 'expired');
    });

    test('a renewed grant moves the stored end date', () async {
      storeCloudLicense(
        expiry: DateTime.utc(2026, 11, 1).toIso8601String(),
        type: 'timed',
      );
      final newEnd = DateTime.utc(2027, 1, 1);
      serve((_) => access([grant(expires: newEnd.millisecondsSinceEpoch ~/ 1000)]));

      await service.verifyLicenseOnline();

      expect(storage.data['wq_license_status'], 'active');
      expect(storage.data['wq_license_expiry'], newEnd.toIso8601String());
      expect(storage.data['wq_license_type'], 'timed');
    });

    test('a grant that never ends clears the end date', () async {
      storeCloudLicense(
        expiry: DateTime.utc(2026, 11, 1).toIso8601String(),
        type: 'timed',
      );
      serve((_) => access([grant()]));

      await service.verifyLicenseOnline();

      expect(storage.data['wq_license_expiry'], '');
      expect(storage.data['wq_license_type'], 'perpetual');
      final s = await service.checkEntitlement(force: true);
      expect(s.status, EntitlementStatus.licensed);
    });

    test('network failure preserves the licence', () async {
      storeCloudLicense();
      CloudClients.debugUse(
        publicKey: publicKey,
        client: MockClient((_) async => throw const SocketException('offline')),
      );

      await service.verifyLicenseOnline();

      expect(storage.data['wq_license_status'], 'active');
    });

    test('server errors and rate limits preserve the licence', () async {
      storeCloudLicense();
      for (final status in [401, 403, 429, 500, 503]) {
        serve((_) => http.Response(
              jsonEncode({'ok': false, 'code': 'unavailable'}),
              status,
              headers: {'content-type': 'application/json'},
            ));
        await service.verifyLicenseOnline();
        expect(storage.data['wq_license_status'], 'active', reason: '$status');
      }
    });

    test('a garbled answer preserves the licence', () async {
      storeCloudLicense();
      serve((_) => http.Response('<html>captive portal</html>', 200));
      await service.verifyLicenseOnline();
      expect(storage.data['wq_license_status'], 'active');
    });

    test('a licence from the retired server is never checked or revoked',
        () async {
      storage.data['wq_device_id'] = deviceId;
      storage.data['wq_cloud_installation'] = installation;
      storage.data['wq_license_key'] = 'ABCD-EFGH-JKM5';
      storage.data['wq_license_type'] = 'perpetual';
      storage.data['wq_license_status'] = 'active';
      serve((_) => access([]));

      await service.verifyLicenseOnline();

      expect(requests, isEmpty);
      expect(storage.data['wq_license_status'], 'active');
      final s = await service.checkEntitlement(force: true);
      expect(s.status, EntitlementStatus.licensed);
    });

    test('without an installation key nothing is sent', () async {
      storeCloudLicense();
      storage.data.remove('wq_cloud_installation');
      serve((_) => access([grant()]));

      await service.verifyLicenseOnline();

      expect(requests, isEmpty);
      expect(storage.data['wq_license_status'], 'active');
    });

    test('without a public key in the build nothing is sent', () async {
      storeCloudLicense();
      CloudClients.debugUse(publicKey: AppCloudConfig.placeholderKey);
      await service.verifyLicenseOnline();
      expect(requests, isEmpty);
      expect(storage.data['wq_license_status'], 'active');
    });
  });

  group('Device Model Information Metadata', () {
    test('getDeviceModel returns cached or fallback model without crashing',
        () async {
      storage.data['wq_device_model_cache'] = 'Samsung Galaxy A16';
      final model = await service.getDeviceModel();
      expect(model, 'Samsung Galaxy A16');
    });
  });
}

class _FakeTrialAuthority implements TrialAuthority {
  _FakeTrialAuthority(this.snapshot);
  final TrialSnapshot snapshot;

  @override
  Future<TrialSnapshot?> claim({
    required String deviceId,
    String? deviceModel,
  }) async => snapshot;
}
