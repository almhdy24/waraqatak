import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import '_db_sources.dart';

void main() {
  final db = DbSources();
  final h = db.files[helper]!.source;
  DbSources changed(String text) => DbSources({helper: text});
  const extra = 'lib/database/nested/new.dart';
  final entry = db.one(edit);
  String inject(String code) => h.replaceRange(
    entry.file.offsets[entry.body] + 1,
    entry.file.offsets[entry.body] + 1,
    code,
  );

  test('resolved parts and every database source are scanned once', () {
    final paths = Directory('lib/database')
        .listSync(recursive: true)
        .whereType<File>()
        .map((f) => f.path.replaceAll('\\', '/'))
        .where((s) => s.endsWith('.dart'));
    final parts = RegExp(
      r"""^part ['"]([^'"]+)['"];""",
      multiLine: true,
    ).allMatches(h).map((m) => Uri.parse(helper).resolve(m[1]!).path);
    expect(db.library, unorderedEquals({helper, ...parts}));
    expect(db.files.keys, unorderedEquals({...paths, ...parts}));
    expect(() => filesOnly(['lib/database']), throwsStateError);
  });
  test('missing, duplicate and comment-only targets fail', () {
    expect(
      () => guardEdit(
        changed(h.replaceFirst('Future<void> $delta(', 'Future<void> other(')),
      ),
      throwsStateError,
    );
    expect(
      () => guardEdit(changed('$h Future<void> $delta() async {}')),
      throwsStateError,
    );
    expect(
      () => guardEdit(
        changed(
          h.replaceFirst('await $delta(', '/* await $delta( */ await other('),
        ),
      ),
      throwsStateError,
    );
  });
  test('reordering and delegating through a part preserve issuance context', () {
    final m = db.one(movement);
    final body = m.file.raw(m.start, m.end + 1);
    final moved = h
        .replaceFirst(body, '')
        .replaceFirst(
          'class DatabaseHelper {',
          'class DatabaseHelper {\n$body',
        );
    const condition = 'if (!oldWasIssued && newIsIssued) {';
    final source = moved.replaceFirst(condition, '$condition delegate();');
    DbSources fixture(String src) => DbSources({
      helper: src.replaceFirst(
        "part 'database_helper_schema.dart';",
        "part 'database_helper_schema.dart';\npart 'nested/new.dart';",
      ),
      extra:
          "part of '../database_helper.dart'; void delegate()=>_insertStockMovement();",
    });
    guardEdit(fixture(source));
    expect(
      () => guardEdit(
        fixture(source.replaceFirst(condition, 'delegate(); $condition')),
      ),
      throwsStateError,
    );
    expect(
      () =>
          guardEdit(changed(inject('void nested(){ StockLedger.record(); }'))),
      throwsStateError,
    );
  });
  test('new part, unreferenced file and helper cannot introduce writes', () {
    const bad = "void bad(){txn.insert(\n 'stock_movements', {});}";
    expect(
      () => guardWriters(
        DbSources({
          helper: "part 'nested/new.dart';\n$h",
          extra: "part of '../database_helper.dart'; $bad",
        }),
      ),
      throwsStateError,
    );
    expect(
      () => guardWriters(
        DbSources({
          extra:
              "void bad()=>txn.rawUpdate('UPDATE products SET average_cost=0');",
        }),
      ),
      throwsStateError,
    );
    expect(
      () => guardWriters(changed('$h void bad()=>StockLedger.record();')),
      throwsStateError,
    );
    expect(
      () => guardWriters(
        changed(
          h.replaceFirst(
            'await StockLedger.record(',
            '/* StockLedger.record( */ await other(',
          ),
        ),
      ),
      throwsStateError,
    );
  });
  test('legacy insert is exact and stocktake cannot lose its writer', () {
    expect(
      () => guardWriters(
        changed(
          h.replaceFirst(
            "'provenance': 'migration_legacy_opening'",
            "'provenance': 'other'",
          ),
        ),
      ),
      throwsStateError,
    );
    final index = h.lastIndexOf('await StockLedger.record(');
    expect(
      () => guardWriters(
        changed(
          h.replaceFirst('await StockLedger.record(', 'await other(', index),
        ),
      ),
      throwsStateError,
    );
    expect(
      () => guardWriters(
        DbSources({
          extra: "void bad()=>txn.update('products', {'stock_quantity':0});",
        }),
      ),
      throwsStateError,
    );
  });
  test('derived availability cannot be copied', () {
    expect(
      () => guardAvailability(
        DbSources({
          extra: 'bool bad()=>requiredBaseQty -\navailableStock > 0;',
        }),
      ),
      throwsStateError,
    );
  });
  test('same count with a substituted catch fails', () {
    final replaced = h.replaceFirst(
      '// Legacy prefs blob is corrupt',
      'rethrow; // Legacy prefs blob is corrupt',
    );
    expect(
      () => guardCatches(
        changed('$replaced void bad(){try{}catch(e,s){/* empty */}}'),
      ),
      throwsStateError,
    );
  });
  test('records, named args, nested comments and interpolation', () {
    final file = Tokens(
      r"""Future<({int a,int b})> run({required int x}) => runIt(() { /* { /* } */ */ return "${call('}')}"; });""",
    );
    expect(file.members().single.name, 'run');
    expect(file.t, contains('call'));
  });
}
