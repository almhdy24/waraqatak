// Two (or more) in-process devices, each a real SQLite database with the
// app schema, a SqliteSyncStore and an engine. App writes go through the
// app's own services: the DatabaseHelper singleton is pointed at the
// device that acts. Deterministic: callers pass a seeded Random.
import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/document_service.dart';
import 'package:warqatek/services/inventory_costing_service.dart';
import 'package:warqatek/services/product_service.dart';
import 'package:warqatek/sync/sqlite_sync_store.dart';
import 'package:warqatek/sync/sync_founding.dart';
import 'package:warqatek/sync/sync_sealer.dart';

final h = DatabaseHelper.instance;

Future<void> initSyncTests() async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
}

class Side {
  Side(this.name, this.dir, {this.platform = 'android'});

  final String name;
  final Directory dir;
  final String platform;
  late Database db;
  late SqliteSyncStore store;
  late SyncEngine engine;
  late SyncSealer sealer;
  MemorySecrets secrets = MemorySecrets();
  int Function()? clock;
  bool _open = false;

  static Side? _current;

  String get path => p.join(dir.path, 'warqatek_free.db');

  static Future<Side> create(Directory root, String name, {String platform = 'android'}) async {
    final d = Directory(p.join(root.path, name))..createSync(recursive: true);
    final s = Side(name, d, platform: platform);
    await s.openEngine();
    return s;
  }

  /// Points the app singleton at this device's file.
  Future<void> use() async {
    if (!identical(_current, this)) {
      await h.closeDatabase();
      await databaseFactory.setDatabasesPath(dir.path);
      await h.database;
      _current = this;
    }
    DatabaseHelper.documentSeries =
        _open && engine.isMember ? await engine.series() : null;
  }

  /// Runs an app action on this device.
  Future<T> act<T>(Future<T> Function() f) async {
    await use();
    return f();
  }

  Future<void> openEngine() async {
    await use();
    await JournalBackfillService.backfillIfNeeded();
    if (!_open) {
      db = await databaseFactory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          singleInstance: false,
          onConfigure: (d) => d.execute('PRAGMA foreign_keys = ON'),
        ),
      );
    }
    store = SqliteSyncStore(db);
    engine = await SyncEngine.open(
      store: store,
      secrets: secrets,
      schema: waraqatakSchemaV1,
      wallMillis: clock,
    );
    sealer = SyncSealer(engine, store);
    _open = true;
  }

  Future<void> close() async {
    if (_open) await db.close();
    _open = false;
    if (identical(_current, this)) {
      await h.closeDatabase();
      _current = null;
    }
  }

  /// Leaves the group like SyncService.leave: sync bookkeeping cleared, a
  /// new device key next time. Business data stays.
  Future<void> leaveAndForget() async {
    await db.transaction((t) async {
      for (final table in const [
        'sync_state',
        'sync_dirty',
        'sync_rows',
        'sync_unique',
        'sync_ops',
        'sync_batches',
        'sync_peers',
        'sync_conflicts',
      ]) {
        await t.delete(table);
      }
    });
    secrets = MemorySecrets();
    await openEngine();
  }

  Future<int> found() => foundGroup(
    engine: engine,
    store: store,
    sealer: sealer,
    name: name,
    platform: platform,
  );
}

/// Links [joiner] to [admin]'s group exactly like the QR flow (6.5).
Future<void> pair(Side admin, Side joiner) async {
  final now = DateTime.now().millisecondsSinceEpoch;
  final invite = PairingInvite.create(
    group: admin.engine.group!,
    inviter: admin.engine.identity,
    nowMs: now,
    relay: false,
  );
  final req = await PairingJoiner.buildRequest(
    invite.qr,
    joiner.engine.identity,
    name: joiner.name,
    platform: joiner.platform,
    nowMs: now,
  );
  final pending = await invite.handle(req, nowMs: now);
  expect(pending.code, await pairingCode(invite.qr, joiner.engine.identity.signPublic, admin.engine.identity.signPublic));
  await admin.engine.admitDevice(
    signPublic: pending.request.signPublic,
    kxPublic: pending.request.kxPublic,
    name: pending.request.name,
    platform: pending.request.platform,
  );
  final acc = await invite.accept(pending, admin.engine.keyring, nowMs: now);
  final keys = await PairingJoiner.openAccept(invite.qr, joiner.engine.identity, acc);
  await joiner.engine.joinGroup(
    groupId: admin.engine.group!,
    keys: keys,
    inviterDevice: admin.engine.deviceId,
    inviterSignPublic: admin.engine.identity.signPublic,
    platform: joiner.platform,
  );
  await joiner.db.delete('sync_dirty');
  await admin.engine.seal();
}

