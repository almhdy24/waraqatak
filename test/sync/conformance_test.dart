// Every conformance vector of waraqatak-sync v1.0.0-rc.2 (contract 15.1)
// against the vendored package, plus the app's own migration SQL.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';

Object? _json(String name) =>
    jsonDecode(File('test/sync/conformance/$name').readAsStringSync());

Uint8List _seq(int start, int n) =>
    Uint8List.fromList([for (var i = 0; i < n; i++) (start + i) & 0xff]);

/// The same JSON shape the generator writes (lists, maps, ints, strings).
Object? _plain(Object? v) => jsonDecode(jsonEncode(v));

void main() {
  test('vector files are the pinned rc.2 copies', () {
    final sums = File('test/sync/conformance/SHA256SUMS').readAsLinesSync();
    expect(sums.length, 9);
    for (final line in sums) {
      final parts = line.split(RegExp(r'\s+'));
      final bytes = File('test/sync/conformance/${parts[1]}').readAsBytesSync();
      expect(c.sha256.convert(bytes).toString(), parts[0], reason: parts[1]);
    }
    expect(File('packages/waraqatak_sync/VENDORED_FROM.txt').readAsStringSync(),
        contains('470f0ca12d629cd7b5c64ba97ab96be837c06ea4'));
    expect(packageVersion, '1.0.0-rc.2');
  });

  group('canonical.json', () {
    final v = _json('canonical.json') as Map<String, Object?>;
    test('valid encodings round-trip byte for byte', () {
      for (final s in (v['valid'] as List).cast<String>()) {
        expect(Canonical.encodeString(Canonical.decodeString(s)), s, reason: s);
      }
    });
    test('invalid encodings are refused', () {
      for (final s in (v['invalid'] as List).cast<String>()) {
        expect(() => Canonical.decodeString(s), throwsA(anything), reason: s);
      }
    });
  });

  group('ids.json', () {
    final v = _json('ids.json') as Map<String, Object?>;
    test('natural ids', () {
      for (final n in (v['natural'] as List).cast<Map<String, Object?>>()) {
        expect(SyncIds.natural(n['table'] as String, n['key'] as String), n['id']);
      }
    });
    test('HLC text sorts like the value', () {
      final h = (v['hlc_sorted'] as List).cast<String>();
      final parsed = [for (final s in h) Hlc.parse(s)];
      for (var i = 1; i < parsed.length; i++) {
        expect(parsed[i - 1] < parsed[i], isTrue);
        expect(h[i - 1].compareTo(h[i]) < 0, isTrue);
        expect(parsed[i].toString(), h[i]);
      }
    });
    test('series candidates', () {
      for (final e in (v['series_candidates'] as Map<String, Object?>).entries) {
        expect(seriesCandidates(e.key).take(3).toList(), e.value);
      }
    });
  });

  group('crypto.json', () {
    final v = _json('crypto.json') as Map<String, Object?>;
    test('device keys and ids from seeds', () async {
      for (final d in (v['devices'] as List).cast<Map<String, Object?>>()) {
        final id = await DeviceIdentity.fromSeeds(
          hexDecode(d['sign_seed_hex'] as String),
          hexDecode(d['kx_seed_hex'] as String),
        );
        expect(hexEncode(id.signPublic), d['sign_public_hex']);
        expect(hexEncode(id.kxPublic), d['kx_public_hex']);
        expect(id.deviceId, d['device_id']);
      }
    });
    test('group key id and batch key', () async {
      final g = v['group_key'] as Map<String, Object?>;
      final key = GroupKey(g['epoch'] as int, hexDecode(g['key_hex'] as String));
      expect(key.keyId, g['key_id']);
      expect(hexEncode(await key.batchKey(g['group'] as String)), g['batch_key_hex']);
    });
    test('XChaCha20-Poly1305', () async {
      final x = v['xchacha20poly1305'] as Map<String, Object?>;
      final sealed = await Prims.xSeal(
        hexDecode(x['key_hex'] as String),
        hexDecode(x['nonce_hex'] as String),
        utf8.encode(x['plain_utf8'] as String),
        utf8.encode(x['aad_utf8'] as String),
      );
      expect(hexEncode(sealed), x['sealed_hex']);
      final open = await Prims.xOpen(
        hexDecode(x['key_hex'] as String),
        hexDecode(x['nonce_hex'] as String),
        sealed,
        utf8.encode(x['aad_utf8'] as String),
      );
      expect(utf8.decode(open), x['plain_utf8']);
    });
    test('signed envelope, hash, signature and tampered copy', () async {
      final e = v['envelope'] as Map<String, Object?>;
      final devices = (v['devices'] as List).cast<Map<String, Object?>>();
      final pub = hexDecode(devices[0]['sign_public_hex'] as String);
      final env = SealedEnvelope.decode(utf8.encode(e['canonical_utf8'] as String));
      expect(env.hash, e['hash']);
      expect(hexEncode(env.signedBytes()), e['signed_bytes_hex']);
      expect(await env.verifySignature(pub), e['signature_valid']);
      final tampered = SealedEnvelope.decode(utf8.encode(e['tampered_canonical_utf8'] as String));
      expect(await tampered.verifySignature(pub), e['tampered_signature_valid']);
      // Regenerating with the same seeds and nonce gives the same bytes.
      final alice = await DeviceIdentity.fromSeeds(_seq(1, 32), _seq(33, 32));
      final group = hexEncode(_seq(200, 16));
      final again = await SealedEnvelope.seal(
        type: EnvelopeType.batch,
        group: group,
        key: GroupKey(3, _seq(64, 32)),
        replica: hexEncode(_seq(150, 16)),
        seq: 7,
        author: alice,
        plain: {'d': alice.deviceId, 'o': <Object?>[], 'r': hexEncode(_seq(150, 16)), 's': 7},
        nonce: _seq(90, 24),
      );
      expect(utf8.decode(again.encode()), e['canonical_utf8']);
    });
    test('sealed box opens for the recipient only', () async {
      final s = v['sealed_box'] as Map<String, Object?>;
      final bob = await DeviceIdentity.fromSeeds(_seq(101, 32), _seq(133, 32));
      expect(bob.deviceId, s['recipient_device']);
      final box = asMap(Canonical.decodeString(s['box_canonical_utf8'] as String));
      final plain = await SealedBox.open(bob, box, context: s['context'] as String);
      expect(utf8.decode(plain), s['plain_utf8']);
      final alice = await DeviceIdentity.fromSeeds(_seq(1, 32), _seq(33, 32));
      await expectLater(
        SealedBox.open(alice, box, context: s['context'] as String),
        throwsA(isA<SyncException>()),
      );
    });
  });

  group('request_signing.json', () {
    final v = _json('request_signing.json') as Map<String, Object?>;
    test('string to sign, headers and verification', () async {
      final alice = await DeviceIdentity.fromSeeds(_seq(1, 32), _seq(33, 32));
      final headers = v['headers'] as Map<String, Object?>;
      final body = utf8.encode(v['body_utf8'] as String);
      final ts = int.parse(headers['X-Sync-Timestamp'] as String);
      expect(
        RequestSigning.stringToSign(
          method: v['method'] as String,
          path: v['path'] as String,
          group: headers['X-Sync-Group'] as String,
          device: headers['X-Sync-Device'] as String,
          timestampMs: ts,
          nonce: headers['X-Sync-Nonce'] as String,
          body: body,
        ),
        v['string_to_sign'],
      );
      final signed = await RequestSigning.sign(
        identity: alice,
        method: v['method'] as String,
        path: v['path'] as String,
        group: headers['X-Sync-Group'] as String,
        body: body,
        timestampMs: ts,
        nonce: headers['X-Sync-Nonce'] as String,
      );
      expect(signed, headers);
      final pub = hexDecode(v['sign_public_hex'] as String);
      final verifier = RequestVerifier(nowMs: () => ts + 1000);
      final h = headers.map((k, val) => MapEntry(k, val as String));
      await verifier.verify(method: 'POST', path: v['path'] as String, headers: h, body: body, keyOf: (_, _) => pub);
      // A replayed nonce and a stale clock are refused.
      await expectLater(
        verifier.verify(method: 'POST', path: v['path'] as String, headers: h, body: body, keyOf: (_, _) => pub),
        throwsA(isA<SyncException>()),
      );
      final stale = RequestVerifier(nowMs: () => ts + 300001);
      await expectLater(
        stale.verify(method: 'POST', path: v['path'] as String, headers: h, body: body, keyOf: (_, _) => pub),
        throwsA(isA<SyncException>().having((e) => e.code, 'code', SyncErrorCodes.clockSkew)),
      );
    });
  });

  group('qr.json', () {
    final v = _json('qr.json') as Map<String, Object?>;
    test('payload fields, length, rendezvous and 6-digit code', () async {
      final qr = QrPayload.decode(v['payload'] as String);
      final f = v['fields'] as Map<String, Object?>;
      expect(qr.flags, f['flags']);
      expect(qr.group, f['group']);
      expect(qr.inviterDevice, f['inviter_device']);
      expect(hexEncode(qr.token), f['token_hex']);
      expect(qr.expiresAtSec, f['expires_at_sec']);
      expect([for (final c in qr.lan) '$c'], f['lan']);
      expect(qr.encode(), v['payload']);
      expect(qr.encode().length, v['length']);
      expect(await qr.rendezvous(), v['rendezvous']);
      final alice = await DeviceIdentity.fromSeeds(_seq(1, 32), _seq(33, 32));
      final bob = await DeviceIdentity.fromSeeds(_seq(101, 32), _seq(133, 32));
      expect(await pairingCode(qr, bob.signPublic, alice.signPublic), v['pairing_code']);
    });
    test('invalid payloads are refused', () {
      for (final s in (v['invalid'] as List).cast<String>()) {
        expect(
          () => QrPayload.decode(s),
          throwsA(isA<SyncException>().having((e) => e.code, 'code', SyncErrorCodes.qrInvalid)),
          reason: s,
        );
      }
    });
  });

  test('schema_v1.json matches the vendored inventory', () {
    final s = waraqatakSchemaV1;
    final generated = {
      'version': s.version,
      'tables': [
        for (final t in s.tables)
          {
            'table': t.table,
            'class': t.cls.name,
            'cite': t.cite,
            if (t.derived.isNotEmpty) 'derived': t.derived,
            'local': t.local,
            if (t.refs.isNotEmpty) 'refs': t.refs,
            if (t.embeddedRefs.isNotEmpty) 'embedded_refs': t.embeddedRefs,
            if (t.attachments.isNotEmpty) 'attachments': t.attachments,
            if (t.children.isNotEmpty)
              'children': [
                for (final c in t.children)
                  {'table': c.table, 'parent_column': c.parentColumn, 'refs': c.refs, 'cite': c.cite},
              ],
            if (t.uniques.isNotEmpty)
              'uniques': [
                for (final u in t.uniques) {'column': u.column, 'scope': u.scope, 'strategy': u.strategy.name},
              ],
            if (t.effects.isNotEmpty)
              'effects': [
                for (final e in t.effects)
                  {'source': e.sourceColumn, 'ref': e.refColumn, 'target': '${e.targetTable}.${e.targetColumn}'},
              ],
            if (t.naturalKey.isNotEmpty) 'natural_key': t.naturalKey,
            if (t.filter != null) 'filter': t.filter,
            if (t.primaryOnly) 'primary_only': true,
            if (t.note.isNotEmpty) 'note': t.note,
          },
      ],
      'never_sync': [
        for (final n in s.neverSync) {'table': n.table, 'reason': n.reason, 'cite': n.cite},
      ],
      'settings_whitelist': [
        for (final w in s.settingsWhitelist) {'key': w.key, 'cite': w.cite, if (w.note.isNotEmpty) 'note': w.note},
      ],
      'settings_whitelist_patterns': s.settingsWhitelistPatterns,
    };
    expect(_plain(generated), _json('schema_v1.json'));
  });

  test('migration_v1.sql is exactly what the app runs', () {
    final sql = File('test/sync/conformance/migration_v1.sql').readAsStringSync();
    expect(const SyncMigration(waraqatakSchemaV1).render(), sql);
  });

  test('relay_cases.json against the reference mailbox', () async {
    var now = 1735000000000;
    final mb = RelayMailbox(
      nowMs: () => now,
      limits: const RelayLimits(maxDevices: 3, perPlatform: {'windows': 1, 'android': 2}),
    );
    final cases = <Map<String, Object?>>[];
    Future<void> step(String name, Future<Object?> Function() f) async {
      try {
        final r = await f();
        cases.add({'step': name, 'ok': true, if (r != null) 'result': r});
      } on RelayError catch (e) {
        cases.add({'step': name, 'ok': false, 'status': e.status, 'code': e.code});
      }
    }

    Map<String, Object?> pr(PushResult r) =>
        {'accepted': r.accepted, 'duplicates': r.duplicates, 'rejected': r.rejected};

    final alice = await DeviceIdentity.fromSeeds(_seq(1, 32), _seq(33, 32));
    final bob = await DeviceIdentity.fromSeeds(_seq(101, 32), _seq(133, 32));
    final carol = await DeviceIdentity.fromSeeds(_seq(160, 32), _seq(180, 32));
    final dave = await DeviceIdentity.fromSeeds(_seq(170, 32), _seq(190, 32));
    final group = hexEncode(_seq(200, 16));
    final gk = GroupKey(3, _seq(64, 32));
    final replica = hexEncode(_seq(150, 16));
    final env = await SealedEnvelope.seal(
      type: EnvelopeType.batch,
      group: group,
      key: gk,
      replica: replica,
      seq: 7,
      author: alice,
      plain: {'d': alice.deviceId, 'o': <Object?>[], 'r': replica, 's': 7},
      nonce: _seq(90, 24),
    );
    final tampered = Uint8List.fromList(env.encode());
    tampered[tampered.length - 20] ^= 1;
    final equiv = await SealedEnvelope.seal(
      type: EnvelopeType.batch,
      group: group,
      key: gk,
      replica: replica,
      seq: 7,
      author: alice,
      plain: {'other': true},
      nonce: _seq(91, 24),
    );
    await step('create group (alice, windows)', () async => mb.createGroup(group, alice.signPublic, 'windows'));
    await step('create same group again', () async => mb.createGroup(group, alice.signPublic, 'windows'));
    await step('add bob android', () async => mb.addDevice(group, alice.deviceId, bob.signPublic, 'android'));
    await step('bob (member) adds carol', () async => mb.addDevice(group, bob.deviceId, carol.signPublic, 'android'));
    await step('add carol android', () async => mb.addDevice(group, alice.deviceId, carol.signPublic, 'android'));
    await step('add dave android over cap', () async => mb.addDevice(group, alice.deviceId, dave.signPublic, 'android'));
    await step('push valid envelope', () async => pr(await mb.push(group, alice.deviceId, [env.encode()])));
    await step('push same envelope again', () async => pr(await mb.push(group, bob.deviceId, [env.encode()])));
    await step('push tampered envelope', () async => pr(await mb.push(group, alice.deviceId, [tampered])));
    await step('push other envelope for the same position',
        () async => pr(await mb.push(group, alice.deviceId, [equiv.encode()])));
    await step('pull from cursor 0', () async {
      final r = mb.pull(group, bob.deviceId, const PullRequest(cursor: 0, limit: 10));
      return {'count': r.envelopes.length, 'next_cursor': r.nextCursor, 'more': r.more};
    });
    now += const RelayLimits().licenceFreshMs;
    await step('carol pulls 24 hours after her last licence check', () async {
      final r = mb.pull(group, carol.deviceId, const PullRequest(cursor: 0, limit: 10));
      return {'count': r.envelopes.length};
    });
    await step('carol says hello', () async => {'vector': mb.hello(group, carol.deviceId).vector});
    await step('carol pulls after hello', () async {
      final r = mb.pull(group, carol.deviceId, const PullRequest(cursor: 0, limit: 10));
      return {'count': r.envelopes.length, 'next_cursor': r.nextCursor, 'more': r.more};
    });
    await step('alice lists devices 24 hours after her last licence check',
        () async => mb.listDevices(group, alice.deviceId).length);
    await step('revoke bob', () async {
      await mb.revokeDevice(group, alice.deviceId, bob.deviceId);
      return null;
    });
    await step('revoked bob pulls', () async => mb.pull(group, bob.deviceId, const PullRequest(cursor: 0)));
    now += const RelayLimits().retentionMs + 1;
    mb.gc();
    await step('carol says hello after retention', () async {
      mb.hello(group, carol.deviceId);
      return null;
    });
    await step('carol pulls from cursor 0 after retention',
        () async => mb.pull(group, carol.deviceId, const PullRequest(cursor: 0)));
    final want = (_json('relay_cases.json') as Map<String, Object?>)['cases'];
    expect(_plain(cases), want);
  });

  test('snapshot_parts.json against the reference mailbox', () async {
    final v = _json('snapshot_parts.json') as Map<String, Object?>;
    final alice = await DeviceIdentity.fromSeeds(_seq(1, 32), _seq(33, 32));
    final bob = await DeviceIdentity.fromSeeds(_seq(101, 32), _seq(133, 32));
    final group = hexEncode(_seq(200, 16));
    final gk = GroupKey(3, _seq(64, 32));
    final replica = hexEncode(_seq(150, 16));
    final env = await SealedEnvelope.seal(
      type: EnvelopeType.batch,
      group: group,
      key: gk,
      replica: replica,
      seq: 7,
      author: alice,
      plain: {'d': alice.deviceId, 'o': <Object?>[], 'r': replica, 's': 7},
      nonce: _seq(90, 24),
    );
    final snap = await SealedEnvelope.seal(
      type: EnvelopeType.snapshot,
      group: group,
      key: gk,
      replica: replica,
      seq: 1,
      author: alice,
      plain: {'note': 'snapshot vector ${'x' * 500}'},
      nonce: _seq(95, 24),
    );
    final bytes = snap.encode();
    expect(utf8.decode(bytes), v['snapshot_utf8']);
    final parts = splitSnapshot(bytes, v['part_bytes'] as int);
    expect([for (final p in parts) b64uEncode(p)], v['parts']);
    final sha = sha256Hex(bytes);
    expect(sha, v['sha256']);
    final now = 1735000000000;
    final sm = RelayMailbox(nowMs: () => now);
    final cases = <Map<String, Object?>>[];
    Future<void> step(String name, Future<Object?> Function() f) async {
      try {
        final r = await f();
        cases.add({'step': name, 'ok': true, if (r != null) 'result': r});
      } on RelayError catch (e) {
        cases.add({
          'step': name,
          'ok': false,
          'status': e.status,
          'code': e.code,
          if (e.details.isNotEmpty) 'details': e.details,
        });
      }
    }

    Future<Map<String, Object?>> put(int part, {int cursor = 1, String? hash, int? count}) async =>
        (await sm.putSnapshotPart(group, alice.deviceId,
                bytes: parts[part], cursor: cursor, part: part, parts: count ?? parts.length, sha256: hash ?? sha))
            .toMap();
    await step('create group (alice, windows)', () async => sm.createGroup(group, alice.signPublic, 'windows'));
    await step('add bob android', () async => sm.addDevice(group, alice.deviceId, bob.signPublic, 'android'));
    await step('push valid envelope', () async => (await sm.push(group, alice.deviceId, [env.encode()])).accepted);
    await step('wanted before any snapshot', () async => sm.snapshotWanted(group));
    await step('put part 1 first', () => put(1));
    await step('put part 1 again', () => put(1));
    await step('put part 0 with another sha256 restarts the upload', () => put(0, hash: '0' * 64));
    for (var i = 0; i < parts.length; i++) {
      await step('put part $i', () => put(i));
    }
    await step('wanted after the upload', () async => sm.snapshotWanted(group));
    await step('get without part', () async => sm.snapshotPart(group, bob.deviceId, null)?.$2);
    await step('get part 0', () async => sm.snapshotPart(group, bob.deviceId, 0)?.$2);
    await step('get part beyond the last', () async => sm.snapshotPart(group, bob.deviceId, parts.length)?.$2);
    for (var i = 0; i < parts.length; i++) {
      await step('upload again for cursor 0, part $i', () => put(i, cursor: 0));
    }
    await step('get part 0 still covers cursor 1', () async => sm.snapshotPart(group, bob.deviceId, 0)?.$2);
    await step('put all parts with a wrong sha256', () async {
      Map<String, Object?>? last;
      for (var i = 0; i < parts.length; i++) {
        last = await put(i, hash: 'f' * 64);
      }
      return last;
    });
    await step('put too many parts', () => put(0, count: 17));
    await step('revoke alice, the author', () async {
      await sm.revokeDevice(group, alice.deviceId, alice.deviceId);
      return null;
    });
    await step('get after the author was unlinked', () async => sm.snapshotPart(group, bob.deviceId, 0)?.$2);
    await step('wanted after the author was unlinked', () async => sm.snapshotWanted(group));
    expect(_plain(cases), v['cases']);
  });
}
