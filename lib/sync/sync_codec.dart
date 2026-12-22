import 'package:sqflite/sqflite.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';

import 'sync_schema.dart';

/// One column of a local table (PRAGMA table_info).
class LocalColumn {
  final String name;
  final bool notNull;
  final bool hasDefault;
  const LocalColumn(this.name, this.notNull, this.hasDefault);
}

/// A foreign key that could not be translated yet (the row it points at
/// has not arrived). Nullable columns are written NULL and re-linked later;
/// a NOT NULL column defers the whole row (contract 2.4).
class UnresolvedRef implements Exception {
  final String table;
  final String column;
  final bool blocking;
  const UnresolvedRef(this.table, this.column, this.blocking);
  @override
  String toString() => 'UnresolvedRef($table.$column)';
}

/// Converts local SQLite rows to wire form and back (contract 2.4, 4.1).
///
/// Wire form: every column except the spec's local and derived columns and
/// `sync_id`; integer foreign keys become the referenced row's sync id;
/// ids embedded in text (`cheques.payment_document_ids`,
/// `reconciliation_items.item_key`) are rewritten in both directions.
class SyncCodec {
  SyncCodec(this.schema);
  final SchemaSpec schema;
  final Map<String, List<LocalColumn>> _columns = {};

  /// Tables whose primary key is text (no `sync_id` column).
  static String pkColumn(String table) => switch (table) {
    'accounts' || 'exchange_rates' => 'code',
    'app_settings' => 'key',
    'digital_assets' => 'id',
    _ => 'id',
  };

  static bool textKey(String table) => const {
    'accounts',
    'exchange_rates',
    'app_settings',
    'digital_assets',
  }.contains(table);

  void forget() => _columns.clear();

  Future<List<LocalColumn>> columns(DatabaseExecutor db, String table) async {
    final c = _columns[table];
    if (c != null) return c;
    final info = await db.rawQuery('PRAGMA table_info($table)');
    return _columns[table] = [
      for (final r in info)
        LocalColumn(
          r['name'] as String,
          (r['notnull'] as int? ?? 0) == 1 && (r['pk'] as int? ?? 0) == 0,
          r['dflt_value'] != null,
        ),
    ];
  }

  // ------------------------------------------------------------ row ids

  /// Natural row id of [row] (contract 2.1), or null for random-id rows.
  Future<String?> naturalIdOf(
    DatabaseExecutor db,
    String table,
    Map<String, Object?> row,
  ) async {
    const sep = SyncSchema.keySeparator;
    switch (table) {
      case 'accounts' || 'exchange_rates' || 'app_settings' || 'digital_assets':
        return SyncIds.natural(table, '${row[pkColumn(table)]}');
      case 'businesses':
        final other = await db.rawQuery(
          'SELECT 1 FROM businesses WHERE sync_id = ? AND id != ?',
          [SyncIds.natural(table, WellKnownRows.businessKey), row['id']],
        );
        return other.isEmpty
            ? SyncIds.natural(table, WellKnownRows.businessKey)
            : null;
      case 'payment_methods':
        return row['key'] == null ? null : SyncIds.natural(table, '${row['key']}');
      case 'expense_categories':
        return row['code'] == null
            ? null
            : SyncIds.natural(table, '${row['code']}');
      case 'warehouses':
        return row['id'] == 1
            ? SyncIds.natural(table, WellKnownRows.mainWarehouseKey)
            : null;
      case 'budget_lines':
        return SyncIds.natural(
          table,
          [row['year'], row['account_code'], row['month']].join(sep),
        );
      case 'product_bundle_items':
        final b = await syncIdOf(db, 'products', row['bundle_product_id']);
        final c = await syncIdOf(db, 'products', row['component_product_id']);
        if (b == null || c == null) return null;
        return SyncIds.natural(table, [b, c].join(sep));
      case 'business_seal_configs':
        final b = await syncIdOf(db, 'businesses', row['business_id']);
        if (b == null) return null;
        return SyncIds.natural(table, [b, row['seal_type']].join(sep));
    }
    return null;
  }

