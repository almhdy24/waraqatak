import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';

import 'sync_codec.dart';
import 'sync_derived.dart';
import 'sync_stock_writer.dart';

/// [SyncStore] over the app's SQLite database (contract 2.5).
///
/// One [transaction] is one SQLite transaction. Inside it
/// `sync_context.applying = 1`, so nothing written here marks rows dirty
/// (applied changes never echo back), and `price_history_context.source =
/// 'restore'`, so price triggers do not log applied prices twice (5.5).
/// Before commit every touched derived value is recomputed from all facts
/// and journal parity is checked; a failure rolls the whole page back.
class SqliteSyncStore implements SyncStore {
  SqliteSyncStore(this.db, {this.schema = waraqatakSchemaV1})
    : codec = SyncCodec(schema);

  final Database db;
  final SchemaSpec schema;
  final SyncCodec codec;

  /// Store transactions run one after another (the engine serializes its
  /// writes; reads such as `vector()` may overlap with them).
  Future<void> _tail = Future.value();

  /// Runs [body] in a store transaction and returns the app-side context,
  /// for the sealer (which records local ops and canonicalizes derived
  /// values in the same transaction).
  Future<T> run<T>(Future<T> Function(SqliteSyncTxn txn) body) =>
      transaction((t) => body(t as SqliteSyncTxn));

  @override
  Future<T> transaction<T>(Future<T> Function(SyncTxn txn) body) {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    return previous.then((_) => _run(body)).whenComplete(done.complete);
  }

  Future<T> _run<T>(Future<T> Function(SyncTxn txn) body) async {
    {
      return await db.transaction((t) async {
        await t.rawUpdate('UPDATE sync_context SET applying = 1 WHERE id = 1');
        await t.rawInsert(
          'INSERT OR REPLACE INTO price_history_context (id, source) '
          "VALUES (1, 'restore')",
        );
        final txn = SqliteSyncTxn._(this, t);
        final result = await body(txn);
        await txn._finish();
        await t.delete('price_history_context');
        await t.rawUpdate('UPDATE sync_context SET applying = 0 WHERE id = 1');
        return result;
      });
    }
  }
}

/// One store transaction.
class SqliteSyncTxn implements SyncTxn {
  SqliteSyncTxn._(this.store, this.t);

  final SqliteSyncStore store;

  /// The SQLite transaction (sealer and derived writers).
  final Transaction t;

  SyncCodec get codec => store.codec;
  SchemaSpec get schema => store.schema;

  /// Local ids whose derived values must be recomputed before commit.
  final Set<int> products = {};
  final Set<int> documents = {};
  bool paymentMethods = false;
  bool journal = false;
  final Set<(String, String)> _relink = {};

  static const _relinkKey = 'app_relink';
  static const _noJournal = {
    'contacts',
    'product_units',
    'tax_profiles',
    'employees',
    'stock_batches',
    'document_attachments',
    'digital_assets',
    'business_seal_configs',
    'budget_lines',
    'product_bundle_items',
    'order_documents',
    'stocktake_sessions',
    'price_history',
    'document_seal_snapshots',
  };

  void _touched(String table) {
    if (!_noJournal.contains(table)) journal = true;
  }

  // ================================================================ state

  @override
  Future<String?> getState(String key) async {
    final r = await t.rawQuery(
      'SELECT value FROM sync_state WHERE key = ?',
      [key],
    );
    return r.isEmpty ? null : r.first['value'] as String?;
  }

  @override
  Future<void> setState(String key, String? value) async {
    if (value == null) {
      await t.delete('sync_state', where: 'key = ?', whereArgs: [key]);
    } else {
      await t.rawInsert(
        'INSERT OR REPLACE INTO sync_state (key, value) VALUES (?, ?)',
        [key, value],
      );
    }
  }

  // ================================================================= meta

  @override
  Future<RowMeta?> getMeta(String table, String row) async {
    final r = await t.rawQuery(
      'SELECT meta FROM sync_rows WHERE tbl = ? AND row_id = ?',
      [table, row],
    );
    return r.isEmpty ? null : RowMeta.decode(r.first['meta'] as String);
  }

