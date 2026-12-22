import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warqatek/database/database_helper.dart';
import '_v66_workload.dart';

typedef Snapshot = Map<String, Object?>;
final h = DatabaseHelper.instance;

Future<void> configure(Database db) => db.execute('PRAGMA foreign_keys=ON');

Future<void> health(Database db) async {
  expect((await db.rawQuery('PRAGMA foreign_keys')).single.values.single, 1);
  expect(
    (await db.rawQuery('PRAGMA integrity_check')).single.values.single,
    'ok',
  );
  expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
}

Future<Snapshot> snapshot(Database db) async {
  await health(db);
  final result = <String, Object?>{'user_version': await db.getVersion()};
  Future<List<List<Object?>>> rows(String sql) async => [
    for (final r in await db.rawQuery(sql)) r.values.toList(),
  ];
  for (final r in await db.rawQuery(
    "SELECT type,name,sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type,name",
  )) {
    final name = r['name'];
    final type = r['type'];
    // Preserve the full DDL including constraints, predicates and trigger bodies.
    result['$type/$name'] = r['sql'];
    if (type != 'table') continue;
    result['columns/$name'] = await rows("PRAGMA table_xinfo('$name')");
    result['fk/$name'] = await rows("PRAGMA foreign_key_list('$name')");
    for (final index in await db.rawQuery("PRAGMA index_list('$name')")) {
      final key = index['name'];
      result['keys/$key'] = [
        index['unique'],
        index['origin'],
        index['partial'],
        await rows("PRAGMA index_xinfo('$key')"),
      ];
    }
  }
  for (final (table, fields) in [
    ('accounts', 'code,name_ar,name_en,type,normal_side,is_system'),
    (
      'payment_methods',
      'key,label_ar,label_en,is_enabled,is_default,sort_order,is_predefined',
    ),
    ('role_permissions', 'role_id,permission_key'),
    ('app_settings', 'key,value'),
    ('roles', 'id'),
  ]) {
    final order = fields.contains(',') ? '1,2' : '1';
    final data = await rows('SELECT $fields FROM $table ORDER BY $order');
    expect(data, isNotEmpty, reason: table);
    result['seed/$table'] = data;
  }
  return result;
}

Future<void> sentinel(Database db) async {
  await db.execute("INSERT INTO contacts(id,name) VALUES(71,'قديم')");
  await db.execute(
    "INSERT INTO products(id,name,barcode,stock_quantity,average_cost) VALUES(72,'legacy','OLD-72',3,4)",
  );
  await db.execute(
    "INSERT INTO stock_movements(product_id,type,quantity,date,unit_cost,total_cost) VALUES(72,'opening',3,'2025-01-01',4,12)",
  );
}

Future<void> retained(Database db) async {
  expect(
    (await db.rawQuery('SELECT name FROM contacts WHERE id=71')).single['name'],
    'قديم',
  );
  expect(
    (await db.rawQuery(
      'SELECT barcode,stock_quantity,average_cost FROM products WHERE id=72',
    )).single.values.toList(),
    ['OLD-72', 3, 4],
  );
  expect(
    (await db.rawQuery(
      'SELECT quantity,unit_cost,total_cost FROM stock_movements WHERE product_id=72',
    )).single.values.toList(),
    [3, 4, 12],
  );
}

Future<void> install(String path, int version) async {
  final db = await databaseFactory.openDatabase(
    path,
    options: OpenDatabaseOptions(onConfigure: configure),
  );
  try {
    final sql = File(
      'test/database/fixtures/v0$version.sql',
    ).readAsStringSync();
    for (final statement in sql.substring(sql.indexOf('\n') + 1).split(';\n')) {
      if (statement.trim().isNotEmpty) await db.execute(statement);
    }
    expect(await db.getVersion(), version);
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
    );
    expect(tables.length, {24: 16, 25: 20, 28: 21}[version]);
    await sentinel(db);
    await health(db);
  } finally {
    await db.close();
  }
}

Future<Snapshot> workload(Database db) async {
  await issueInvoice();
  final balances = await db.rawQuery(
    'SELECT entry_id,SUM(debit_minor) d,SUM(credit_minor) c FROM journal_lines GROUP BY entry_id',
  );
  expect(balances, isNotEmpty);
  for (final row in balances) {
    expect(
      row['d'],
      isA<int>().having((v) => v, 'minor units', greaterThan(0)),
    );
    expect(row['c'], row['d']);
  }
  await health(db);
  return {
    'stock': await db.rawQuery(
      'SELECT barcode,stock_quantity,average_cost,cost_status FROM products ORDER BY barcode',
    ),
    'movements': await db.rawQuery(
      'SELECT product_id,type,quantity,unit_cost,total_cost FROM stock_movements ORDER BY id',
    ),
    'journal': await db.rawQuery(
      'SELECT entry_id,account_code,debit_minor,credit_minor FROM journal_lines ORDER BY id',
    ),
  };
}

