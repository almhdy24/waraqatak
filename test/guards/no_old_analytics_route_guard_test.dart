import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Analytics goes through the Elmahdi Cloud SDK only. The old direct route and
// its ingest key must never come back.
void main() {
  const forbidden = <String>[
    'analytics/v2/events',
    'PA_INGEST_KEY',
    'PA_BASE_URL',
    'ProductAnalytics',
    'PaUploader',
    'PaContract',
  ];

  Iterable<File> files(String dir, bool Function(String) take) => Directory(dir)
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => take(f.path));

  test('no lib file uses the old analytics route, its key or its classes', () {
    final hits = <String>[];
    for (final f in files('lib', (p) => p.endsWith('.dart'))) {
      final text = f.readAsStringSync();
      for (final needle in forbidden) {
        if (text.contains(needle)) hits.add('${f.path}: $needle');
      }
    }
    expect(hits, isEmpty, reason: hits.join('\n'));
  });

  test('no build script, workflow or tool passes the old ingest key', () {
    final hits = <String>[];
    final candidates = <File>[
      ...files('.github', (_) => true),
      ...files('tool', (_) => true),
      ...files('android', (p) => p.endsWith('.kts') || p.endsWith('.gradle') || p.endsWith('.properties')),
    ];
    for (final f in candidates) {
      final text = f.readAsStringSync();
      if (text.contains('PA_INGEST_KEY') || text.contains('analytics/v2/events')) {
        hits.add(f.path);
      }
    }
    expect(hits, isEmpty, reason: hits.join('\n'));
  });
}