  @override
  Future<void> putMeta(String table, String row, RowMeta meta) async {
    await t.rawInsert(
      'INSERT OR REPLACE INTO sync_rows (tbl, row_id, meta) VALUES (?, ?, ?)',
      [table, row, meta.encode()],
    );
  }

  @override
  Future<List<(String, String, RowMeta)>> allMeta() async => [
    for (final r in await t.rawQuery('SELECT tbl, row_id, meta FROM sync_rows'))
      (
        r['tbl'] as String,
        r['row_id'] as String,
        RowMeta.decode(r['meta'] as String),
      ),
  ];

  // ================================================================== ops

  static SyncOp _op(Object? body) => SyncOp.fromMap(
    asMap(Canonical.decode(Uint8List.fromList(body as List<int>))),
  );

  @override
  Future<void> putOp(SyncOp op, {int? batchSeq}) async {
    await t.rawInsert(
      'INSERT INTO sync_ops (op_id, tbl, row_id, hlc, kind, body, batch_seq) '
      'VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(op_id) DO UPDATE SET '
      'tbl = excluded.tbl, row_id = excluded.row_id, hlc = excluded.hlc, '
      'kind = excluded.kind, body = excluded.body, '
      'batch_seq = COALESCE(excluded.batch_seq, sync_ops.batch_seq)',
      [
        op.id.toString(),
        op.table,
        op.row,
        op.hlc.toString(),
        op.kind.name,
        op.encode(),
        batchSeq,
      ],
    );
  }

  @override
  Future<SyncOp?> getOp(OpId id) async {
    final r = await t.rawQuery(
      'SELECT body FROM sync_ops WHERE op_id = ?',
      [id.toString()],
    );
    return r.isEmpty ? null : _op(r.first['body']);
  }

  @override
  Future<List<SyncOp>> unbatchedOps({int limit = 500}) async => [
    for (final r in await t.rawQuery(
      'SELECT body FROM sync_ops WHERE batch_seq IS NULL '
      'ORDER BY CAST(substr(op_id, 34) AS INTEGER) LIMIT ?',
      [limit],
    ))
      _op(r['body']),
  ];

  @override
  Future<void> markBatched(List<OpId> ids, int seq) async {
    for (var i = 0; i < ids.length; i += 400) {
      final chunk = ids.sublist(i, i + 400 > ids.length ? ids.length : i + 400);
      await t.rawUpdate(
        'UPDATE sync_ops SET batch_seq = ? WHERE op_id IN '
        '(${List.filled(chunk.length, '?').join(',')})',
        [seq, ...chunk.map((e) => e.toString())],
      );
    }
  }

  @override
  Future<List<SyncOp>> allOps() async => [
    for (final r in await t.rawQuery('SELECT body FROM sync_ops')) _op(r['body']),
  ];

  // ============================================================== batches

  static StoredBatch _batch(Map<String, Object?> r) => StoredBatch(
    replica: r['replica'] as String,
    seq: (r['seq'] as num).toInt(),
    device: r['device'] as String,
    hash: r['hash'] as String,
    envelope: Uint8List.fromList(r['envelope'] as List<int>),
    status: BatchStatus.values.byName(r['status'] as String),
  );

  @override
  Future<StoredBatch?> getBatch(String replica, int seq) async {
    final r = await t.rawQuery(
      'SELECT * FROM sync_batches WHERE replica = ? AND seq = ?',
      [replica, seq],
    );
    return r.isEmpty ? null : _batch(r.first);
  }