  /// Sync id of the local row [key] of [table], assigning one when the row
  /// has none yet (rows written after the migration). Must run with
  /// `sync_context.applying = 1` so the assignment marks nothing dirty.
  Future<String?> syncIdOf(
    DatabaseExecutor db,
    String table,
    Object? key, {
    bool assign = true,
  }) async {
    if (key == null) return null;
    if (textKey(table)) return SyncIds.natural(table, '$key');
    final rows = await db.rawQuery(
      'SELECT * FROM $table WHERE id = ?',
      [key],
    );
    if (rows.isEmpty) return null;
    final have = rows.first['sync_id'] as String?;
    if (have != null || !assign) return have;
    var id = await naturalIdOf(db, table, rows.first) ?? SyncIds.random();
    final taken = await db.rawQuery(
      'SELECT 1 FROM $table WHERE sync_id = ?',
      [id],
    );
    if (taken.isNotEmpty) id = SyncIds.random();
    final value = id;
    Future<void> write() => db.rawUpdate(
      'UPDATE $table SET sync_id = ? WHERE id = ?',
      [value, key],
    );
    if (table == 'price_history') {
      await SyncSchema.withHistoryIdsWritable(db, write);
    } else {
      await write();
    }
    return id;
  }

  /// Local key of the row with sync id [syncId], or null when absent.
  Future<Object?> localOf(
    DatabaseExecutor db,
    String table,
    String syncId,
  ) async {
    if (textKey(table)) {
      final pk = pkColumn(table);
      for (final r in await db.rawQuery('SELECT $pk FROM $table')) {
        if (SyncIds.natural(table, '${r[pk]}') == syncId) return r[pk];
      }
      return null;
    }
    final rows = await db.rawQuery(
      'SELECT id FROM $table WHERE sync_id = ?',
      [syncId],
    );
    return rows.isEmpty ? null : rows.first['id'];
  }

  // ------------------------------------------------------- local -> wire

  /// Wire fields of a root row.
  Future<Map<String, Object?>> headerToWire(
    DatabaseExecutor db,
    TableSpec spec,
    Map<String, Object?> row,
  ) async {
    final out = <String, Object?>{};
    for (final c in await columns(db, spec.table)) {
      final n = c.name;
      if (n == 'sync_id' ||
          spec.local.contains(n) ||
          spec.derived.contains(n) ||
          spec.counters.contains(n)) {
        continue;
      }
      out[n] = await _valueToWire(db, spec.table, spec.refs, spec.embeddedRefs, n, row[n]);
    }
    return out;
  }

  /// Wire rows of one child table of the local root [parentId], sorted by id.
  Future<List<Map<String, Object?>>> childrenToWire(
    DatabaseExecutor db,
    TableSpec root,
    ChildSpec child,
    Object parentId,
  ) async {
    final rows = await db.rawQuery(
      'SELECT * FROM ${child.table} WHERE ${child.parentColumn} = ?',
      [parentId],
    );
    final out = <Map<String, Object?>>[];
    final cols = await columns(db, child.table);
    for (final r in rows) {
      final id = await syncIdOf(db, child.table, r['id']);
      if (id == null) continue;
      final m = <String, Object?>{'id': id};
      for (final c in cols) {
        final n = c.name;
        if (n == 'sync_id' ||
            n == 'id' ||
            n == child.parentColumn ||
            child.local.contains(n)) {
          continue;
        }
        m[n] = await _valueToWire(
          db,
          child.table,
          child.refs,
          root.embeddedRefs,
          n,
          r[n],
        );
      }
      out.add(m);
    }
    out.sort((a, b) => (a['id'] as String).compareTo(b['id'] as String));
    return out;
  }

