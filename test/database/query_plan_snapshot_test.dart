import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// The logger is part of the locked sqflite implementation.
// ignore: depend_on_referenced_packages
import 'package:sqflite_common/sqflite_logger.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/services/accounting/ledger_service.dart';
import '_v66_workload.dart';

typedef Snapshot = Map<String, dynamic>;

/// Index access that the heaviest reads must keep, keyed by `case[i]`.
///
/// Raw EXPLAIN QUERY PLAN text differs between SQLite releases (bloom
/// filters, temp b-tree notes, subquery numbering, COVERING), so it is only
/// reported. The index names below are what makes these reads scale. They
/// are asserted on every SQLite build. `PK` means an INTEGER PRIMARY KEY seek.
const requiredIndexes = <String, List<String>>{
  'documents[0]': ['idx_documents_date'],
  'type[0]': ['idx_documents_type_docnum_unique'],
  'date[0]': ['idx_documents_date'],
  'journal[4]': ['idx_journal_entries_date', 'idx_journal_lines_entry'],
  'derived[3]': ['idx_stock_movements_date'],
  'derived[4]': ['idx_document_payments_date'],
  'balances[0]': ['idx_documents_contact'],
  'outstanding[0]': ['idx_documents_contact'],
  'stock[0]': ['idx_stock_movements_product', 'PK'],
  'stockPage[0]': ['idx_stock_movements_product', 'PK'],
  'period[1]': ['idx_documents_date'],
  'period[2]': ['idx_document_payments_date', 'PK'],
  'defaultWarehouse[0]': ['PK'],
  'defaultWarehouse[1]': ['idx_stock_movements_product'],
  'warehouse[0]': ['idx_stock_movements_warehouse'],
};

final _indexUse = RegExp(
  r'USING (?:COVERING )?INDEX (\S+)|USING (?:INTEGER )?PRIMARY KEY',
);

/// Normalises plan rows to the set of indexes they use.
Set<String> indexesUsed(List details) => {
  for (final line in details.cast<String>())
    for (final m in _indexUse.allMatches(line)) m.group(1) ?? 'PK',
};

void checkRequiredIndexes(Snapshot actual) {
  for (final entry in requiredIndexes.entries) {
    final match = RegExp(r'^(\w+)\[(\d+)\]$').firstMatch(entry.key)!;
    final rows = actual[match.group(1)!] as List?;
    expect(rows, isNotNull, reason: entry.key);
    final index = int.parse(match.group(2)!);
    expect(index, lessThan(rows!.length), reason: entry.key);
    final details = (rows[index] as Snapshot)['details'] as List;
    expect(
      indexesUsed(details),
      containsAll(entry.value),
      reason: '${entry.key} lost index access: $details',
    );
  }
}

void comparePlans(
  Snapshot actual,
  Snapshot baseline, {
  void Function(String)? report,
}) {
  expect(baseline['sqlite'], isNotEmpty);
  expect(actual.keys, unorderedEquals(baseline.keys));
  expect(actual['schema'], baseline['schema']);
  for (final key in baseline.keys) {
    if (key == 'sqlite' || key == 'schema') continue;
    final rows = actual[key] as List;
    final expected = baseline[key] as List;
    expect(rows.length, expected.length, reason: key);
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i] as Snapshot;
      final original = expected[i] as Snapshot;
      expect(row['sql'], original['sql'], reason: '$key[$i]');
      expect(row['args'], original['args'], reason: '$key[$i]');
      expect(original['details'], isNotEmpty, reason: '$key[$i]');
      expect(row['details'], isNotEmpty, reason: '$key[$i]');
      if (!listEquals(row['details'] as List, original['details'] as List)) {
        (report ?? debugPrint)(
          'Review $key[$i] SQLite ${baseline['sqlite']} -> ${actual['sqlite']} ${original['details']} -> ${row['details']}',
        );
      }
    }
  }
}

