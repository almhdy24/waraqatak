// Derived-value parity between two SQLite devices (contract 5.7, 15.3):
// stock, average cost, paid/remaining/status, journal parity, unique
// numbers and no lost money rows, checked on BOTH devices after every
// scenario. App writes go through the app's own services.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/services/accounting/budget_service.dart';
import 'package:warqatek/services/backup_service.dart';

import 'support/sync_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Side pc;
  late Side phone;

  setUpAll(() async {
    await initSyncTests();
    BackupService.safetyBackupOverride = () async => 'test-safety-backup';
  });

  setUp(() async {
    root = Directory.systemTemp.createTempSync('sync-parity-');
    pc = await Side.create(root, 'pc', platform: 'windows');
    phone = await Side.create(root, 'phone');
    await seedShop(pc);
    await pc.found();
    await pair(pc, phone);
    await settle(phone, pc);
  });

  tearDown(() async {
    BackupService.beforeRestoreHook = null;
    BackupService.afterRestoreHook = null;
    await phone.close();
    await pc.close();
    DatabaseHelper.documentSeries = null;
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows may hold the file for a moment; the temp dir is discarded.
    }
  });

  test('join: the phone imports the PC state from a snapshot', () async {
    final n = (await phone.db.rawQuery("SELECT COUNT(*) AS n FROM documents WHERE type = 'invoice'")).first['n'];
    expect(n, 6);
    expect(await phone.engine.series(), isNotNull);
    expect(await phone.engine.series(), isNot(await pc.engine.series()));
    await expectParity([pc, phone], reason: 'join');
  });

  test('concurrent edits on both sides (different documents)', () async {
    final r = Random(11);
    await pc.act(() async {
      await sell(r);
      await sell(r);
    });
    await phone.act(() async {
      await sell(r);
      final ids = await productIds();
      await adjust(ids[1], -2);
    });
    await settle(phone, pc);
    await expectParity([pc, phone], reason: 'concurrent');
    // Series numbering: new numbers carry the device series (5.3).
    final s = await phone.engine.series();
    final mine = await phone.db.rawQuery(
      "SELECT document_number FROM documents WHERE document_number LIKE 'INV-$s-%'",
    );
    expect(mine, isNotEmpty);
  });

  test('offline period: many changes on both, then one sync', () async {
    final r = Random(23);
    for (var i = 0; i < 6; i++) {
      await pc.act(() => sell(r));
      await phone.act(() => sell(r));
    }
    await pc.act(() async {
      final ids = await productIds();
      await adjust(ids[2], 5);
    });
    await settle(phone, pc);
    await expectParity([pc, phone], reason: 'offline');
  });

  test('the same invoice edited on both: one winner, one conflict copy', () async {
    final doc = await pc.act(() async => (await invoiceIds()).first);
    final docSync = (await pc.db.rawQuery('SELECT sync_id FROM documents WHERE id = ?', [doc])).first['sync_id'] as String;
    final phoneDoc = (await phone.db.rawQuery('SELECT id FROM documents WHERE sync_id = ?', [docSync])).first['id'] as int;
    await pc.act(() => editQuantity(doc, 3));
    await phone.act(() => editQuantity(phoneDoc, 2));
    await settle(phone, pc);
    await expectParity([pc, phone], reason: 'same invoice');
    for (final s in [pc, phone]) {
      final c = await s.engine.conflicts();
      expect(c.where((x) => x.kind == ConflictKinds.concurrentEdit && x.row == docSync), hasLength(1), reason: s.name);
    }
  });

  test('payments on both sides of the same invoice add up', () async {
    final doc = await pc.act(() async => (await invoiceIds())[1]);
    final docSync = (await pc.db.rawQuery('SELECT sync_id FROM documents WHERE id = ?', [doc])).first['sync_id'] as String;
    final phoneDoc = (await phone.db.rawQuery('SELECT id FROM documents WHERE sync_id = ?', [docSync])).first['id'] as int;
    final before = (await pc.db.rawQuery('SELECT paid FROM documents WHERE id = ?', [doc])).first['paid'] as num;
    await pc.act(() => pay(doc, 20));
    await phone.act(() => pay(phoneDoc, 30));
    await settle(phone, pc);
    await expectParity([pc, phone], reason: 'payments');
    for (final s in [pc, phone]) {
      final paid = (await s.db.rawQuery('SELECT paid FROM documents WHERE sync_id = ?', [docSync])).first['paid'] as num;
      expect(paid, closeTo(before + 50, 1e-6), reason: s.name);
    }
  });

  test('stock movements on both sides of the same product', () async {
    final pid = await pc.act(() async => (await productIds()).first);
    final psync = (await pc.db.rawQuery('SELECT sync_id FROM products WHERE id = ?', [pid])).first['sync_id'] as String;
    final phonePid = (await phone.db.rawQuery('SELECT id FROM products WHERE sync_id = ?', [psync])).first['id'] as int;
    final before = (await pc.db.rawQuery('SELECT stock_quantity FROM products WHERE id = ?', [pid])).first['stock_quantity'] as num;
    await pc.act(() => adjust(pid, -3));
    await phone.act(() => adjust(phonePid, 7));
    await settle(phone, pc);
    await expectParity([pc, phone], reason: 'stock both');
    for (final s in [pc, phone]) {
      final q = (await s.db.rawQuery('SELECT stock_quantity FROM products WHERE sync_id = ?', [psync])).first['stock_quantity'] as num;
      expect(q, closeTo(before + 4, 1e-6), reason: s.name);
    }
  });

  test('overselling offline: exact deltas, negative stock shown on both', () async {
    final r = Random(5);
    await phone.act(() => sell(r, oversell: true));
    await settle(phone, pc);
    await expectParity([pc, phone], reason: 'oversell');
    final negative = await pc.db.rawQuery("SELECT 1 FROM products WHERE type = 'product' AND stock_quantity < 0");
    expect(negative, isNotEmpty);
  });

  test('backup restore on the phone: new identity, full resync, unsent change kept', () async {
    final oldReplica = phone.engine.replica;
    final backup = await phone.act(() => BackupService.buildBackupJsonForTest());
    BackupService.beforeRestoreHook = () => phone.sealer.sealDirty().then((_) {});
    BackupService.afterRestoreHook = () async {
      await phone.engine.onBackupRestored();
      await phone.db.delete('sync_dirty');
    };
    // A change made after the backup and never sent before the restore.
    final r = Random(7);
    final unsent = await phone.act(() => sell(r));
    final unsentNumber = await phone.act(() async =>
        (await (await h.database).rawQuery('SELECT document_number FROM documents WHERE id = ?', [unsent])).first['document_number']);
    await phone.act(() => BackupService.restoreFromJsonMap(
          jsonDecode(backup) as Map<String, dynamic>,
          createSafetyBackup: false,
        ));
    expect(phone.engine.replica, isNot(oldReplica));
    expect(await phone.engine.needsSnapshot(), isTrue);
    await settle(phone, pc);
    expect(await phone.engine.needsSnapshot(), isFalse);
    await expectParity([pc, phone], reason: 'restore');
    // The change typed before the restore reached the group (2.6).
    final docs = await pc.db.rawQuery("SELECT 1 FROM documents WHERE type = 'invoice' AND document_number = ?", [unsentNumber]);
    expect(docs, hasLength(1));
    // The new replica numbers with its own series.
    expect(await phone.engine.series(), isNotNull);
  });

  test('unlink, refused session, then relink with a new identity', () async {
    final r = Random(9);
    final oldDevice = phone.engine.deviceId;
    await pc.engine.revokeDevice(oldDevice);
    await pc.engine.seal();
    // The phone keeps working offline; its later changes are refused.
    await phone.act(() => sell(r));
    await expectLater(
      syncOnce(phone, pc),
      throwsA(isA<SyncException>().having((e) => e.code, 'code', SyncErrorCodes.deviceRevoked)),
    );
    expect((await pc.engine.roster())[oldDevice]!.isRevoked, isTrue);
    // Relink: new device key, the group's data replaces the phone's.
    await phone.leaveAndForget();
    expect(phone.engine.deviceId, isNot(oldDevice));
    await pair(pc, phone);
    await settle(phone, pc);
    await pc.act(() => sell(r));
    await settle(phone, pc);
    await expectParity([pc, phone], reason: 'relink');
  });

  test('budget rewrite (delete + insert of natural keys) stays on both devices', () async {
    Future<List<Map<String, Object?>>> lines(Side s) => s.db.rawQuery(
          'SELECT sync_id, year, account_code, month, amount_minor FROM budget_lines ORDER BY sync_id',
        );
    await pc.act(() => BudgetService.setMonthly(2026, '4100', List.generate(12, (i) => 100.0 + i)));
    await settle(phone, pc);
    await pc.act(() => BudgetService.setMonthly(2026, '4100', List.generate(12, (i) => 300.0 + i)));
    await settle(phone, pc);
    await phone.act(() => BudgetService.setMonthly(2026, '4100', List.generate(12, (i) => 500.0 + i)));
    await settle(phone, pc);
    await expectParity([pc, phone], reason: 'budget rewrite');
    final onPc = await lines(pc);
    expect(onPc, hasLength(12));
    expect(await lines(phone), onPc);
    expect(onPc.map((r) => r['amount_minor']).toSet(), {for (var i = 0; i < 12; i++) (500 + i) * 100});
    for (final s in [pc, phone]) {
      final dead = (await s.engine.conflicts()).where((c) => c.table == 'budget_lines');
      expect(dead, isEmpty, reason: '${s.name}: no update-after-delete on budget lines');
    }
  });

  for (final seed in [101, 202, 303]) {
    test('randomized mixed workload, seed $seed', () async {
      final r = Random(seed);
      for (var round = 0; round < 4; round++) {
        for (var i = 0; i < 4; i++) {
          final side = r.nextBool() ? pc : phone;
          await side.act(() async {
            switch (r.nextInt(5)) {
              case 0:
              case 1:
                await sell(r);
              case 2:
                final ids = await invoiceIds();
                await pay(ids[r.nextInt(ids.length)], 5.0 + r.nextInt(20));
              case 3:
                final ids = await productIds();
                await adjust(ids[r.nextInt(ids.length)], (r.nextInt(9) - 4).toDouble());
              default:
                final ids = await invoiceIds();
                await editQuantity(ids[r.nextInt(ids.length)], 1.0 + r.nextInt(4));
            }
          });
        }
        if (r.nextBool()) await settle(phone, pc);
      }
      await settle(phone, pc);
      await expectParity([pc, phone], reason: 'seed $seed');
    }, timeout: const Timeout(Duration(minutes: 8)));
  }
}
