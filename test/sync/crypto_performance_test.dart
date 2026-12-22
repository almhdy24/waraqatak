// Contract 6.1 on Windows: cryptography_flutter has no Windows backend, so
// package:cryptography runs its pure Dart implementation. This measures it
// on the CI runner (debug JIT, slower than the release AOT build) and fails
// only far above what a sync session needs.
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';

void main() {
  test('Ed25519, XChaCha20-Poly1305 and envelopes are fast enough', () async {
    // ignore: avoid_print
    print('cryptography backend: ${Cryptography.instance.runtimeType}');
    final me = await DeviceIdentity.generate();
    final key = GroupKey.generate(0);
    final group = SyncIds.random();
    final replica = SyncIds.random();

    final sw = Stopwatch()..start();
    for (var i = 0; i < 200; i++) {
      final m = Uint8List(200)..[0] = i;
      final sig = await me.sign(m);
      expect(await Prims.verify(m, sig, me.signPublic), isTrue);
    }
    final signMs = sw.elapsedMilliseconds;

    sw.reset();
    final big = Uint8List(1024 * 1024);
    final k = randomBytes(32);
    for (var i = 0; i < 4; i++) {
      final n = randomBytes(24);
      final c = await Prims.xSeal(k, n, big, const []);
      expect((await Prims.xOpen(k, n, c, const [])).length, big.length);
    }
    final aeadMs = sw.elapsedMilliseconds;

    // 100 batches of 50 ops each, roughly a busy shop's week.
    sw.reset();
    final ops = [
      for (var i = 0; i < 50; i++)
        {'c': i + 1, 'f': {'name': 'Item $i', 'sale_price': 100.5 + i}},
    ];
    for (var s = 1; s <= 100; s++) {
      final env = await SealedEnvelope.seal(
        type: EnvelopeType.batch,
        group: group,
        key: key,
        replica: replica,
        seq: s,
        author: me,
        plain: {'d': me.deviceId, 'o': ops, 'r': replica, 's': s},
      );
      final back = SealedEnvelope.decode(env.encode());
      expect(await back.verifySignature(me.signPublic), isTrue);
      await back.open(key);
    }
    final envMs = sw.elapsedMilliseconds;
    // ignore: avoid_print
    print('200 sign+verify: $signMs ms; 4 x 1 MiB seal+open: $aeadMs ms; 100 batches: $envMs ms');
    expect(signMs, lessThan(60000));
    expect(aeadMs, lessThan(60000));
    expect(envMs, lessThan(120000));
  }, timeout: const Timeout(Duration(minutes: 6)));
}
