import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:warqatek/services/access/screen_access_policy.dart';
import 'package:warqatek/services/analytics/v2/pa_screens.dart';

/// Every screen must have an analytics name. Only the shell tabs are reported
/// (see UsageEvents); the registry keeps the screen inventory complete.
void main() {
  test(
    'every *Screen class in lib/screens has an analytics registry entry',
    () {
      final classRegex = RegExp(
        r'class\s+([A-Z][A-Za-z0-9_]*Screen)\s+extends',
      );
      final found = <String>{};
      for (final f in Directory('lib/screens').listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        for (final m in classRegex.allMatches(f.readAsStringSync())) {
          found.add(m.group(1)!);
        }
      }
      final registered = PaScreens.registry.keys.map((t) => '$t').toSet();
      final missing = found.difference(registered);
      expect(
        missing,
        isEmpty,
        reason:
            'Add these screens to PaScreens.registry '
            '(lib/services/analytics/v2/pa_screens.dart): $missing',
      );
    },
  );

  test('registry and ScreenAccessPolicy.manifest list the same screens', () {
    final manifest = ScreenAccessPolicy.manifest.keys.toSet();
    final registry = PaScreens.registry.keys.toSet();
    expect(registry.difference(manifest), isEmpty);
    expect(manifest.difference(registry), isEmpty);
  });

  test('ids are unique snake case and the shell tabs have a label', () {
    final ids = <String>{};
    for (final entry in PaScreens.registry.entries) {
      final s = entry.value;
      expect(RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(s.id), isTrue, reason: s.id);
      expect(ids.add(s.id), isTrue, reason: 'duplicate id ${s.id}');
    }
    for (final t in PaScreens.shellTabs) {
      expect(PaScreens.registry[t]?.wire, isNotNull, reason: '$t');
    }
  });
}