  @override
  Future<void> putBatch(StoredBatch b) async {
    await t.rawInsert(
      'INSERT OR REPLACE INTO sync_batches '
      '(replica, seq, device, hash, envelope, status, received_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      [
        b.replica,
        b.seq,
        b.device,
        b.hash,
        b.envelope,
        b.status.name,
        DateTime.now().toUtc().toIso8601String(),
      ],
    );
  }

  @override
  Future<void> deleteBatch(String replica, int seq) async {
    await t.delete(
      'sync_batches',
      where: 'replica = ? AND seq = ?',
      whereArgs: [replica, seq],
    );
  }

  @override
  Future<List<StoredBatch>> batchesByStatus(Set<BatchStatus> statuses) async {
    if (statuses.isEmpty) return const [];
    return [
      for (final r in await t.rawQuery(
        'SELECT * FROM sync_batches WHERE status IN '
        '(${List.filled(statuses.length, '?').join(',')})',
        [for (final s in statuses) s.name],
      ))
        _batch(r),
    ];
  }

  @override
  Future<List<StoredBatch>> batchesAfter(
    Map<String, int> have, {
    int limit = 200,
  }) async {
    final out = <StoredBatch>[];
    final replicas = await t.rawQuery(
      "SELECT DISTINCT replica FROM sync_batches WHERE status IN ('own', 'applied') "
      'ORDER BY replica',
    );
    for (final r in replicas) {
      if (out.length >= limit) break;
      final replica = r['replica'] as String;
      final rows = await t.rawQuery(
        'SELECT * FROM sync_batches WHERE replica = ? AND seq > ? '
        "AND status IN ('own', 'applied') ORDER BY seq LIMIT ?",
        [replica, have[replica] ?? 0, limit - out.length],
      );
      out.addAll(rows.map(_batch));
    }
    return out;
  }

  // ======================================================= materialization

  TableSpec? _rootOf(String table) => schema[table];

  /// Remembers [row] for another materialization attempt at commit and in
  /// later transactions (a reference it holds has not arrived yet).
  void _defer(String table, String row) => _relink.add((table, row));

  @override
  Future<void> materializeRow(
    TableSpec spec,
    String row,
    Map<String, Object?>? fields,
  ) async {
    _touched(spec.table);
    if (fields == null) {
      await _deleteRoot(spec, row);
      return;
    }
    try {
      await _writeMaster(spec, row, fields);
    } on UnresolvedRef {
      _defer(spec.table, row);
    }
  }

  Future<void> _writeMaster(
    TableSpec spec,
    String row,
    Map<String, Object?> fields,
  ) async {
    var unresolved = false;
    final local = await codec.fromWire(
      t,
      spec.table,
      spec.refs,
      spec.embeddedRefs,
      fields,
      () => unresolved = true,
    );
    await _placeholders(spec, row, local);
    final table = spec.table;
    if (SyncCodec.textKey(table)) {
      final pk = SyncCodec.pkColumn(table);
      final key = local[pk];
      if (key == null || SyncIds.natural(table, '$key') != row) return;
      final have = await t.rawQuery(
        'SELECT 1 FROM $table WHERE $pk = ?',
        [key],
      );
      if (have.isEmpty) {
        await t.insert(table, local);
      } else if (local.length > 1) {
        await t.update(
          table,
          Map.of(local)..remove(pk),
          where: '$pk = ?',
          whereArgs: [key],
        );
      }
    } else {
      final id = await codec.localOf(t, table, row);
      if (id != null) {
        if (local.isNotEmpty) {
          await t.update(table, local, where: 'id = ?', whereArgs: [id]);
        }
      } else {
        final values = <String, Object?>{...local, 'sync_id': row};
        // The seeded default warehouse keeps local id 1 (NULL = default).
        if (table == 'warehouses' &&
            row == SyncIds.natural(table, WellKnownRows.mainWarehouseKey)) {
          values['id'] = 1;
        }
        await t.insert(table, values);
      }
    }
    if (table == 'payment_methods') paymentMethods = true;
    if (unresolved) _defer(table, row);
  }

  /// A unique value held by another row is written as a placeholder; the
  /// engine then assigns every row of the group (contract 5.3).
  Future<void> _placeholders(
    TableSpec spec,
    String row,
    Map<String, Object?> local,
  ) async {
    for (final u in spec.uniques) {
      final v = local[u.column];
      if (v == null || '$v'.isEmpty) continue;
      final where = [
        '${u.column} = ?',
        for (final s in u.scope) '$s IS ?',
        '(sync_id IS NULL OR sync_id != ?)',
      ].join(' AND ');
      final other = await t.rawQuery(
        'SELECT 1 FROM ${spec.table} WHERE $where LIMIT 1',
        [v, for (final s in u.scope) local[s], row],
      );
      if (other.isEmpty) continue;
      local[u.column] = _placeholder(u, '$v', row);
    }
  }

  static Object? _placeholder(UniqueSpec u, String base, String row) =>
      switch (u.strategy) {
        UniqueStrategy.suffix => '$base~${row.substring(0, 6)}',
        UniqueStrategy.clear => null,
      };

  Future<void> _deleteRoot(TableSpec spec, String row) async {
    final table = spec.table;
    if (SyncCodec.textKey(table)) {
      final key = await codec.localOf(t, table, row);
      if (key == null) return;
      final pk = SyncCodec.pkColumn(table);
      await _guarded(table, row, () async {
        await t.delete(table, where: '$pk = ?', whereArgs: [key]);
      });
      return;
    }
    final id = await codec.localOf(t, table, row);
    if (id == null) return;
    await _guarded(table, row, () async {
      if (table == 'documents') {
        products.addAll(await SyncStockWriter.dropDocument(t, id as int));
      }
      for (final c in spec.children) {
        await t.delete(c.table, where: '${c.parentColumn} = ?', whereArgs: [id]);
      }
      await t.delete(table, where: 'id = ?', whereArgs: [id]);
    });
  }

  /// Runs [f] in a savepoint: a delete refused by a foreign key (a row the
  /// app still references) leaves everything as it was and is logged.
  Future<void> _guarded(String table, String row, Future<void> Function() f) async {
    await t.execute('SAVEPOINT sync_delete');
    try {
      await f();
      await t.execute('RELEASE sync_delete');
    } on DatabaseException {
      await t.execute('ROLLBACK TO sync_delete');
      await t.execute('RELEASE sync_delete');
      await log('warn', 'delete_blocked', '$table/${row.substring(0, 8)}');
    }
  }

  @override
  Future<void> materializeAggregate(
    TableSpec spec,
    String row,
    Aggregate? before,
    Aggregate? after,
  ) async {
    _touched(spec.table);
    if (after == null) {
      await _deleteRoot(spec, row);
      return;
    }
    try {
      await _writeAggregate(spec, row, after);
    } on UnresolvedRef {
      _defer(spec.table, row);
    }
  }

  Future<void> _writeAggregate(TableSpec spec, String row, Aggregate a) async {
    var unresolved = false;
    void miss() => unresolved = true;
    // Translate everything first: a blocking reference must not leave a
    // half-written aggregate behind.
    final header = await codec.fromWire(
      t,
      spec.table,
      spec.refs,
      spec.embeddedRefs,
      a.fields,
      miss,
    );
    final kids = <ChildSpec, List<(String, Map<String, Object?>)>>{};
    for (final c in spec.children) {
      final list = <(String, Map<String, Object?>)>[];
      for (final w in a.children[c.table] ?? const <Map<String, Object?>>[]) {
        final cid = w['id'] as String;
        final vals = await codec.fromWire(
          t,
          c.table,
          c.refs,
          spec.embeddedRefs,
          Map.of(w)..remove('id'),
          miss,
          skip: {c.parentColumn},
        );
        list.add((cid, vals));
      }
      kids[c] = list;
    }
    await _placeholders(spec, row, header);
    final table = spec.table;
    var id = await codec.localOf(t, table, row) as int?;
    if (id == null) {
      id = await t.insert(table, {...header, 'sync_id': row});
    } else if (header.isNotEmpty) {
      await t.update(table, header, where: 'id = ?', whereArgs: [id]);
    }
    for (final e in kids.entries) {
      final c = e.key;
      final keep = <String>{};
      for (final (cid, vals) in e.value) {
        keep.add(cid);
        final values = {...vals, c.parentColumn: id};
        final existing = await codec.localOf(t, c.table, cid);
        if (existing != null) {
          await t.update(c.table, values, where: 'id = ?', whereArgs: [existing]);
        } else {
          await t.insert(c.table, {...values, 'sync_id': cid});
        }
      }
      final rows = await t.rawQuery(
        'SELECT id, sync_id FROM ${c.table} WHERE ${c.parentColumn} = ?',
        [id],
      );
      for (final r in rows) {
        if (keep.contains(r['sync_id'])) continue;
        await t.delete(c.table, where: 'id = ?', whereArgs: [r['id']]);
      }
    }
    if (table == 'documents') {
      products.addAll(await SyncStockWriter.syncDocument(t, id));
      documents.add(id);
    }
    if (unresolved) _defer(table, row);
  }

  @override
  Future<void> materializeAppend(
    TableSpec spec,
    String row,
    Aggregate fact,
  ) async {
    _touched(spec.table);
    try {
      await _writeAppend(spec, row, fact);
    } on UnresolvedRef {
      _defer(spec.table, row);
    }
  }

  Future<void> _writeAppend(TableSpec spec, String row, Aggregate fact) async {
    var unresolved = false;
    final table = spec.table;
    final vals = await codec.fromWire(
      t,
      table,
      spec.refs,
      spec.embeddedRefs,
      fact.fields,
      () => unresolved = true,
    );
    final kids = <ChildSpec, List<Map<String, Object?>>>{};
    for (final c in spec.children) {
      kids[c] = [
        for (final w in fact.children[c.table] ?? const <Map<String, Object?>>[])
          {
            ...await codec.fromWire(
              t,
              c.table,
              c.refs,
              spec.embeddedRefs,
              Map.of(w)..remove('id'),
              () => unresolved = true,
              skip: {c.parentColumn},
            ),
            if (c.local.contains('id') || c.local.isEmpty) 'sync_id': w['id'],
          },
      ];
    }
    final existing = await codec.localOf(t, table, row);
    int id;
    if (existing != null) {
      // Already here (re-link of a fact written with a missing reference).
      id = existing as int;
      if (table != 'price_history') {
        await t.update(table, vals, where: 'id = ?', whereArgs: [id]);
      }
    } else if (table == 'stock_movements') {
      id = await SyncStockWriter.insertFact(t, {...vals, 'sync_id': row});
    } else {
      id = await t.insert(table, {...vals, 'sync_id': row});
      for (final e in kids.entries) {
        for (final v in e.value) {
          await t.insert(e.key.table, {...v, e.key.parentColumn: id});
        }
      }
    }
    switch (table) {
      case 'stock_movements':
        final p = vals['product_id'];
        if (p is int) products.add(p);
      case 'document_payments':
        for (final k in const ['document_id', 'receipt_document_id']) {
          final d = vals[k];
          if (d is int) documents.add(d);
        }
      case 'payment_method_account_history':
        paymentMethods = true;
    }
    if (unresolved) _defer(table, row);
  }

  @override
  Future<void> applyEffect(AppendEffect effect, String targetRow, num delta) async {
    // Derived values are recomputed from all facts at commit (1.4), so the
    // effect only names what to recompute.
    final id = await codec.localOf(t, effect.targetTable, targetRow);
    if (id is! int) return;
    if (effect.targetTable == 'products') products.add(id);
    if (effect.targetTable == 'documents') documents.add(id);
  }

  @override
  Future<void> applyDelta(TableSpec spec, String row, Map<String, num> deltas) async {
    // Schema 1 declares no counters.
  }

  // =============================================================== unique

  @override
  Future<void> setUniqueValue(
    TableSpec spec,
    String row,
    String column,
    Object? value,
  ) async {
    final table = spec.table;
    final id = await codec.localOf(t, table, row);
    if (id == null) return;
    final u = spec.uniques.firstWhere((x) => x.column == column);
    if (value != null) {
      final me = await t.rawQuery('SELECT * FROM $table WHERE id = ?', [id]);
      if (me.isEmpty) return;
      final where = [
        '$column = ?',
        for (final s in u.scope) '$s IS ?',
        'id != ?',
      ].join(' AND ');
      final others = await t.rawQuery(
        'SELECT id, sync_id FROM $table WHERE $where',
        [value, for (final s in u.scope) me.first[s], id],
      );
      for (final o in others) {
        final sid = o['sync_id'] as String? ?? '000000';
        await t.update(
          table,
          {column: _placeholder(u, '$value', sid)},
          where: 'id = ?',
          whereArgs: [o['id']],
        );
      }
    }
    await t.update(table, {column: value}, where: 'id = ?', whereArgs: [id]);
  }

  @override
  Future<List<String>> uniqueRows(
    String table,
    String column,
    String scope,
    String base,
  ) async => [
    for (final r in await t.rawQuery(
      'SELECT row_id FROM sync_unique WHERE tbl = ? AND col = ? AND scope = ? AND base = ?',
      [table, column, scope, base],
    ))
      r['row_id'] as String,
  ];

  @override
  Future<void> setUniqueBase(
    String table,
    String column,
    String row,
    String? scope,
    String? base,
  ) async {
    if (base == null) {
      await t.delete(
        'sync_unique',
        where: 'tbl = ? AND col = ? AND row_id = ?',
        whereArgs: [table, column, row],
      );
      return;
    }
    await t.rawInsert(
      'INSERT OR REPLACE INTO sync_unique (tbl, col, scope, base, row_id) '
      'VALUES (?, ?, ?, ?, ?)',
      [table, column, scope ?? '', base, row],
    );
  }

  // ============================================================ reporting

  @override
  Future<void> recordConflict(SyncConflict c) async {
    await t.rawInsert(
      'INSERT INTO sync_conflicts (conflict_id, tbl, row_id, kind, detail, created_at) '
      'VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(conflict_id) DO UPDATE SET '
      'tbl = excluded.tbl, row_id = excluded.row_id, kind = excluded.kind, '
      'detail = excluded.detail',
      [
        c.id,
        c.table,
        c.row,
        c.kind,
        Canonical.encodeString(c.detail),
        DateTime.now().toUtc().toIso8601String(),
      ],
    );
  }

  @override
  Future<void> deleteConflict(String id) async {
    await t.delete('sync_conflicts', where: 'conflict_id = ?', whereArgs: [id]);
  }

  @override
  Future<List<SyncConflict>> conflicts() async => [
    for (final r in await t.rawQuery(
      'SELECT conflict_id, tbl, row_id, kind, detail FROM sync_conflicts',
    ))
      SyncConflict(
        r['conflict_id'] as String,
        r['tbl'] as String,
        r['row_id'] as String,
        r['kind'] as String,
        asMap(Canonical.decodeString(r['detail'] as String)),
      ),
  ];

  /// The sync log holds codes and short ids only; payloads, keys and
  /// tokens are never passed here (checked by a test).
  @override
  Future<void> log(String level, String code, [String? detail]) async {
    await t.insert('sync_log', {
      'at': DateTime.now().toUtc().toIso8601String(),
      'level': level,
      'code': code,
      'detail': detail == null || detail.length <= 200
          ? detail
          : detail.substring(0, 200),
    });
    await t.rawDelete(
      'DELETE FROM sync_log WHERE id <= (SELECT MAX(id) FROM sync_log) - 500',
    );
  }

  // =============================================================== digest

  /// Live synced rows of [spec] in wire form, by row id.
  Future<Map<String, Map<String, Object?>>> wireRows(TableSpec spec) async {
    final table = spec.table;
    final where = <String>[
      if (spec.hasSyncIdColumn) 'sync_id IS NOT NULL',
      if (spec.filter != null) spec.filter!,
    ];
    final rows = await t.rawQuery(
      'SELECT * FROM $table${where.isEmpty ? '' : ' WHERE ${where.join(' AND ')}'}',
    );
    final out = <String, Map<String, Object?>>{};
    for (final r in rows) {
      if (spec.cls == SyncClass.settings && !schema.isSettingAllowed('${r['key']}')) {
        continue;
      }
      final id = spec.hasSyncIdColumn
          ? r['sync_id'] as String
          : SyncIds.natural(table, '${r[SyncCodec.pkColumn(table)]}');
      final meta = await getMeta(table, id);
      if (meta == null || !meta.live) continue;
      final m = await codec.headerToWire(t, spec, r);
      final c = <String, Object?>{};
      for (final child in spec.children) {
        final list = await codec.childrenToWire(t, spec, child, r['id']!);
        if (list.isNotEmpty) c[child.table] = list;
      }
      if (c.isNotEmpty) m['_c'] = c;
      out[id] = m;
    }
    return out;
  }

  @override
  Future<Map<String, String>> digest() async {
    final out = <String, String>{};
    for (final spec in schema.tables) {
      final rows = await wireRows(spec);
      final ids = rows.keys.toList()..sort();
      final enc = Canonical.encode([
        for (final id in ids) [id, rows[id]],
      ]);
      out[spec.table] = '${ids.length}:${sha256Hex(enc)}';
    }
    final cids = [
      for (final r in await t.rawQuery(
        "SELECT conflict_id FROM sync_conflicts WHERE conflict_id NOT LIKE 'roster%'",
      ))
        r['conflict_id'] as String,
    ]..sort();
    out['_conflicts'] = '${cids.length}:${sha256Hex(utf8Bytes(cids.join('\n')))}';
    return out;
  }

  // ================================================================= wipe

  @override
  Future<void> wipeSyncedData() async {
    await t.execute('PRAGMA defer_foreign_keys = ON');
    await t.delete('journal_lines');
    await t.delete('journal_entries');
    for (final spec in schema.tables.reversed) {
      for (final c in spec.children) {
        await t.delete(c.table);
      }
      if (spec.cls == SyncClass.settings) {
        for (final r in await t.rawQuery('SELECT key FROM app_settings')) {
          final key = r['key'] as String;
          if (schema.isSettingAllowed(key)) {
            await t.delete('app_settings', where: 'key = ?', whereArgs: [key]);
          }
        }
        continue;
      }
      await t.delete(spec.table);
    }
    // Movements of documents are derived; all others were facts.
    await t.delete('stock_movements');
    for (final b in const ['sync_rows', 'sync_ops', 'sync_conflicts', 'sync_unique']) {
      await t.delete(b);
    }
    await setState(_relinkKey, null);
    _relink.clear();
    products.clear();
    documents.clear();
    journal = true;
    paymentMethods = true;
  }

  // =============================================================== commit

  Future<void> _retryDeferred() async {
    final saved = await getState(_relinkKey);
    if (saved != null) {
      for (final e in Canonical.decodeString(saved) as List<Object?>) {
        final l = e as List<Object?>;
        _relink.add((l[0] as String, l[1] as String));
      }
    }
    if (_relink.isEmpty) return;
    var progress = true;
    while (progress && _relink.isNotEmpty) {
      progress = false;
      for (final (table, row) in _relink.toList()) {
        _relink.remove((table, row));
        final spec = _rootOf(table);
        final meta = await getMeta(table, row);
        if (spec == null || meta == null || !meta.live) {
          progress = true;
          continue;
        }
        try {
          switch (spec.cls) {
            case SyncClass.master || SyncClass.settings:
              await _writeMaster(spec, row, Map.of(meta.fv));
            case SyncClass.ledger:
              final head = meta.head == null ? null : await getOp(OpId.parse(meta.head!));
              if (head != null) {
                await _writeAggregate(spec, row, Aggregate(Map.of(head.fields), head.children));
              }
            case SyncClass.append:
              final op = meta.head == null ? null : await getOp(OpId.parse(meta.head!));
              if (op != null) {
                await _writeAppend(spec, row, Aggregate(Map.of(op.fields), op.children));
              }
          }
          _touched(table);
          // Still unresolved rows were added back by the writers.
          if (!_relink.contains((table, row))) progress = true;
        } on UnresolvedRef {
          _relink.add((table, row));
        }
      }
    }
    await setState(
      _relinkKey,
      _relink.isEmpty
          ? null
          : Canonical.encodeString([
              for (final (a, b) in _relink) [a, b],
            ]),
    );
  }

  Future<void> _finish() async {
    await _retryDeferred();
    if (products.isNotEmpty) await SyncStockWriter.recompute(t, products);
    if (documents.isNotEmpty) await SyncDerived.documents(t, documents);
    if (paymentMethods) await SyncDerived.paymentMethods(t);
    if (journal) {
      try {
        await SyncDerived.journal(t);
      } on StateError catch (e) {
        // Parity broken: the whole page rolls back (contract 5.7.6).
        debugPrint('[sync] journal parity failed');
        throw SyncException(SyncErrorCodes.verifyFailed, 'journal parity: ${e.message}');
      }
    }
  }
}
