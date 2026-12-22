import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:cryptography_flutter/cryptography_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart' show DeviceIdentity, hexDecode, hexEncode, utf8Bytes;

/// Crypto backend for device sync on Android (ANDROID_SYNC_NOTES.md).
///
/// * Ed25519, X25519, ChaCha20-Poly1305 (LAN frames) and AES-GCM run in
///   the platform (cryptography_flutter), off the UI thread.
/// * XChaCha20-Poly1305 (every batch and snapshot, up to 64 MiB) has no
///   platform implementation; large messages are sealed and opened in a
///   background isolate with the same pure-Dart code, so the UI never
///   stalls. Small ones stay inline (the isolate hop costs more).
/// * HKDF-SHA256 is tiny and stays inline.
///
/// The vendored package is not changed: it asks `Cryptography.instance`.
class SyncCryptography extends FlutterCryptography {
  SyncCryptography({super.random});

  @override
  Xchacha20 xchacha20Poly1305Aead() => IsolateXchacha20();
}

/// Pure-Dart XChaCha20-Poly1305 that moves large inputs to an isolate.
class IsolateXchacha20 extends DartXchacha20 {
  IsolateXchacha20() : super(macAlgorithm: DartXchacha20.poly1305AeadMacAlgorithm);

  /// Below this many bytes the work stays on the calling isolate.
  static int threshold = 32 * 1024;

  /// Counts isolate hops (tests).
  @visibleForTesting
  static int offloaded = 0;

  @override
  Future<SecretBox> encrypt(
    List<int> clearText, {
    required SecretKey secretKey,
    List<int>? nonce,
    List<int> aad = const <int>[],
    int keyStreamIndex = 0,
    int? chunkSize,
    Uint8List? possibleBuffer,
  }) async {
    if (clearText.length < threshold || keyStreamIndex != 0) {
      return super.encrypt(
        clearText,
        secretKey: secretKey,
        nonce: nonce,
        aad: aad,
        keyStreamIndex: keyStreamIndex,
        chunkSize: chunkSize,
        possibleBuffer: possibleBuffer,
      );
    }
    final key = Uint8List.fromList(await secretKey.extractBytes());
    final n = Uint8List.fromList(nonce ?? newNonce());
    final plain = Uint8List.fromList(clearText);
    final a = Uint8List.fromList(aad);
    offloaded++;
    final (c, m) = await Isolate.run(() async {
      final box = await const DartXchacha20.poly1305Aead().encrypt(plain, secretKey: SecretKey(key), nonce: n, aad: a);
      return (Uint8List.fromList(box.cipherText), Uint8List.fromList(box.mac.bytes));
    });
    return SecretBox(c, nonce: n, mac: Mac(m));
  }

  @override
  Future<List<int>> decrypt(
    SecretBox secretBox, {
    required SecretKey secretKey,
    List<int> aad = const <int>[],
    int keyStreamIndex = 0,
    int? chunkSize,
    Uint8List? possibleBuffer,
  }) async {
    if (secretBox.cipherText.length < threshold || keyStreamIndex != 0) {
      return super.decrypt(
        secretBox,
        secretKey: secretKey,
        aad: aad,
        keyStreamIndex: keyStreamIndex,
        chunkSize: chunkSize,
        possibleBuffer: possibleBuffer,
      );
    }
    final key = Uint8List.fromList(await secretKey.extractBytes());
    final c = Uint8List.fromList(secretBox.cipherText);
    final n = Uint8List.fromList(secretBox.nonce);
    final m = Uint8List.fromList(secretBox.mac.bytes);
    final a = Uint8List.fromList(aad);
    offloaded++;
    // A wrong key or tampered bytes throw SecretBoxAuthenticationError in
    // the isolate; Isolate.run rethrows it here unchanged.
    return Isolate.run(() async => Uint8List.fromList(await const DartXchacha20.poly1305Aead()
        .decrypt(SecretBox(c, nonce: n, mac: Mac(m)), secretKey: SecretKey(key), aad: a)));
  }
}

/// Installs the sync backend and checks it against the contract's vectors
/// (conformance/crypto.json). On any mismatch the pure-Dart backend (with
/// the same isolate offloading) is used instead, so two devices never
/// disagree because of a platform implementation.
abstract final class SyncCrypto {
  static bool? _ok;

  /// Result of the last self-test (null before it ran).
  static bool? get nativeVerified => _ok;

  /// Name of the first check that failed (diagnostics, no values).
  static String? lastFailure;

  /// Must run before the sync package encrypts or signs anything: the
  /// package keeps the algorithm objects it first gets from
  /// `Cryptography.instance`.
  static Future<void> install() async {
    final candidate = SyncCryptography();
    _ok = await selfTest(candidate);
    Cryptography.instance = _ok == true ? candidate : _DartWithIsolate();
    if (_ok != true) {
      debugPrint('[sync] platform crypto differs from the vectors at $lastFailure; using Dart');
    }
  }

