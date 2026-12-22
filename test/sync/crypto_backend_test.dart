// The Android sync crypto backend (lib/sync/sync_crypto.dart): known-answer
// self-test against conformance/crypto.json, large XChaCha20-Poly1305 work
// moved to an isolate with byte-identical results, tampering still caught.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';
import 'package:warqatek/sync/sync_crypto.dart';

void main() {
  late Cryptography saved;
  setUp(() => saved = Cryptography.instance);
  tearDown(() => Cryptography.instance = saved);

  test('self-test passes on the Dart backend and the app backend', () async {
    Cryptography.instance = DartCryptography.defaultInstance;
    expect(await SyncCrypto.selfTest(), isTrue);
    Cryptography.instance = SyncCryptography();
    expect(await SyncCrypto.selfTest(), isTrue);
  });

  test('self-test fails closed when a primitive disagrees with the vectors', () async {
    Cryptography.instance = _BrokenEd25519();
    expect(await SyncCrypto.selfTest(), isFalse);
  });

  test('install keeps the app backend when it matches', () async {
    await SyncCrypto.install();
    expect(SyncCrypto.nativeVerified, isTrue);
    expect(Cryptography.instance, isA<SyncCryptography>());
  });

  test('large envelopes are sealed in an isolate, same bytes, tamper caught', () async {
    Cryptography.instance = SyncCryptography();
    final v = jsonDecode(File('test/sync/conformance/crypto.json').readAsStringSync()) as Map<String, dynamic>;
    final x = v['xchacha20poly1305'] as Map<String, dynamic>;
    final key = hexDecode(x['key_hex'] as String);
    final nonce = hexDecode(x['nonce_hex'] as String);
    // Small vector: inline, exact bytes.
    expect(hexEncode(await Prims.xSeal(key, nonce, utf8Bytes(x['plain_utf8'] as String), utf8Bytes(x['aad_utf8'] as String))), x['sealed_hex']);
    // Large message: offloaded, identical to the inline Dart result.
    final big = Uint8List.fromList(List.generate(300 * 1024, (i) => i * 7 & 0xff));
    final before = IsolateXchacha20.offloaded;
    final sealed = await Prims.xSeal(key, nonce, big, utf8Bytes('hdr'));
    expect(IsolateXchacha20.offloaded, before + 1);
    final ref = await const DartXchacha20.poly1305Aead().encrypt(big, secretKey: SecretKey(key), nonce: nonce, aad: utf8Bytes('hdr'));
    expect(sealed, [...ref.cipherText, ...ref.mac.bytes]);
    expect(await Prims.xOpen(key, nonce, sealed, utf8Bytes('hdr')), big);
    final bad = Uint8List.fromList(sealed)..[1000] ^= 1;
    await expectLater(Prims.xOpen(key, nonce, bad, utf8Bytes('hdr')), throwsA(isA<SyncException>()));
    // A whole snapshot-sized envelope round-trips through the package.
    final me = await DeviceIdentity.generate();
    final gk = GroupKey.generate(0);
    final env = await SealedEnvelope.seal(
      type: EnvelopeType.snapshot,
      group: 'c' * 32,
      key: gk,
      replica: 'd' * 32,
      seq: 1,
      author: me,
      plain: {'blob': Uint8List(2 * 1024 * 1024)},
    );
    expect(await env.verifySignature(me.signPublic), isTrue);
    expect(((await env.open(gk)) as Map)['blob'], hasLength(2 * 1024 * 1024));
  });
}

/// Ed25519 that answers with a wrong public key.
class _BrokenEd25519 extends DartCryptography {
  @override
  Ed25519 ed25519() => _Wrong();
}

class _Wrong extends DartEd25519 {
  @override
  Future<SimpleKeyPair> newKeyPairFromSeed(List<int> seed) =>
      super.newKeyPairFromSeed([...seed.reversed]);
}