/// One session of [phone] against [pc] over the in-memory LAN channel
/// (the PC seals its own changes first, as its LAN hello does).
Future<SessionResult> syncOnce(Side phone, Side pc) async {
  await pc.sealer.sealDirty();
  await phone.sealer.sealDirty();
  final channel = DirectLanChannel(EnginePeerService(pc.engine), phone.engine.deviceId);
  return SyncSession(phone.engine, channel).run();
}

/// Sessions until both hold the same vector (at most [rounds]).
Future<void> settle(Side phone, Side pc, {int rounds = 4}) async {
  for (var i = 0; i < rounds; i++) {
    await syncOnce(phone, pc);
    final a = await phone.engine.vector();
    final b = await pc.engine.vector();
    final keys = {...a.keys, ...b.keys};
    if (keys.every((k) => (a[k] ?? 0) == (b[k] ?? 0))) return;
  }
  fail('vectors did not converge');
}

// ------------------------------------------------------------- app writes

Future<Business> business() async => (await h.getFirstBusiness())!;

Future<void> seedShop(Side s, {int products = 8, int invoices = 6}) => s.act(() async {
  await h.insertBusiness(
    const Business(
      name: 'متجر الاختبار',
      ownerName: 'مالك',
      phone: '0900000000',
      address: 'الخرطوم',
      currencyCode: 'SDG',
      taxRate: 0,
    ),
  );
  for (var i = 0; i < products; i++) {
    await ProductService.createProduct(
      name: 'صنف $i',
      barcode: 'BC-$i',
      salePrice: 100.0 + i * 10,
      purchasePrice: 60.0 + i * 5,
      stockQuantity: 40,
    );
  }
  final b = await business();
  final ids = await productIds();
  for (var i = 0; i < invoices; i++) {
    await DocumentService.createDocument(
      type: 'invoice',
      business: b,
      recipientName: 'عميل $i',
      items: [
        DocumentItemInput(description: 'بند', quantity: 1.0 + i % 3, price: 120, productId: ids[i % ids.length]),
      ],
      paid: i.isEven ? 60 : 0,
    );
  }
  await DocumentService.createDocument(
    type: 'purchase',
    business: b,
    recipientName: 'مورد',
    items: [DocumentItemInput(description: 'شراء', quantity: 10, price: 55, productId: ids.first)],
    paid: 550,
  );
});

Future<List<int>> productIds() async => [
  for (final r in await (await h.database).rawQuery(
    "SELECT id FROM products WHERE type = 'product' ORDER BY id",
  ))
    r['id'] as int,
];

Future<List<int>> invoiceIds() async => [
  for (final r in await (await h.database).rawQuery(
    "SELECT id FROM documents WHERE type = 'invoice' AND status != 'cancelled' ORDER BY id",
  ))
    r['id'] as int,
];

Future<int> sell(Random r, {bool oversell = false}) async {
  final ids = await productIds();
  return DocumentService.createDocument(
    type: 'invoice',
    business: await business(),
    recipientName: 'زبون',
    items: [
      DocumentItemInput(
        description: 'بيع',
        quantity: oversell ? 500 : 1.0 + r.nextInt(3),
        price: 100.0 + r.nextInt(50),
        productId: ids[r.nextInt(ids.length)],
      ),
    ],
    paid: r.nextBool() ? 50 : 0,
    strictStock: !oversell,
  );
}

Future<int> pay(int invoice, double amount) =>
    DocumentService.recordPayment(documentId: invoice, amount: amount, paymentMethod: 'cash');

Future<void> adjust(int product, double delta) async {
  final db = await h.database;
  await db.transaction(
    (t) => InventoryCostingService.onStockAdjusted(t, productId: product, delta: delta, reason: 'count'),
  );
}

