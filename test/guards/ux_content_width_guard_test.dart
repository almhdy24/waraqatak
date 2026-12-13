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
}
