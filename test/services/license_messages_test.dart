import 'package:flutter_test/flutter_test.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/localization/license_strings.dart';
import 'package:warqatek/services/activation_service.dart';
import 'package:warqatek/services/license_messages.dart';

// Every scenario of docs/LICENSE_FLOWS_NEW_SYSTEM.md, widget-free and without
// SQLite or native plugins.
void main() {
  final ar = AppLocalizations('ar');
  final en = AppLocalizations('en');

  group('API error code to outcome', () {
    const expected = <String, ActivationOutcome>{
      'invalid_invite': ActivationOutcome.invalid,
      'seat_limit': ActivationOutcome.alreadyInUse,
      'already_bound': ActivationOutcome.alreadyInUse,
      'claimed': ActivationOutcome.alreadyInUse,
      'stale': ActivationOutcome.alreadyInUse,
      'hardware_mismatch': ActivationOutcome.wrongDevice,
      'inactive_license': ActivationOutcome.licenseEnded,
      'auth_required': ActivationOutcome.needsSupport,
      'disabled': ActivationOutcome.needsSupport,
      'installation_required': ActivationOutcome.needsSupport,
      'fingerprint_required': ActivationOutcome.needsSupport,
    };
    expected.forEach((code, outcome) {
      test('$code is $outcome', () {
        expect(ActivationService.outcomeForApiCode(code), outcome);
      });
    });

    test('an unknown or missing code stays invalid, never a crash', () {
      expect(ActivationService.outcomeForApiCode('something_new'), ActivationOutcome.invalid);
      expect(ActivationService.outcomeForApiCode(null), ActivationOutcome.invalid);
      expect(ActivationService.outcomeForApiCode(''), ActivationOutcome.invalid);
    });
  });

  final failures = ActivationOutcome.values.where((o) => o != ActivationOutcome.success).toList();

  group('messages', () {
    for (final l10n in [ar, en]) {
      final lang = l10n.langCode;

      test('[$lang] every failure has its own message and tip', () {
        final messages = <String>{};
        final tips = <String>{};
        for (final o in failures) {
          final m = LicenseMessages.forOutcome(o, l10n);
          expect(m.message.trim(), isNotEmpty, reason: '$o message');
          expect(m.tip.trim(), isNotEmpty, reason: '$o tip');
          messages.add(m.message);
          tips.add(m.tip);
        }
        expect(messages.length, failures.length);
        expect(tips.length, failures.length);
        final unexpected = LicenseMessages.unexpected(l10n);
        expect(unexpected.message, isNotEmpty);
        expect(messages.contains(unexpected.message), isFalse);
      });

      test('[$lang] what the user cannot fix points to the About page', () {
        final marker = lang == 'ar' ? 'عن ورقتك' : 'About page';
        for (final o in failures) {
          final m = LicenseMessages.forOutcome(o, l10n);
          if (m.needsSupport) {
            expect('${m.message} ${m.tip}', contains(marker), reason: '$o');
          }
        }
        final u = LicenseMessages.unexpected(l10n);
        expect('${u.message} ${u.tip}', contains(marker));
      });

      test('[$lang] no raw error text, no purchase wording, Western digits only', () {
        final all = <String>[
          for (final o in failures) ...[
            LicenseMessages.forOutcome(o, l10n).message,
            LicenseMessages.forOutcome(o, l10n).tip,
          ],
          LicenseMessages.unexpected(l10n).message,
          LicenseMessages.unexpected(l10n).tip,
          l10n.activationKeyHint,
          l10n.activationKeyHelperText,
          l10n.licenseDeviceNoticeTitle,
          l10n.licenseDeviceNoticeBody,
          l10n.licenseDetailsSubtitle,
        ];
        final raw = RegExp(r'exception|error:|cloudError|socket|timeout|null|http|status \d|unknown error|something went wrong', caseSensitive: false);
        final money = RegExp(
          r'\bbuy\b|purchase|price|\bpay\b|payment|subscribe|subscription|checkout|website|whatsapp|شراء|اشتر|سعر|دفع|ادفع|اشتراك|الموقع|واتساب',
          caseSensitive: false,
        );
        final indic = RegExp('[٠-٩۰-۹]');
        for (final s in all) {
          expect(raw.hasMatch(s), isFalse, reason: 'raw/vague text in: $s');
          expect(money.hasMatch(s), isFalse, reason: 'purchase wording in: $s');
          expect(indic.hasMatch(s), isFalse, reason: 'Arabic-Indic digits in: $s');
        }
      });

      test('[$lang] the main message of each failure never tells the user to contact anyone', () {
        // The primary line states what happened; the tip carries the support pointer
        // (kept so the failure line stays neutral for Play review, see play_compliance_test).
        final contact = lang == 'ar' ? 'تواصل' : 'contact';
        for (final o in failures) {
          expect(LicenseMessages.forOutcome(o, l10n).message.toLowerCase().contains(contact), isFalse, reason: '$o');
        }
      });
    }

    test('no internet: says the step needs internet and that an active licence works offline', () {
      expect(en.activationOffline.toLowerCase(), allOf(contains('internet'), contains('offline')));
      expect(ar.activationOffline, allOf(contains('الإنترنت'), contains('بدون إنترنت')));
    });

    test('the key hint describes only the new key format', () {
      // The Arabic text may not hold Latin words (localization lint), so only
      // the English hint names the lic_ prefix.
      expect(en.activationKeyHint, contains('lic_'));
      for (final l10n in [ar, en]) {
        expect(l10n.activationKeyHint, isNot(contains('XXXX')));
        expect(l10n.activationKeyHint.toLowerCase(), isNot(contains('long')));
        expect(l10n.activationKeyHint, isNot(contains('طويل')));
      }
    });

    test('the details text says a new phone or reinstall needs a new key and has no transfer wording', () {
      expect(en.licenseDeviceNoticeBody.toLowerCase(), allOf(contains('new key'), contains('reinstall'), contains('fingerprint')));
      expect(en.licenseDeviceNoticeBody.toLowerCase(), isNot(contains('transfer')));
      expect(ar.licenseDeviceNoticeBody, isNot(contains('نقل')));
      expect(en.licenseDetailsSubtitle.toLowerCase(), isNot(contains('transfer')));
      expect(ar.licenseDetailsSubtitle, isNot(contains('نقل')));
    });
  });

  group('analytics reasons stay inside the allow-list', () {
    const allowed = {'success', 'network_error', 'invalid_key', 'expired', 'device_limit', 'revoked', 'unknown'};
    test('every outcome maps to an allowed reason', () {
      for (final o in ActivationOutcome.values) {
        expect(allowed, contains(LicenseMessages.analyticsReason(o)), reason: '$o');
      }
    });
  });
}