  Future<Object?> _valueToWire(
    DatabaseExecutor db,
    String table,
    Map<String, String> refs,
    Map<String, String> embedded,
    String column,
    Object? value,
  ) async {
    if (value == null) return null;
    final target = refs[column];
    if (target != null) return syncIdOf(db, target, value);
    if (embedded.containsKey(column) || embedded.containsKey('$table.$column')) {
      return encodeEmbedded(db, table, column, value as String);
    }
    if (value is double && (value.isNaN || value.isInfinite)) return null;
    return value;
  }

  // ------------------------------------------------------ embedded ids

  static const _manualKinds = {'manual', 'closing'};

  Future<String> encodeEmbedded(
    DatabaseExecutor db,
    String table,
    String column,
    String value,
  ) async {
    if (table == 'cheques' && column == 'payment_document_ids') {
      final out = <String>[];
      for (final p in value.split(',')) {
        final id = int.tryParse(p.trim());
        if (id == null) continue;
        final s = await syncIdOf(db, 'documents', id);
        if (s != null) out.add(s);
      }
      return out.join(',');
    }
    if (table == 'reconciliation_items' && column == 'item_key') {
      // `<kind>:<local id>:<day>[~<amount>]` (bank_reconciliation_service).
      final parts = value.split(':');
      if (parts.length < 3) return value;
      final id = int.tryParse(parts[1]);
      if (id == null) return value;
      final t = _manualKinds.contains(parts[0])
          ? 'manual_journal_entries'
          : 'documents';
      final s = await syncIdOf(db, t, id);
      parts[1] = s ?? 'L$id';
      return parts.join(':');
    }
    return value;
  }

  /// Inverse of [encodeEmbedded]; throws [UnresolvedRef] (non-blocking)
  /// when a referenced row has not arrived yet.
  Future<String> decodeEmbedded(
    DatabaseExecutor db,
    String table,
    String column,
    String value,
    void Function() unresolved,
  ) async {
    if (table == 'cheques' && column == 'payment_document_ids') {
      final out = <String>[];
      for (final p in value.split(',')) {
        if (!SyncIds.isId(p)) continue;
        final id = await localOf(db, 'documents', p);
        if (id == null) {
          unresolved();
        } else {
          out.add('$id');
        }
      }
      return out.join(',');
    }
    if (table == 'reconciliation_items' && column == 'item_key') {
      final parts = value.split(':');
      if (parts.length < 3 || !SyncIds.isId(parts[1])) return value;
      final t = _manualKinds.contains(parts[0])
          ? 'manual_journal_entries'
          : 'documents';
      final id = await localOf(db, t, parts[1]);
      if (id == null) unresolved();
      parts[1] = '${id ?? 0}';
      return parts.join(':');
    }
    return value;
  }

  // ------------------------------------------------------- wire -> local

  /// Local column values for wire [fields] of [table]. Unknown columns
  /// (a newer peer) are skipped. A missing reference in a NOT NULL column
  /// throws [UnresolvedRef] with `blocking`; in a nullable one it is
  /// written NULL and [onUnresolved] is called.
  Future<Map<String, Object?>> fromWire(
    DatabaseExecutor db,
    String table,
    Map<String, String> refs,
    Map<String, String> embedded,
    Map<String, Object?> fields,
    void Function() onUnresolved, {
    Set<String> skip = const {},
  }) async {
    final cols = {for (final c in await columns(db, table)) c.name: c};
    final out = <String, Object?>{};
    for (final e in fields.entries) {
      final n = e.key;
      final col = cols[n];
      if (col == null || n == 'sync_id' || skip.contains(n)) continue;
      var v = e.value;
      final target = refs[n];
      if (target != null && v != null) {
        final local = v is String && SyncIds.isId(v)
            ? await localOf(db, target, v)
            : null;
        if (local == null) {
          if (col.notNull) throw UnresolvedRef(table, n, true);
          onUnresolved();
        }
        v = local;
      } else if (v is String &&
          (embedded.containsKey(n) || embedded.containsKey('$table.$n'))) {
        v = await decodeEmbedded(db, table, n, v, onUnresolved);
      }
      out[n] = v;
    }
    return out;
  }
}
