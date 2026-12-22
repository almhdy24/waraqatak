import 'package:waraqatak_sync/waraqatak_sync.dart';

import '../models/document_status.dart';
import 'sqlite_sync_store.dart';
import 'sync_stock_writer.dart';

/// Turns rows marked by the dirty triggers into ops (contract 2.2).
///
/// Master rows are diffed column by column against the last synced values;
/// ledger roots become whole-aggregate revisions based on the current head;
/// append facts are sent once. Derived-only changes (stock, paid) produce
/// no op because derived columns are not part of the wire form.
class SyncSealer {
  SyncSealer(this.engine, this.store);

  final SyncEngine engine;
  final SqliteSyncStore store;

  /// Marks handled per transaction; a founding seal of a large database
  /// runs as several transactions.
  static const int chunk = 1500;

  static const _paymentStatuses = {
    DocumentStatus.issued,
    DocumentStatus.partiallyPaid,
    DocumentStatus.paid,
  };

  SchemaSpec get schema => store.schema;

  int _rank(String table) {
    final spec = schema[table];
    if (spec == null) return 9;
    final cls = switch (spec.cls) {
      SyncClass.settings || SyncClass.master => 0,
      SyncClass.ledger => 1,
      SyncClass.append => 2,
    };
    return cls * 100 + schema.tables.indexOf(spec);
  }

  /// Founding: every existing row becomes an op once (contract 2.3).
  Future<int> sealEverything({void Function(int done, int total)? progress}) async {
    await store.db.transaction((t) async {
      final now = DateTime.now().toUtc().toIso8601String();
      for (final spec in schema.tables) {
        final pk = switch (spec.table) {
          'accounts' || 'exchange_rates' => 'code',
          'app_settings' => 'key',
          _ => 'id',
        };
        final where = <String>[
          if (spec.filter != null) spec.filter!,
          if (spec.cls == SyncClass.settings)
            "(key IN (${schema.settingsWhitelist.map((s) => "'${s.key}'").join(', ')}) "
                "OR key GLOB 'alert_*_enabled')",
        ];
        await t.rawInsert(
          'INSERT OR REPLACE INTO sync_dirty (tbl, pk, op, sync_id, marked_at) '
          "SELECT '${spec.table}', $pk, 'u', NULL, ? FROM ${spec.table}"
          '${where.isEmpty ? '' : ' WHERE ${where.join(' AND ')}'}',
          [now],
        );
      }
    });
    return sealDirty(progress: progress);
  }

  /// Seals every pending mark. Returns the number of ops recorded.
  Future<int> sealDirty({void Function(int done, int total)? progress}) async {
    if (!engine.isMember) return 0;
    final marks = await store.db.rawQuery(
      'SELECT tbl, pk, op, sync_id FROM sync_dirty',
    );
    if (marks.isEmpty) return 0;
    final sorted = marks.toList()
      ..sort((a, b) {
        final r = _rank(a['tbl'] as String).compareTo(_rank(b['tbl'] as String));
        if (r != 0) return r;
        final x = int.tryParse('${a['pk']}');
        final y = int.tryParse('${b['pk']}');
        if (x != null && y != null) return x.compareTo(y);
        return '${a['pk']}'.compareTo('${b['pk']}');
      });
    var made = 0;
    for (var i = 0; i < sorted.length; i += chunk) {
      final part = sorted.sublist(i, i + chunk > sorted.length ? sorted.length : i + chunk);
      made += await engine.locked(() => store.run((txn) async {
            if (await txn.getState(StateKeys.needsSnapshot) == '1' ||
                await txn.getState(StateKeys.revoked) == '1') {
              return 0;
            }
            final roster = Roster.decode(await txn.getState(StateKeys.roster));
            final admin = roster[engine.deviceId]?.isAdmin ?? false;
            var n = 0;
            for (final m in part) {
              n += await _one(txn, m, admin);
              await txn.t.delete(
                'sync_dirty',
                where: 'tbl = ? AND pk = ?',
                whereArgs: [m['tbl'], m['pk']],
              );
            }
            return n;
          }));
      progress?.call(i + part.length, sorted.length);
    }
    return made;
  }