  /// Known-answer tests on [c] alone (it is not installed while testing).
  static Future<bool> selfTest(Cryptography c) async {
    var step = 'start';
    try {
      step = 'ed25519 key';
      final ed = c.ed25519();
      final signKp = await ed.newKeyPairFromSeed(hexDecode('0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20'));
      final signPub = (await signKp.extractPublicKey()).bytes;
      if (hexEncode(signPub) != '79b5562e8fe654f94078b112e8a98ba7901f853ae695bed7e0e3910bad049664') return _fail(step);
      if (DeviceIdentity.deviceIdFor(signPub) != '6c30a80e831c0bee93c01aafdb273174') return _fail('device id');
      step = 'ed25519 sign';
      final msg = utf8Bytes('waraqatak self-test');
      final sig = await ed.sign(msg, keyPair: signKp);
      if (!await ed.verify(msg, signature: sig)) return _fail(step);
      final forged = Uint8List.fromList(msg)..[0] ^= 1;
      if (await ed.verify(forged, signature: sig)) return _fail('ed25519 forged');
      step = 'x25519 key';
      final x = c.x25519();
      final kxKp = await x.newKeyPairFromSeed(hexDecode('2122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f40'));
      final kxPub = await kxKp.extractPublicKey();
      if (hexEncode(kxPub.bytes) != '5869aff450549732cbaaed5e5df9b30a6da31cb0e5742bad5ad4a1a768f1a67b') return _fail(step);
      step = 'x25519 shared';
      final other = await x.newKeyPairFromSeed(Uint8List(32)..[0] = 9);
      final s1 = await (await x.sharedSecretKey(keyPair: kxKp, remotePublicKey: await other.extractPublicKey())).extractBytes();
      final s2 = await (await x.sharedSecretKey(keyPair: other, remotePublicKey: kxPub)).extractBytes();
      if (hexEncode(s1) != hexEncode(s2)) return _fail(step);
      step = 'hkdf batch key';
      final epoch = Uint8List(4)..buffer.asByteData().setUint32(0, 3);
      // HKDF has no platform implementation: the package always builds it
      // from the global factories, so check exactly that path.
      final bk = await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
        secretKey: SecretKey(hexDecode('404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f')),
        nonce: utf8Bytes('waraqatak-sync/v1/batch'),
        info: [...hexDecode('c8c9cacbcccdcecfd0d1d2d3d4d5d6d7'), ...epoch],
      );
      if (hexEncode(await bk.extractBytes()) != 'aa58cdb7820e91157e3ece78aa07f92c5d00146ab07e51cb9873a20d279a98c2') {
        return _fail(step);
      }
      step = 'xchacha20 vector';
      final aead = c.xchacha20Poly1305Aead();
      final key = SecretKey(hexDecode('0a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20212223242526272829'));
      final nonce = hexDecode('32333435363738393a3b3c3d3e3f40414243444546474849');
      final box = await aead.encrypt(utf8Bytes('plain text'), secretKey: key, nonce: nonce, aad: utf8Bytes('aad'));
      if (hexEncode([...box.cipherText, ...box.mac.bytes]) != '07bc88c61a2f5a543faf2730c5659b29f97f755966e5668ec242') {
        return _fail(step);
      }
      step = 'xchacha20 large';
      final big = Uint8List(IsolateXchacha20.threshold + 1000)..fillRange(0, 10, 7);
      final a = await aead.encrypt(big, secretKey: key, nonce: nonce);
      final b = await const DartXchacha20.poly1305Aead().encrypt(big, secretKey: key, nonce: nonce);
      if (hexEncode([...a.cipherText, ...a.mac.bytes]) != hexEncode([...b.cipherText, ...b.mac.bytes])) return _fail(step);
      if ((await aead.decrypt(a, secretKey: key)).length != big.length) return _fail('xchacha20 open');
      step = 'chacha20 lan';
      final lan = c.chacha20Poly1305Aead();
      final lanRef = await const DartChacha20.poly1305Aead().encrypt(big, secretKey: key, nonce: nonce.sublist(0, 12));
      final lanBox = await lan.encrypt(big, secretKey: key, nonce: nonce.sublist(0, 12));
      if (hexEncode([...lanBox.cipherText, ...lanBox.mac.bytes]) != hexEncode([...lanRef.cipherText, ...lanRef.mac.bytes])) {
        return _fail(step);
      }
      lastFailure = null;
      return true;
    } on Object catch (e) {
      return _fail('$step (${e.runtimeType})');
    }
  }

  static bool _fail(String step) {
    lastFailure = step;
    return false;
  }
}

class _DartWithIsolate extends DartCryptography {
  @override
  Xchacha20 xchacha20Poly1305Aead() => IsolateXchacha20();
}
