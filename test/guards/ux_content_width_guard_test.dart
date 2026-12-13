import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// UX-1 tablet: every screen caps its reading width (ResponsiveCenter) or
/// lays itself out for wide screens (MasterDetailLayout / LayoutBuilder).
void main() {
  test('screens cap content width on tablets', () {
    const allow = {
      'lib/screens/barcode_scanner_screen.dart', // full-screen camera
      'lib/screens/main_shell.dart', // hosts the tabs
      'lib/screens/quick_sale_screen.dart', // own two-pane layout (P-03)
      'lib/screens/splash_screen.dart',
    };
    final offenders = <String>[];
    for (final f in Directory('lib/screens').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final path = f.path.replaceAll('\\', '/');
      if (allow.contains(path)) continue;
      final src = f.readAsStringSync();
      if (!src.contains('Scaffold(')) continue;
      if (src.contains('ResponsiveCenter') ||
          src.contains('MasterDetailLayout') ||
          src.contains('LayoutBuilder')) {
        continue;
      }
      offenders.add(path);
    }
    expect(offenders, isEmpty);
  });

  // UX-1 X-11: one date picker (AppDatePicker clamps the initial date and
  // keeps the app's look) and one confirm dialog for reversals.
  test('screens use AppDatePicker, not showDatePicker', () {
    final offenders = <String>[];
    for (final dir in ['lib/screens', 'lib/widgets']) {
      for (final f in Directory(dir).listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final path = f.path.replaceAll('\\', '/');
        if (path.endsWith('app_date_picker.dart')) continue;
        if (f.readAsStringSync().contains('showDatePicker(')) {
          offenders.add(path);
        }
      }
    }
    expect(offenders, isEmpty);
  });

  // UX-1 X-12: errors are shown friendly with a retry, never raw text.
  test('no raw error text as a screen body', () {
    final offenders = <String>[];
    for (final f in Directory('lib/screens').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      if (f.readAsStringSync().contains('Center(child: Text(_error')) {
        offenders.add(f.path);
      }
    }
    expect(offenders, isEmpty);
  });
}

