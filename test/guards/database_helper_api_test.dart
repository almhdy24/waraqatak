import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import '_db_sources.dart';

String snapshot(String source) {
  final api =
      Tokens(source)
          .members()
          .where((m) => m.owner == 'DatabaseHelper' && !m.name.startsWith('_'))
          // dart format adds or drops trailing commas when a line wraps.
          .map((m) => m.signature.replaceAll(RegExp(r' , (?=[)}\]])'), ' '))
          .toList()
        ..sort();
  return '${api.join('\n')}\n';
}

void main() {
  final source = File(helper).readAsStringSync();
  final expected = File(
    'test/guards/goldens/database_helper_api.txt',
  ).readAsStringSync();
  test(
    'DatabaseHelper public declarations and constant values',
    () => expect(snapshot(source), expected),
  );
  test('signatures include defaults, nullability, hooks and record fields', () {
    for (final change in {
      'dbVersion = 67': 'dbVersion = 68',
      'Future<Database> get database': 'Future<Database?> get database',
      'int version = dbVersion': 'int version = 1',
      'Transaction txn,\n    Document doc,\n    List<DocumentItem> items, {\n    Contact? contact,':
          'Transaction txn,\n    Document doc,\n    List<DocumentItem> items, {\n    required Contact? contact,',
      'int disc, int tax, int total': 'int tax, int disc, int total',
      'getLedgerData({DatabaseExecutor? txn})':
          'getLedgerData({DatabaseExecutor txn})',
    }.entries) {
      expect(
        snapshot(source.replaceFirst(change.key, change.value)),
        isNot(expected),
        reason: change.key,
      );
    }
  });
  test('reformatting a signature keeps the snapshot', () {
    expect(
      snapshot(
        source.replaceFirst(
          'Future<Contact?> getContactById(int id)',
          'Future<Contact?> getContactById(\n    int id,\n  )',
        ),
      ),
      expected,
    );
  });
  test('a body can move behind a delegate', () {
    expect(
      snapshot(
        source.replaceFirst(
          '_createTables(db, version);',
          '_delegate(db, version);',
        ),
      ),
      expected,
    );
  });
}