  Future<int> _one(SqliteSyncTxn txn, Map<String, Object?> mark, bool admin) async {
    final table = mark['tbl'] as String;
    final spec = schema[table];
    if (spec == null) return 0;
    if (spec.primaryOnly && !admin) {
      // v1: only admin devices write these (contract 5.6); the UI is
      // read-only, so this is a write that slipped through. Never sent.
      await txn.log('warn', ConflictKinds.primaryOnly, table);
      return 0;
    }
    final textKey = !spec.hasSyncIdColumn;
    final pkCol = switch (table) {
      'accounts' || 'exchange_rates' => 'code',
      'app_settings' => 'key',
      _ => 'id',
    };
    final pk = textKey ? '${mark['pk']}' : int.tryParse('${mark['pk']}');
    if (pk == null) return 0;
    if (mark['op'] == 'd') {
      final sid = textKey ? SyncIds.natural(table, '$pk') : mark['sync_id'] as String?;
      if (sid == null) return 0;
      // A natural-key row deleted and inserted again before this seal (for
      // example budget lines rewritten by delete + insert) keeps its row id:
      // it is an update, not a delete. Deletes are terminal (engine), so
      // sending one would lose the row on every other device.
      if (!textKey && spec.naturalKey.isNotEmpty && await _reinserted(txn, spec, sid)) return 0;
      return _delete(txn, spec, sid);
    }
    final rows = await txn.t.rawQuery('SELECT * FROM $table WHERE $pkCol = ?', [pk]);
    if (rows.isEmpty) return 0;
    final row = rows.first;
    if (spec.cls == SyncClass.settings && !schema.isSettingAllowed('${row['key']}')) {
      return 0;
    }
    if (spec.filter != null && table == 'stock_movements' && row['reference_document_id'] != null) {
      return 0;
    }
    final sid = await txn.codec.syncIdOf(txn.t, table, pk);
    if (sid == null) return 0;
    try {
      return switch (spec.cls) {
        SyncClass.master || SyncClass.settings => await _master(txn, spec, sid, row),
        SyncClass.ledger => await _ledger(txn, spec, sid, row),
        SyncClass.append => await _append(txn, spec, sid, row),
      };
    } on SyncException catch (e) {
      // A document above the 64 KiB op limit (about 400 lines) cannot be
      // sent in v1 (contract 4.4); it stays on this device and is reported.
      await txn.log('error', e.code, '$table/${sid.substring(0, 8)}');
      return 0;
    }
  }

  /// True when a live local row of [spec] has the natural row id [sid].
  Future<bool> _reinserted(SqliteSyncTxn txn, TableSpec spec, String sid) async {
    final rows = await txn.t.rawQuery('SELECT * FROM ${spec.table} WHERE sync_id = ? OR sync_id IS NULL', [sid]);
    for (final r in rows) {
      if (r['sync_id'] == sid) return true;
      if (await txn.codec.naturalIdOf(txn.t, spec.table, r) == sid) {
        // Give the new row its id now, so a later delete of it (sealed in
        // another chunk or seal) still carries the id.
        await txn.codec.syncIdOf(txn.t, spec.table, r['id']);
        return true;
      }
    }
    return false;
  }

  Future<int> _delete(SqliteSyncTxn txn, TableSpec spec, String sid) async {
    final meta = await txn.getMeta(spec.table, sid);
    if (meta == null || !meta.live) return 0;
    if (spec.cls == SyncClass.append) {
      // Facts are never deleted by sync (contract 5.4).
      await txn.log('warn', 'append_delete_ignored', spec.table);
      return 0;
    }
    await engine.recordLocal(txn, table: spec.table, row: sid, kind: OpKind.delete);
    return 1;
  }

  static bool _same(Object? a, Object? b) {
    if (a is num && b is num) return a.toDouble() == b.toDouble();
    if (a == null || b == null) return a == b;
    return Canonical.encodeString(a) == Canonical.encodeString(b);
  }

  /// Unique columns hold the displayed value after a collision; the wire
  /// carries the issued (base) value (contract 5.3).
  Map<String, Object?> _baseValues(TableSpec spec, String sid, RowMeta? meta, Map<String, Object?> wire) {
    for (final u in spec.uniques) {
      final b = meta?.ub[u.column];
      final base = b == null ? null : b[1];
      if (base == null) continue;
      final shown = wire[u.column];
      final placeholder = switch (u.strategy) {
        UniqueStrategy.suffix => '$base~${sid.substring(0, 6)}',
        UniqueStrategy.clear => null,
      };
      if (shown == placeholder) wire[u.column] = base;
    }
    return wire;
  }

