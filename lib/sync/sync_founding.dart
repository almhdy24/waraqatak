import 'package:waraqatak_sync/waraqatak_sync.dart';

import 'sqlite_sync_store.dart';
import 'sync_derived.dart';
import 'sync_sealer.dart';
import 'sync_stock_writer.dart';

/// Founds a group on this device (contract 10.1, 2.3). The caller has made
/// the mandatory safety backup. Steps: refuse when invoice payments do not
/// explain their paid amounts (1.4); create the group; bring document
/// movements in line and add stock baseline facts (stock unchanged here);
/// turn every existing row into ops once; seal them into batches.
Future<int> foundGroup({
  required SyncEngine engine,
  required SqliteSyncStore store,
  required SyncSealer sealer,
  required String name,
  required String platform,
  void Function(int done, int total)? progress,
}) async {
  final mismatches = await SyncDerived.paidMismatches(store.db);
  if (mismatches > 0) throw SyncException('paid_mismatch', '$mismatches');
  if (!engine.isMember) await engine.createGroup(name: name, platform: platform);
  await store.run((txn) async {
    // Everything that exists becomes ops below; old marks are not needed.
    await txn.t.delete('sync_dirty');
    final written = await SyncStockWriter.baseline(txn.t, DateTime.now());
    if (written > 0) await txn.log('info', 'stock_baseline', '$written');
    txn.journal = true;
  });
  final ops = await sealer.sealEverything(progress: progress);
  await engine.seal();
  return ops;
}
