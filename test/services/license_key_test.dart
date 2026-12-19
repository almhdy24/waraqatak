import 'package:flutter_test/flutter_test.dart';
import 'package:warqatek/services/license_key.dart';
import 'package:warqatek/services/license_service.dart';

import 'test_keys.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LicenseKeyClaims.tryParse', () {
    test('reads app_slug and expires_at', () {
      final c = LicenseKeyClaims.tryParse(
        makeKey({
          'license_id': 7,
          'app_slug': 'com.elmahdi.waraqatak',
          'license_type': 'monthly',
          'expires_at': '2026-11-01T10:00:00+02:00',
        }),
      )!;
      expect(c.appSlug, 'com.elmahdi.waraqatak');
      expect(c.expiresAt, DateTime.utc(2026, 11, 1, 8));
    });

    test('lifetime key has no expiry', () {
      final c = LicenseKeyClaims.tryParse(
        makeKey({
          'license_id': 7,
          'app_slug': 'com.elmahdi.waraqatak',
          'expires_at': null,
        }),
      )!;
      expect(c.expiresAt, isNull);
      expect(c.isExpiredAt(DateTime.now()), isFalse);
    });

    test('reads license_type and flags unusable claims', () {
      final monthly = LicenseKeyClaims.tryParse(
        makeKey({
          'app_slug': 'a',
          'license_type': ' Monthly ',
          'expires_at': '2026-11-01T10:00:00+02:00',
        }),
      )!;
      expect(monthly.licenseType, 'monthly');
      expect(monthly.malformed, isFalse);

      final badDate = LicenseKeyClaims.tryParse(
        makeKey({'app_slug': 'a', 'expires_at': 'soon'}),
      )!;
      expect(badDate.expiresAt, isNull);
      expect(badDate.malformed, isTrue);

      final badType = LicenseKeyClaims.tryParse(
        makeKey({'app_slug': 'a', 'license_type': 5}),
      )!;
      expect(badType.malformed, isTrue);

      final legacy = LicenseKeyClaims.tryParse(
        makeKey({'app_slug': 'a', 'expires_at': null}),
      )!;
      expect(legacy.licenseType, isNull);
      expect(legacy.malformed, isFalse);
    });

    test('non-signed formats return null', () {
      for (final k in ['ABCD-1234', '', '.', 'abc.', '.abc', 'not_json.sig']) {
        expect(LicenseKeyClaims.tryParse(k), isNull, reason: k);
      }
    });
  });

  group('LicenseService.uuidFromHash', () {
    test('formats a SHA-256 digest as a version-8 UUID', () {
      final id = LicenseService.uuidFromHash('ab' * 32)!;
      expect(
        id,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-8[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
      expect(LicenseService.uuidFromHash('ab' * 32), id);
    });

    test('rejects non-hex input', () {
      expect(LicenseService.uuidFromHash('xyz'), isNull);
    });
  });
}