  Future<int> _master(SqliteSyncTxn txn, TableSpec spec, String sid, Map<String, Object?> row) async {
    final meta = await txn.getMeta(spec.table, sid);
    final wire = _baseValues(spec, sid, meta, await txn.codec.headerToWire(txn.t, spec, row));
    if (meta == null || meta.ins == null) {
      if (meta?.del != null) return 0;
      await engine.recordLocal(txn, table: spec.table, row: sid, kind: OpKind.insert, patch: {'f': wire});
      return 1;
    }
    if (!meta.live) return 0;
    final diff = <String, Object?>{
      for (final e in wire.entries)
        if (!meta.fv.containsKey(e.key) || !_same(meta.fv[e.key], e.value)) e.key: e.value,
    };
    if (diff.isEmpty) return 0;
    await engine.recordLocal(txn, table: spec.table, row: sid, kind: OpKind.update, patch: {'f': diff});
    return 1;
  }

  Future<Aggregate> _aggregate(SqliteSyncTxn txn, TableSpec spec, String sid, RowMeta? meta, Map<String, Object?> row) async {
    final fields = _baseValues(spec, sid, meta, await txn.codec.headerToWire(txn.t, spec, row));
    final children = <String, List<Map<String, Object?>>>{};
    for (final c in spec.children) {
      children[c.table] = await txn.codec.childrenToWire(txn.t, spec, c, row['id']!);
    }
    return Aggregate(fields, children);
  }

  /// Canonical form for comparing a local aggregate with the head revision.
  static String _canon(Aggregate a, Aggregate? head) {
    final f = Map<String, Object?>.of(a.fields);
    final hs = head?.fields['status'];
    // Payment-driven status is re-derived on every device (contract 1.3).
    if (_paymentStatuses.contains(f['status']) && _paymentStatuses.contains(hs)) {
      f['status'] = hs;
    }
    final c = <String, Object?>{
      for (final e in a.children.entries)
        if (e.value.isNotEmpty)
          e.key: (List<Map<String, Object?>>.of(e.value)
            ..sort((x, y) => '${x['id']}'.compareTo('${y['id']}'))),
    };
    return Canonical.encodeString({'c': c, 'f': f});
  }

  Future<int> _ledger(SqliteSyncTxn txn, TableSpec spec, String sid, Map<String, Object?> row) async {
    final meta = await txn.getMeta(spec.table, sid);
    if (meta?.del != null) return 0;
    final agg = await _aggregate(txn, spec, sid, meta, row);
    var made = 0;
    if (meta == null || meta.ins == null || meta.head == null) {
      await engine.recordLocal(txn, table: spec.table, row: sid, kind: OpKind.insert, patch: agg.toPatch());
      made = 1;
    } else {
      final head = await txn.getOp(OpId.parse(meta.head!));
      final headAgg = head == null ? null : Aggregate(head.fields, head.children);
      if (headAgg == null || _canon(agg, headAgg) != _canon(headAgg, headAgg)) {
        await engine.reviseLedger(txn, spec.table, sid, agg);
        made = 1;
      }
    }
    if (spec.table == 'documents') {
      // The movements of this device must be the ones every receiver
      // derives from the same revision (contract 5.2).
      final id = row['id'] as int;
      final changed = await SyncStockWriter.syncDocument(txn.t, id);
      if (changed.isNotEmpty) {
        txn.products.addAll(changed);
        txn.journal = true;
      }
      txn.documents.add(id);
    }
    return made;
  }

  Future<int> _append(SqliteSyncTxn txn, TableSpec spec, String sid, Map<String, Object?> row) async {
    final meta = await txn.getMeta(spec.table, sid);
    if (meta != null && meta.ins != null) return 0;
    final agg = await _aggregate(txn, spec, sid, meta, row);
    await engine.recordLocal(txn, table: spec.table, row: sid, kind: OpKind.insert, patch: agg.toPatch());
    if (spec.table == 'stock_movements' && row['product_id'] is int) {
      txn.products.add(row['product_id'] as int);
    }
    if (spec.table == 'document_payments') {
      for (final k in const ['document_id', 'receipt_document_id']) {
        if (row[k] is int) txn.documents.add(row[k] as int);
      }
    }
    return 1;
  }
}
