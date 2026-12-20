import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:warqatek/models/entitlement.dart';
import 'package:warqatek/services/cloud/cloud_clients.dart';
import 'package:warqatek/services/license_service.dart';

import 'test_keys.dart';

/// Licences activated through the retired licensing server are stored by the
/// old code under these exact storage keys. The Elmahdi Cloud release must read
/// them unchanged, keep them active until their own end date with no network,
/// and never revoke them through a cloud check. All values below are FAKE.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const kKey = 'wq_license_key';
  const kExpiry = 'wq_license_expiry';
  const kStatus = 'wq_license_status';
  const kType = 'wq_license_type';
  const kToken = 'wq_activation_token';

  // A short activation key as the retired server stored it (fake, not issued).
  const legacyShortKey = 'FAKE-0000-0000';
  final legacyExpiry = DateTime.utc(2027, 3, 1, 12);

  late FakeLicenseStorage storage;
  late DateTime now;
  late LicenseService service;
  late List<http.Request> requests;

  setUp(() {
    storage = FakeLicenseStorage();
    now = DateTime.utc(2026, 12, 21);
    service = LicenseService.forTesting(storage: storage, clock: () => now);
    requests = [];
    // Any cloud call during these tests is a failure of the "no server record" promise.
    CloudClients.debugUse(
      publicKey: 'ecp_${'c' * 64}',
      client: MockClient((request) async {
        requests.add(request);
        return http.Response('{"ok":false,"code":"unavailable"}', 503,
            headers: {'content-type': 'application/json'});
      }),
    );
  });

  tearDown(CloudClients.debugReset);

  void legacy({String key = legacyShortKey, String? expiry, String? type, String status = 'active'}) {
    storage.data[kKey] = key;
    storage.data[kStatus] = status;
    storage.data[kToken] = 'legacy-activation-token';
    if (expiry != null) storage.data[kExpiry] = expiry;
    if (type != null) storage.data[kType] = type;
  }

  test('a stored legacy licence is licensed until its own end date', () async {
    legacy(expiry: legacyExpiry.toIso8601String(), type: 'timed');
    final s = await service.checkEntitlement(force: true);
    expect(s.status, EntitlementStatus.licensed);
    expect(s.licenseExpiresAt, legacyExpiry);
  });

  test('it expires on its own date and is never reported as revoked', () async {
    legacy(expiry: legacyExpiry.toIso8601String(), type: 'timed');
    now = legacyExpiry.add(const Duration(seconds: 1));
    final s = await service.checkEntitlement(force: true);
    expect(s.status, EntitlementStatus.licenseExpired);
  });

  test('a lifetime legacy licence stays licensed with no end date', () async {
    legacy(type: 'lifetime');
    final s = await service.checkEntitlement(force: true);
    expect(s.status, EntitlementStatus.licensed);
    expect(s.licenseExpiresAt, isNull);
  });

  test('an install from before licence types were stored keeps working', () async {
    legacy();
    final s = await service.checkEntitlement(force: true);
    expect(s.status, EntitlementStatus.licensed);
  });

  test('an old signed key without a stored expiry falls back to the date inside the key', () async {
    final key = makeKey({
      'app_slug': 'waraqatak',
      'expires_at': legacyExpiry.toIso8601String(),
      'license_type': 'timed',
    });
    legacy(key: key);
    final s = await service.checkEntitlement(force: true);
    expect(s.status, EntitlementStatus.licensed);
    expect(s.licenseExpiresAt, legacyExpiry);
  });

  test('the online re-check skips a legacy licence: no request, nothing changes', () async {
    legacy(expiry: legacyExpiry.toIso8601String(), type: 'timed');
    final before = Map.of(storage.data);
    await service.verifyLicenseOnline();
    expect(requests, isEmpty);
    expect(storage.data, before);
    expect((await service.checkEntitlement(force: true)).status, EntitlementStatus.licensed);
  });

  test('creating the cloud installation key leaves the stored licence untouched', () async {
    legacy(expiry: legacyExpiry.toIso8601String(), type: 'timed');
    final before = Map.of(storage.data);
    final installation = await service.getOrCreateInstallationKey();
    expect(installation, isNotNull);
    expect(installation, matches(RegExp(r'^[a-f0-9]{64}$')));
    for (final entry in before.entries) {
      expect(storage.data[entry.key], entry.value, reason: entry.key);
    }
    expect((await service.checkEntitlement(force: true)).status, EntitlementStatus.licensed);
  });

  test('a legacy licence that the old app already marked expired or revoked stays that way', () async {
    legacy(expiry: legacyExpiry.toIso8601String(), type: 'timed', status: 'revoked');
    expect((await service.checkEntitlement(force: true)).status, EntitlementStatus.licenseRevoked);
    legacy(expiry: legacyExpiry.toIso8601String(), type: 'timed', status: 'expired');
    expect((await service.checkEntitlement(force: true)).status, EntitlementStatus.licenseExpired);
  });
}
