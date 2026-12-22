// Cross-app interop fixtures (contract 15.5). A fixed scenario between a PC
// and a phone, both running the app's store, produces:
//   * throwaway TEST keys (never a real device's),
//   * the PC's sealed snapshot taken right after founding,
//   * every sealed batch after it,
//   * the derived values every app must reach after applying them.
// A fresh third store replays the files and must reach exactly those values.
// Set INTEROP_WRITE=1 to (re)write docs/interop-fixtures/android_rc2.json;
// otherwise the committed file is replayed when present, and the scenario
// is generated and replayed in memory either way.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/services/accounting/journal_backfill_service.dart';
import 'package:warqatek/services/backup_service.dart';

import 'support/sync_harness.dart';

const fixturePath = 'docs/interop-fixtures/android_rc2.json';

Future<Map<String, Object?>> derivedValues(Side s) async {
  final products = <String, Object?>{
    for (final r in await s.db.rawQuery(
      "SELECT sync_id, stock_quantity, average_cost, cost_status FROM products WHERE sync_id IS NOT NULL AND type = 'product' ORDER BY sync_id",
    ))
      r['sync_id'] as String: [_r(r['stock_quantity']), r['average_cost'] == null ? null : _r(r['average_cost']), r['cost_status']],
  };
  final documents = <String, Object?>{
    for (final r in await s.db.rawQuery(
      'SELECT sync_id, type, document_number, paid, remaining, status FROM documents WHERE sync_id IS NOT NULL ORDER BY sync_id',
    ))
      r['sync_id'] as String: [r['type'], r['document_number'], _r(r['paid']), _r(r['remaining']), r['status']],
  };
  final journal = <String, Object?>{
    for (final r in await s.db.rawQuery(
      'SELECT account_code, SUM(debit_minor) - SUM(credit_minor) AS b FROM journal_lines GROUP BY account_code ORDER BY account_code',
    ))
      r['account_code'] as String: (r['b'] as num).toInt(),
  };
  return {'products': products, 'documents': documents, 'journal_balances_minor': journal};
}

double _r(Object? v) => ((v as num? ?? 0) * 10000).roundToDouble() / 10000;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initSyncTests();
    BackupService.safetyBackupOverride = () async => 'test-safety-backup';
  });

  Future<Map<String, Object?>> generate(Directory root) async {
    final pc = await Side.create(root, 'pc', platform: 'windows');
    final phone = await Side.create(root, 'phone');
    try {
      final r = Random(2026);
      await seedShop(pc, products: 5, invoices: 3);
      await pc.found();
      await pc.engine.seal();
      final snapshot = await pc.engine.makeSnapshot();
      final snapVector = await pc.engine.vector();
      await pair(pc, phone);
      await settle(phone, pc);
      // Both sides work: sales with payments, a stock count, a payment on
      // the other side's invoice, an edit, then sync.
      final inv = await phone.act(() => sell(r));
      await pc.act(() async {
        final ids = await productIds();
        await adjust(ids.first, 7);
      });
      await settle(phone, pc);
      await pc.act(() => pay(inv, 25));
      await phone.act(() => sell(r));
      await phone.act(() => editQuantity(inv, 3));
      await settle(phone, pc);
      await expectParity([pc, phone], reason: 'generator');
      final batches = await pc.engine.batchesFor(snapVector, limit: 10000);
      return {
        'description': 'Waraqatak Android interop fixture, contract v1.0.0-rc.2. TEST KEYS ONLY: '
            'generated for this file, never used by a real device. Replay: join with the keys '
            'and the inviter key, import the snapshot, receive the batches in order, then compare '
            'derived values (stock, average cost, paid/remaining/status, journal balances).',
        'contract': 'v1.0.0-rc.2',
        'group': pc.engine.group,
        'inviter_device': pc.engine.deviceId,
        'inviter_sign_public_hex': hexEncode(pc.engine.identity.signPublic),
        'test_keyring': [
          for (final k in pc.engine.keyring.all) {'epoch': k.epoch, 'key_hex': hexEncode(k.key)},
        ],
        'snapshot_b64u': b64uEncode(snapshot),
        'batches_b64u': [for (final b in batches) b64uEncode(b)],
        'expected': await derivedValues(pc),
      };
    } finally {
      await phone.close();
      await pc.close();
      DatabaseHelper.documentSeries = null;
    }
  }

  Future<void> replay(Directory root, Map<String, Object?> f) async {
    final other = await Side.create(root, 'replayer');
    try {
      await other.engine.joinGroup(
        groupId: f['group'] as String,
        keys: [
          for (final k in (f['test_keyring'] as List).cast<Map<String, dynamic>>())
            GroupKey(k['epoch'] as int, hexDecode(k['key_hex'] as String)),
        ],
        inviterDevice: f['inviter_device'] as String,
        inviterSignPublic: hexDecode(f['inviter_sign_public_hex'] as String),
        platform: 'android',
      );
      await other.db.delete('sync_dirty');
      await other.engine.importSnapshot(b64uDecode(f['snapshot_b64u'] as String));
      final batches = [for (final b in (f['batches_b64u'] as List).cast<String>()) b64uDecode(b)];
      // Pages like a session would receive them.
      for (var i = 0; i < batches.length; i += 20) {
        final page = batches.sublist(i, min(i + 20, batches.length));
        final rep = await other.engine.receive(List<Uint8List>.from(page));
        expect(rep.rejected, 0, reason: 'batch page $i: ${rep.problems}');
      }
      final got = await derivedValues(other);
      final want = (jsonDecode(jsonEncode(f['expected'])) as Map).cast<String, Object?>();
      expect(jsonDecode(jsonEncode(got)), want);
      await JournalBackfillService.verifyParity(executor: other.db);
    } finally {
      await other.close();
      DatabaseHelper.documentSeries = null;
    }
  }

  test('generated fixture replays on a fresh store to the same derived values', () async {
    final root = Directory.systemTemp.createTempSync('sync-interop-');
    final f = await generate(root);
    if (Platform.environment['INTEROP_WRITE'] == '1') {
      final out = File(fixturePath)..createSync(recursive: true);
      out.writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(f)}\n');
    }
    await replay(root, f);
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('the committed fixture still replays (a change in either app shows here)', () async {
    final file = File(fixturePath);
    if (!file.existsSync()) {
      // Not committed yet: the generator test above covers the round trip.
      expect(file.existsSync(), isFalse);
      return;
    }
    final root = Directory.systemTemp.createTempSync('sync-interop-file-');
    await replay(root, (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>());
  }, timeout: const Timeout(Duration(minutes: 10)));
}