/// v67 (device sync, contract 2.3) is purely additive: bookkeeping tables,
/// a `sync_id` column and unique index per synced table, dirty-marking
/// triggers, and the per-device cash shift index. Removes exactly those
/// (after checking they are there) so the reopened database still equals
/// the v66 golden in everything else.
Snapshot stripSyncV67(Snapshot s, Snapshot expected) {
  expect(s['user_version'], 67);
  expect(s.keys.where((k) => k.startsWith('trigger/trg_sync_')), isNotEmpty);
  expect(s.containsKey('table/sync_dirty'), isTrue);
  final out = <String, Object?>{};
  for (final e in s.entries) {
    final k = e.key;
    if (RegExp(r'^(table|columns|fk)/sync_').hasMatch(k)) continue;
    if (k.startsWith('keys/sqlite_autoindex_sync_')) continue;
    if (RegExp(r'^(index|keys)/idx_sync_').hasMatch(k)) continue;
    if (RegExp(r'^(index|keys)/idx_\w+_sync_id$').hasMatch(k)) continue;
    if (k.startsWith('trigger/trg_sync_')) continue;
    var v = e.value;
    if (k.startsWith('columns/') && v is List) {
      v = [
        for (final c in v)
          if ((c as List)[1] != 'sync_id') c,
      ];
    }
    if (k.startsWith('table/') && v is String) {
      // SQLite splices the added column in before the closing parenthesis
      // or before the first table constraint.
      expect(v.split(', sync_id TEXT').length, lessThanOrEqualTo(2));
      v = v.replaceFirst(', sync_id TEXT', '');
    }
    if (k == 'index/idx_cash_shifts_one_open') {
      expect(v as String, contains('origin_device_id'));
      v = expected[k];
    }
    if (k == 'keys/idx_cash_shifts_one_open') v = expected[k];
    out[k] = v;
  }
  out['user_version'] = 66;
  return out;
}

void compare(Snapshot actual, Snapshot expected, String phase) {
  expect(actual.keys, unorderedEquals(expected.keys), reason: phase);
  for (final key in expected.keys) {
    expect(actual[key], expected[key], reason: '$phase $key');
  }
}

/// Reviewed upgrade-only grants (see D-DBPLAN-1). Nothing else may differ.
const upgradeOnlyGrants = {
  'role-template-manager|accounts.opening_balances',
  'role-template-manager|accounting.year_end',
};

