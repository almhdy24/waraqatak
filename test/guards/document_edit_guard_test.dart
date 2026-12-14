import 'package:flutter_test/flutter_test.dart';
import '_db_sources.dart';

void main() {
  test('Issued edits use deltas and only first issuance writes directly', () {
    final db = DbSources();
    guardEdit(db);
    guardWriters(db);
  });
}
