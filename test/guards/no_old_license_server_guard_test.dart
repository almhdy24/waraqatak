import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The retired licensing server and its SDK must never come back into the app.
// Licences go through the Elmahdi Cloud SDK only (lib/services/cloud).
void main() {
  const forbidden = <String>[
    'elmahdi_pay',
    'elmahdipay',
    'ActivationService.deactivate',
    '/deactivate',
    'licenses/activate',
    'license/activate',
    'licenses/release',
    'license/release',
  ];

  test('no lib file references the old licensing server, its SDK or its endpoints', () {
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final text = entity.readAsStringSync().toLowerCase();
      for (final needle in forbidden) {
        if (text.contains(needle.toLowerCase())) {
          offenders.add('${entity.path}: $needle');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('the retired short-code format is not offered in the license texts or screens', () {
    final files = [
      ...Directory('lib/localization').listSync().whereType<File>(),
      File('lib/widgets/activation_key_input_widget.dart'),
      File('lib/screens/license_screen.dart'),
      File('lib/screens/activation_screen.dart'),
    ];
    for (final f in files) {
      expect(f.readAsStringSync().contains('XXXX-XXXX-XXXX'), isFalse, reason: f.path);
    }
  });

  test('pubspec has no dependency on the old licensing SDK', () {
    final pubspec = File('pubspec.yaml').readAsStringSync().toLowerCase();
    expect(pubspec.contains('elmahdi_pay'), isFalse);
  });

  test('the only licensing host the app can call is the Elmahdi Cloud API', () {
    final offenders = <String>[];
    final host = RegExp(r'https?://([a-z0-9.-]+)');
    for (final entity in Directory('lib/services').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final text = entity.readAsStringSync();
      for (final m in host.allMatches(text)) {
        final h = m.group(1)!;
        if (h.contains('almhdy24.com') && h != 'api.almhdy24.com' && !h.startsWith('www.') && h != 'almhdy24.com') {
          offenders.add('${entity.path}: $h');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