/// Overrides freeze exact upgraded values, so they would also hide a real
/// divergence from fresh v66. Check each overridden value against fresh by
/// meaning: same column definitions and index columns regardless of the
/// physical column id, and no grants beyond the two reviewed ones.
void semanticParity(Snapshot upgraded, Snapshot fresh, Iterable<String> keys) {
  String cols(Object? v) =>
      ((v as List).map((c) => jsonEncode((c as List).sublist(1))).toList()
            ..sort())
          .join('\n');
  String index(Object? v) {
    final k = v as List;
    return jsonEncode([
      ...k.take(3),
      for (final c in k[3] as List) [(c as List).first, ...c.skip(2)],
    ]);
  }

  for (final key in keys) {
    expect(fresh.containsKey(key), isTrue, reason: 'upgrade-only $key');
    final (a, b) = (upgraded[key], fresh[key]);
    if (key.startsWith('columns/')) {
      expect(cols(a), cols(b), reason: key);
    } else if (key.startsWith('keys/')) {
      expect(index(a), index(b), reason: key);
    } else if (key.startsWith('seed/')) {
      Set<String> rows(Object? v) => {
        for (final r in v as List) (r as List).join('|'),
      };
      expect(rows(b).difference(rows(a)), isEmpty, reason: key);
      expect(
        rows(a).difference(rows(b)),
        key == 'seed/role_permissions' ? upgradeOnlyGrants : isEmpty,
        reason: key,
      );
    } else {
      // DDL text: ALTER TABLE appends columns. columns/ covers meaning.
      expect(key, startsWith('table/'), reason: 'unreviewed override $key');
      expect(fresh.containsKey('columns/${key.substring(6)}'), isTrue);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'same trigger name with changed body and absent index both fail',
    () async {
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 66,
          onConfigure: configure,
          onCreate: h.createTablesForTest,
        ),
      );
      addTearDown(db.close);
      final original = await snapshot(db);
      await db.execute('DROP TRIGGER trg_audit_log_no_delete');
      await db.execute(
        'CREATE TRIGGER trg_audit_log_no_delete BEFORE DELETE ON audit_log BEGIN SELECT 1; END',
      );
      final changed = await snapshot(db);
      expect(
        () => compare(changed, original, 'trigger'),
        throwsA(isA<TestFailure>()),
      );
      await db.execute('DROP INDEX idx_documents_contact');
      final missing = await snapshot(db);
      expect(
        () => compare(missing, changed, 'index'),
        throwsA(isA<TestFailure>()),
      );
    },
  );
  test('overrides cannot hide a semantic divergence from fresh', () {
    final golden =
        jsonDecode(
              File('test/database/goldens/schema_v66.json').readAsStringSync(),
            )
            as Snapshot;
    final fresh = golden['fresh'] as Snapshot;
    for (final version in ['24', '25', '28']) {
      final overrides = {
        ...golden['upgrades'] as Snapshot,
        ...golden[version] as Snapshot,
      };
      semanticParity(overrides, fresh, overrides.keys);
    }
    final upgraded =
        jsonDecode(
              jsonEncode({
                ...golden['upgrades'] as Snapshot,
                ...golden['24'] as Snapshot,
              }),
            )
            as Snapshot;
    // A changed default on an appended column.
    final products = jsonDecode(jsonEncode(upgraded)) as Snapshot;
    ((products['columns/products'] as List).last as List)[4] = "'x'";
    expect(
      () => semanticParity(products, fresh, products.keys),
      throwsA(isA<TestFailure>()),
    );
    // An index over a different column.
    final index = jsonDecode(jsonEncode(upgraded)) as Snapshot;
    ((index['keys/idx_documents_related'] as List)[3] as List)[0][2] = 'type';
    expect(
      () => semanticParity(index, fresh, index.keys),
      throwsA(isA<TestFailure>()),
    );
    // A third upgrade-only grant.
    final grants = jsonDecode(jsonEncode(upgraded)) as Snapshot;
    (grants['seed/role_permissions'] as List).add([
      'role-template-manager',
      'documents.delete',
    ]);
    expect(
      () => semanticParity(grants, fresh, grants.keys),
      throwsA(isA<TestFailure>()),
    );
    // An object that exists only on the upgrade path.
    expect(
      () => semanticParity(
        {...upgraded, 'index/idx_only_upgrade': 'CREATE INDEX x'},
        fresh,
        ['index/idx_only_upgrade'],
      ),
      throwsA(isA<TestFailure>()),
    );
  });
  test(
    'historical installs and fresh creation through v66 and reopen',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final dir = Directory.systemTemp.createTempSync('schema-parity-');
      addTearDown(() async {
        await h.closeDatabase();
        dir.deleteSync(recursive: true);
      });
      final golden =
          jsonDecode(
                File(
                  'test/database/goldens/schema_v66.json',
                ).readAsStringSync(),
              )
              as Snapshot;
      late Snapshot fresh, freshOutcome;
      for (final version in [0, 24, 25, 28]) {
        SharedPreferences.setMockInitialValues({});
        FlutterSecureStorage.setMockInitialValues({});
        final root = Directory('${dir.path}/$version')..createSync();
        await databaseFactory.setDatabasesPath(root.path);
        final path = '${root.path}/warqatek_free.db';
        if (version != 0) await install(path, version);
        late Snapshot before, after;
        final db = await databaseFactory.openDatabase(
          path,
          options: OpenDatabaseOptions(
            version: 66,
            onConfigure: configure,
            onCreate: (db, v) async {
              expect(version, 0);
              await h.createTablesForTest(db, v);
              await sentinel(db);
            },
            onUpgrade: (db, old, v) async {
              expect(old, version);
              await h.upgradeTablesForTest(db, old, v);
            },
            onOpen: (db) async {
              before = await snapshot(db);
              await retained(db);
              await DatabaseHelper.runPostOpenMigrations(db);
              after = await snapshot(db);
              await retained(db);
            },
          ),
        );
        await db.close();
        final reopened = await h.database;
        expect(reopened.path, path);
        final expectedNow = <String, Object?>{
          ...golden['fresh'] as Snapshot,
          if (version != 0) ...golden['upgrades'] as Snapshot,
          if (version != 0) ...golden['$version'] as Snapshot,
        };
        final again = stripSyncV67(await snapshot(reopened), expectedNow);
        await retained(reopened);
        final outcomes = await workload(reopened);
        if (version == 0) {
          fresh = before;
          freshOutcome = outcomes;
        }
        // Historical ALTERs append columns (including index column IDs).
        // The v25 journal and v26 reference DDL also differ in formatting.
        // v57/58 grant the manager both opening balances and year end.
        // Each override is an exact value, including those two extra grants.
        final overrides = <String, Object?>{
          if (version != 0) ...golden['upgrades'] as Snapshot,
          if (version != 0) ...golden['$version'] as Snapshot,
        };
        final expected = <String, Object?>{
          ...golden['fresh'] as Snapshot,
          ...overrides,
        };
        compare(before, expected, 'v$version before open');
        compare(before, {...fresh, ...overrides}, 'v$version vs fresh');
        semanticParity(before, fresh, overrides.keys);
        expected['seed/app_settings'] = golden['afterOpenSettings'];
        compare(after, expected, 'v$version post-open');
        compare(again, expected, 'v$version reopen');
        compare(outcomes, golden['workload'] as Snapshot, 'v$version workload');
        compare(outcomes, freshOutcome, 'v$version vs fresh workload');
        await h.closeDatabase();
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
