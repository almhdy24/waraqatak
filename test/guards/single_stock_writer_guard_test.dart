import 'package:flutter_test/flutter_test.dart';
import '_db_sources.dart';

void main() {
  test(
    'Only reviewed writers mutate stock and services delegate to StockLedger.record',
    () {
      guardWriters(DbSources());
    },
  );
}