/// Edits the first line quantity of [doc] through the app's edit path.
Future<void> editQuantity(int doc, double quantity) async {
  final db = await h.database;
  final d = (await db.rawQuery('SELECT * FROM documents WHERE id = ?', [doc])).first;
  final items = await db.rawQuery('SELECT * FROM document_items WHERE document_id = ? ORDER BY id', [doc]);
  await DocumentService.updateDocument(
    documentId: doc,
    type: d['type'] as String,
    business: await business(),
    recipientName: d['recipient_name'] as String?,
    items: [
      for (var i = 0; i < items.length; i++)
        DocumentItemInput(
          description: items[i]['description'] as String,
          quantity: i == 0 ? quantity : (items[i]['quantity'] as num).toDouble(),
          price: (items[i]['price'] as num).toDouble(),
          productId: items[i]['product_id'] as int?,
        ),
    ],
    paid: (d['paid'] as num).toDouble(),
    strictStock: false,
  );
}

// --------------------------------------------------------------- checks

Future<Map<String, List<Object?>>> keyed(Database db, String sql) async => {
  for (final r in await db.rawQuery(sql)) r.values.first as String: r.values.skip(1).toList(),
};

double _round(Object? v) => (((v as num?) ?? 0) * 1e6).roundToDouble() / 1e6;

/// Contract 5.7 on every pair of devices.
Future<void> expectParity(List<Side> sides, {String reason = ''}) async {
  final first = sides.first;
  final digest = await first.engine.digest();
  for (final s in sides) {
    final why = '$reason ${s.name}';
    // 1. Identical synced data and conflicts.
    expect(await s.engine.digest(), digest, reason: '$why digest');
    // 2. Stock = Σ movements; paid = Σ payments (recomputed from scratch).
    for (final r in await s.db.rawQuery(
      'SELECT p.id, p.stock_quantity AS s, (SELECT COALESCE(SUM(quantity), 0) '
      "FROM stock_movements m WHERE m.product_id = p.id) AS q FROM products p WHERE p.type = 'product'",
    )) {
      expect(_round(r['s']), _round(r['q']), reason: '$why stock of ${r['id']}');
    }
    for (final r in await s.db.rawQuery(
      'SELECT d.id, d.paid, (SELECT COALESCE(SUM(amount), 0) FROM document_payments x '
      "WHERE x.document_id = d.id) AS q FROM documents d WHERE d.type IN ('invoice', 'purchase')",
    )) {
      final q = (r['q'] as num).toDouble();
      expect(_round(r['paid']), _round(q < 0 ? 0 : q), reason: '$why paid of ${r['id']}');
    }
    // 4. Numbers unique per type.
    expect(
      await s.db.rawQuery('SELECT type, document_number FROM documents GROUP BY type, document_number HAVING COUNT(*) > 1'),
      isEmpty,
      reason: '$why duplicate numbers',
    );
    // 6. Journal parity (INV-18).
    await JournalBackfillService.verifyParity(executor: s.db);
  }
  // Derived values equal across devices, by row id.
  Future<Map<String, List<Object?>>> derived(Side s) async => {
    ...(await keyed(s.db,
            "SELECT sync_id, stock_quantity, average_cost, cost_status FROM products WHERE type = 'product' AND sync_id IS NOT NULL"))
        .map((k, v) => MapEntry('p$k', [_round(v[0]), v[1] == null ? null : _round(v[1]), v[2]])),
    ...(await keyed(s.db, 'SELECT sync_id, paid, remaining, status FROM documents WHERE sync_id IS NOT NULL'))
        .map((k, v) => MapEntry('d$k', [_round(v[0]), _round(v[1]), v[2]])),
  };
  final want = await derived(first);
  for (final s in sides.skip(1)) {
    expect(await derived(s), want, reason: '$reason ${s.name} derived values');
  }
  // 3. No money row or movement fact lost or doubled.
  Future<(int, double, int)> facts(Side s) async {
    final p = (await s.db.rawQuery('SELECT COUNT(*) AS n, COALESCE(SUM(amount), 0) AS a FROM document_payments')).first;
    final m = (await s.db.rawQuery('SELECT COUNT(*) AS n FROM stock_movements WHERE reference_document_id IS NULL')).first;
    return ((p['n'] as num).toInt(), _round(p['a']), (m['n'] as num).toInt());
  }

  final f = await facts(first);
  for (final s in sides.skip(1)) {
    expect(await facts(s), f, reason: '$reason ${s.name} facts');
  }
}