void main() {
  final baseline =
      jsonDecode(
            File(
              'test/database/goldens/query_plans_v66.json',
            ).readAsStringSync(),
          )
          as Snapshot;
  test('missing cases, SQL drift and binding changes fail', () {
    for (final field in ['case', 'sql', 'args']) {
      final changed = jsonDecode(jsonEncode(baseline)) as Snapshot;
      if (field == 'case') {
        changed.remove('warehouse');
      } else {
        changed['warehouse'][0][field] = null;
      }
      expect(
        () => comparePlans(changed, baseline),
        throwsA(isA<TestFailure>()),
      );
    }
  });
  test('the golden itself uses every required index', () {
    checkRequiredIndexes(baseline);
  });
  test('losing a required index fails even when SQL is unchanged', () {
    for (final entry in requiredIndexes.entries) {
      final changed = jsonDecode(jsonEncode(baseline)) as Snapshot;
      final match = RegExp(r'^(\w+)\[(\d+)\]$').firstMatch(entry.key)!;
      final row =
          (changed[match.group(1)!] as List)[int.parse(match.group(2)!)]
              as Snapshot;
      // Replace only the first required access with a table scan.
      final name = entry.value.first;
      row['details'] = [
        for (final line in (row['details'] as List).cast<String>())
          if (indexesUsed([line]).contains(name))
            line.split(' USING ').first.replaceFirst('SEARCH', 'SCAN')
          else
            line,
      ];
      expect(
        () => checkRequiredIndexes(changed),
        throwsA(isA<TestFailure>()),
        reason: entry.key,
      );
    }
  });
  test('index names are extracted across SQLite wording variants', () {
    expect(
      indexesUsed([
        'SEARCH d USING COVERING INDEX idx_a (type=?)',
        'SEARCH p USING INTEGER PRIMARY KEY (rowid=?)',
        'SCAN documents USING INDEX idx_b',
        'CREATE BLOOM FILTER',
        'SCAN contacts',
      ]),
      {'idx_a', 'PK', 'idx_b'},
    );
  });
  test('a planner change is reported without pinning a SQLite build', () {
    final changed = jsonDecode(jsonEncode(baseline)) as Snapshot;
    changed['sqlite'] = 'other build';
    changed['warehouse'][0]['details'] = ['SCAN stock_movements'];
    final reports = <String>[];
    comparePlans(changed, baseline, report: reports.add);
    expect(reports.single, contains('warehouse[0]'));
    expect(reports.single, contains('other build'));
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'v66 hot reads preserve executed SQL, argument order and case coverage',
    () async {
      sqfliteFfiInit();
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final h = DatabaseHelper.instance;
      final dir = Directory.systemTemp.createTempSync('query-plans-');
      final queries = <(String, List<Object?>?)>[];
      var capturing = false;
      // The logger forwards getDatabasesPath to its delegate, but inherits
      // a separate setter. Configure the delegate before wrapping it.
      final delegate = databaseFactoryFfi;
      final previous = await delegate.getDatabasesPath();
      await delegate.setDatabasesPath(dir.path);
      // Test-only SQL capture; the logger API is marked experimental.
      // ignore: experimental_member_use
      databaseFactory = SqfliteDatabaseFactoryLogger(
        delegate,
        options: SqfliteLoggerOptions(
          log: (event) {
            if (capturing && event is SqfliteLoggerSqlCommandQuery) {
              final query = event as SqfliteLoggerSqlCommandQuery;
              queries.add((
                query.sql,
                (query.arguments as List?)?.toList(growable: false),
              ));
            }
          },
        ),
      );

      addTearDown(() async {
        await h.closeDatabase();
        databaseFactory = delegate;
        await delegate.setDatabasesPath(previous);
        dir.deleteSync(recursive: true);
      });
      expect(await databaseFactory.getDatabasesPath(), dir.path);
      final db = await h.database;
      expect(db.path, '${dir.path}/warqatek_free.db');
      final product = await issueInvoice();
      final from = DateTime(2026, 3, 1), to = DateTime(2026, 3, 31);
      final cases = <String, Future<Object?> Function()>{
        'documents': () => h.getDocumentsPage(),
        'type': () => h.getDocumentsPage(type: 'invoice'),
        'date': () => h.getDocumentsPage(from: from, to: to),
        'search': () => h.getDocumentsPage(query: 'أحمد'),
        'filtered': () => h.getDocumentsPage(
          type: 'invoice',
          from: from,
          to: to,
          query: 'أحمد',
          onlyUnpaid: true,
          offset: 50,
        ),
        'journal': () => LedgerService.load(forcePersisted: true),
        'derived': () => h.getLedgerData(),
        'balances': () => h.getContactBalances('customer', 'invoice'),
        'outstanding': () =>
            h.getContactOutstanding(1, 'invoice', currencyCode: 'SDG'),
        'stock': () => h.getStockMovements(product),
        'stockPage': () => h.getAllStockMovements(
          productId: product,
          fromDate: from,
          toDate: to,
        ),
        'period': () => h.getPeriodSummary(from: from, to: to),
        'refund': () => h.getLatestDocumentRefundStatus(1),
        'audit': () => h.getAuditEvents(entityType: 'document', entityId: 1),
        'defaultWarehouse': () => h.warehouseOnHand(db, product, 1),
        'warehouse': () => h.warehouseOnHand(db, product, 2),
      };
      final result = <String, Object?>{
        'sqlite': (await db.rawQuery(
          'SELECT sqlite_version()',
        )).single.values.single,
        'schema': await db.getVersion(),
      };
      for (final entry in cases.entries) {
        // Exclude setup, version probes and EXPLAIN itself from each case.
        queries.clear();
        capturing = true;
        try {
          await entry.value();
        } finally {
          capturing = false;
        }
        expect(queries, isNotEmpty, reason: entry.key);
        final plans = <Object>[];
        for (final (sql, args) in queries) {
          final rows = await db.rawQuery('EXPLAIN QUERY PLAN $sql', args);
          expect(rows, isNotEmpty);
          final details = rows
              .map(
                (r) => (r['detail'] as String).trim().replaceAll(
                  RegExp(r'\s+'),
                  ' ',
                ),
              )
              .toList();
          plans.add({'sql': sql, 'args': args, 'details': details});
        }
        result[entry.key] = plans;
      }
      comparePlans(result, baseline);
      checkRequiredIndexes(result);

      // Dropping a real index must make the live check fail.
      await db.execute('DROP INDEX idx_stock_movements_warehouse');
      final (sql, args) = (
        (result['warehouse'] as List).single['sql'] as String,
        ((result['warehouse'] as List).single['args'] as List).toList(),
      );
      final degraded = await db.rawQuery('EXPLAIN QUERY PLAN $sql', args);
      final broken = jsonDecode(jsonEncode(result)) as Snapshot;
      (broken['warehouse'] as List).single['details'] = [
        for (final r in degraded) r['detail'] as String,
      ];
      expect(() => checkRequiredIndexes(broken), throwsA(isA<TestFailure>()));
    },
  );
}
