// S1-17 guard: money/stock/journal code must not grow new swallowed
// exceptions (`catch (_) {}`). Remaining known, reviewed sites are allow-listed
// by count; each is a best-effort cleanup inside an error path that rethrows.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

int _emptyCatches(String path) {
  final rx = RegExp(r'catch\s*\(\s*\w+\s*\)\s*\{\s*(//[^\n]*\s*)*\}');
  return rx.allMatches(File(path).readAsStringSync()).length;
}

void main() {
  test('accounting services: only the reviewed best-effort catches remain', () {
    final counts = <String, int>{
      for (final f in Directory('lib/services/accounting')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart')))
        f.path.replaceAll(r'\', '/'): _emptyCatches(f.path),
    }..removeWhere((_, v) => v == 0);
    expect(counts, {
      // audit write inside an already-failing backfill handler
      'lib/services/accounting/journal_backfill_service.dart': 1,
      // ROLLBACK TO SAVEPOINT inside an error path that rethrows
      'lib/services/accounting/journal_writer.dart': 1,
    });
  });

  test('repair service and ledger/posting engines have no swallowed catches', () {
    for (final f in [
      'lib/services/accounting/journal_repair_service.dart',
      'lib/services/accounting/posting_service.dart',
      'lib/services/accounting/stock_ledger.dart',
    ]) {
      expect(_emptyCatches(f), 0, reason: f);
    }
  });
}
