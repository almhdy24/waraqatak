import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:warqatek/services/access/screen_access_policy.dart';
import 'package:warqatek/services/analytics/v2/pa_contract.dart';
import 'package:warqatek/services/analytics/v2/pa_screens.dart';

/// Every screen must have an analytics name (product analytics v2), and
/// every value that can leave the device must be in the server registry.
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

  test('ids are unique snake case; wire labels are registered', () {
    final ids = <String>{};
    for (final entry in PaScreens.registry.entries) {
      final s = entry.value;
      expect(RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(s.id), isTrue, reason: s.id);
      expect(ids.add(s.id), isTrue, reason: 'duplicate id ${s.id}');
      if (s.wire != null) {
        expect(PaContract.screens, contains(s.wire), reason: '${entry.key}');
      }
      if (s.flow != null) {
        expect(s.wire, isNotNull, reason: 'flow screen needs a wire label');
      }
    }
    for (final t in PaScreens.shellTabs) {
      expect(PaScreens.registry[t]?.wire, isNotNull, reason: '$t');
    }
  });

  test('call sites pass registered literals only (no content)', () {
    final call = RegExp(
      r'ProductAnalytics\.instance\.(validationError|error)\(([^)]*)\)',
    );
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      if (f.path.contains('/analytics/v2/')) continue;
      for (final m in call.allMatches(f.readAsStringSync())) {
        final arg = m.group(2)!.trim();
        final lit = RegExp(r"^'([a-z_]+)'$").firstMatch(arg);
        expect(lit, isNotNull, reason: '${f.path}: ${m.group(0)}');
        final allowed = m.group(1) == 'error'
            ? PaContract.errorCodes
            : PaContract.fields;
        expect(allowed, contains(lit!.group(1)), reason: f.path);
      }
    }
  });
}
