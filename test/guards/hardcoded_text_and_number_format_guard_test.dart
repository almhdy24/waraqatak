// S1-18 guard: user-facing text goes through l10n, numbers through FormatUtils.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

Iterable<File> _dartFiles() sync* {
  for (final dir in ['lib/screens', 'lib/widgets']) {
    for (final e in Directory(dir).listSync(recursive: true)) {
      if (e is File && e.path.endsWith('.dart')) yield e;
    }
  }
}

void main() {
  final arabic = RegExp(r'[؀-ۿ]');

  test('no Arabic string literals in screens/widgets outside comments', () {
    final bad = <String>[];
    for (final f in _dartFiles()) {
      final path = f.path.replaceAll(r'\', '/');
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final t = lines[i].trimLeft();
        if (t.startsWith('//')) continue;
        if (!arabic.hasMatch(lines[i])) continue;
        // language-name endonym must stay Arabic in every locale
        if (path.endsWith('screens/settings_screen.dart') &&
            lines[i].contains("value: 'ar'")) {
          continue;
        }
        bad.add('$path:${i + 1}');
      }
    }
    expect(bad, isEmpty, reason: 'move these strings to app_localizations.dart');
  });

  test('no toStringAsFixed / hard-coded currency fallbacks in screens/widgets', () {
    final bad = <String>[];
    for (final f in _dartFiles()) {
      final path = f.path.replaceAll(r'\', '/');
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final t = lines[i].trimLeft();
        if (t.startsWith('//')) continue;
        if (lines[i].contains('toStringAsFixed(')) bad.add('$path:${i + 1}');
      }
    }
    expect(bad, isEmpty, reason: 'use FormatUtils.formatMoney/formatDecimal/formatPercent');
  });
}
