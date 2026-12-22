// The website screenshot harness turns Pro on with a test override. This
// guard proves the override and the harness can never reach a release build:
// release builds compile lib/main.dart, and nothing under lib/ may import the
// harness, flutter_driver, or call the Pro override.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Returns the violations found under [libDir].
List<String> scan(Directory libDir) {
  final bad = <String>[];
  final banned = <RegExp, String>{
    RegExp(r'''import\s+['"][^'"]*(test_driver|site_shots)'''): 'imports the screenshot harness',
    RegExp(r'''import\s+['"]package:flutter_driver/'''): 'imports flutter_driver',
    RegExp(r'setOverrideForTesting\s*\(\s*(true|false|null|\w)'): 'calls the Pro override',
  };
  for (final f in libDir.listSync(recursive: true).whereType<File>()) {
    if (!f.path.endsWith('.dart')) continue;
    final src = f.readAsStringSync();
    for (final e in banned.entries) {
      for (final m in e.key.allMatches(src)) {
        // The declaration itself in feature_gate.dart is allowed.
        if (f.path.endsWith('feature_gate.dart') && src.substring(m.start - 12 < 0 ? 0 : m.start - 12, m.start).contains('void ')) continue;
        bad.add('${f.path}: ${e.value}');
      }
    }
  }
  return bad;
}

void main() {
  test('lib/ never imports the screenshot harness or turns Pro on', () {
    expect(scan(Directory('lib')), isEmpty);
  });

  test('the harness refuses release and profile builds', () {
    final src = File('test_driver/site_shots.dart').readAsStringSync();
    expect(src, contains('if (kReleaseMode || kProfileMode)'));
    expect(src, contains("throw StateError('site screenshots harness runs in debug builds only')"));
  });

  test('the guard catches a broken copy', () {
    final tmp = Directory.systemTemp.createTempSync('guard');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File('${tmp.path}/a.dart').writeAsStringSync("import '../test_driver/site_shots/demo_seed.dart';");
    File('${tmp.path}/b.dart').writeAsStringSync('void f() { FeatureGate.setOverrideForTesting(true); }');
    File('${tmp.path}/c.dart').writeAsStringSync("import 'package:flutter_driver/driver_extension.dart';");
    expect(scan(tmp), hasLength(3));
  });
}
