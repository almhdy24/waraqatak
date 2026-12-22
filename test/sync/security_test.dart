// Security pass (task list): QR replay and old photos, clock skew, unknown
// and revoked devices, tampered and cross-group envelopes, and leakage of
// keys into the database, the sync log or a backup.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';
import 'package:warqatek/database/database_helper.dart';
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
    root = Directory.systemTemp.createTempSync('sync-security-');
    pc = await Side.create(root, 'pc', platform: 'windows');
    phone = await Side.create(root, 'phone');
    await seedShop(pc, products: 4, invoices: 3);
    await pc.found();
  });

  tearDown(() async {
    await phone.close();
    await pc.close();
    DatabaseHelper.documentSeries = null;
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // temp dir
    }
  });

  test('QR: single use, 2 minutes by the PC clock, old photos refused', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final invite = PairingInvite.create(group: pc.engine.group!, inviter: pc.engine.identity, nowMs: now);
    final req = await PairingJoiner.buildRequest(invite.qr, phone.engine.identity, name: 'p', platform: 'android', nowMs: now);
    // Too late by the inviter's clock.
    await expectLater(
      invite.handle(req, nowMs: now + 121000),
      throwsA(isA<SyncException>().having((e) => e.code, 'code', SyncErrorCodes.qrExpired)),
    );
    final pending = await invite.handle(req, nowMs: now + 1000);
    // Second use of the same QR (a photo of it) is refused.
    await expectLater(
      invite.handle(req, nowMs: now + 2000),
      throwsA(isA<SyncException>().having((e) => e.code, 'code', SyncErrorCodes.qrUsed)),
    );
    // Approval later than 5 minutes after the QR was shown is refused.
    await expectLater(
      invite.accept(pending, pc.engine.keyring, nowMs: now + 6 * 60000),
      throwsA(isA<SyncException>().having((e) => e.code, 'code', SyncErrorCodes.qrExpired)),
    );
    // A joiner refuses a QR whose expiry is far in its own past.
    await expectLater(
      PairingJoiner.buildRequest(invite.qr, phone.engine.identity, name: 'p', platform: 'android', nowMs: now + 9 * 60000),
      throwsA(isA<SyncException>().having((e) => e.code, 'code', SyncErrorCodes.qrExpired)),
    );
    // Only the pinned inviter can answer.
    final impostor = await DeviceIdentity.generate();
    final fake = PairingInvite.create(group: pc.engine.group!, inviter: impostor, nowMs: now, token: invite.qr.token);
    final fakeAcc = await fake.accept(PendingJoin(pending.request, pending.code), Keyring([GroupKey.generate(0)]));
    await expectLater(
      PairingJoiner.openAccept(invite.qr, phone.engine.identity, fakeAcc),
      throwsA(isA<SyncException>()),
    );
  });

  test('clock skew over 5 minutes refuses the session, nothing synced', () async {
    final skewed = Side(phone.name, phone.dir);
    await phone.close();
    skewed.clock = () => DateTime.now().millisecondsSinceEpoch + 6 * 60000;
    await skewed.openEngine();
    phone = skewed;
    await pair(pc, phone);
    final before = await phone.engine.vector();
    await expectLater(
      syncOnce(phone, pc),
      throwsA(isA<SyncException>().having((e) => e.code, 'code', SyncErrorCodes.clockSkew)),
    );
    expect(await phone.engine.vector(), before);
    expect(await phone.engine.needsSnapshot(), isTrue);
  });

  test('tampered and cross-group envelopes are never applied', () async {
    await pair(pc, phone);
    await settle(phone, pc);
    await pc.act(() async => sell(Random(1)));
    await pc.sealer.sealDirty();
    await pc.engine.seal();
    final own = await pc.store.transaction((t) => t.batchesByStatus({BatchStatus.own}));
    own.sort((a, b) => b.seq.compareTo(a.seq));
    final env = own.first.envelope;
    final digest = await phone.engine.digest();
    final tampered = Uint8List.fromList(env);
    tampered[tampered.length - 30] ^= 1;
    final r1 = await phone.engine.receive([tampered]);
    expect(r1.applied, 0);
    expect(await phone.engine.digest(), digest);
    // Another group's envelope.
    final other = await SealedEnvelope.seal(
      type: EnvelopeType.batch,
      group: SyncIds.random(),
      key: GroupKey.generate(0),
      replica: SyncIds.random(),
      seq: 1,
      author: pc.engine.identity,
      plain: const {'d': 'x', 'o': <Object?>[], 'r': 'x', 's': 1},
    );
    final r2 = await phone.engine.receive([other.encode()]);
    expect(r2.applied, 0);
    expect(r2.problems, contains(SyncErrorCodes.groupMismatch));
    expect(await phone.engine.digest(), digest);
    // An unknown device cannot push over LAN.
    final stranger = await DeviceIdentity.generate();
    await expectLater(
      EnginePeerService(pc.engine).push(stranger.deviceId, [env]),
      throwsA(isA<SyncException>().having((e) => e.code, 'code', SyncErrorCodes.unknownDevice)),
    );
  });

  test('keys never reach the database, the sync log or a backup', () async {
    await pair(pc, phone);
    await settle(phone, pc);
    final secrets = <String>[];
    for (final s in [pc, phone]) {
      final dev = s.secrets.device!;
      secrets
        ..add(hexEncode(dev))
        ..add(base64Encode(dev))
        ..add(b64uEncode(dev));
      for (final k in Keyring.fromList(Canonical.decodeString(s.secrets.keyring!) as List<Object?>).all) {
        secrets
          ..add(hexEncode(k.key))
          ..add(base64Encode(k.key))
          ..add(b64uEncode(k.key));
      }
    }
    for (final s in [pc, phone]) {
      final dump = StringBuffer();
      for (final t in ['sync_state', 'sync_log', 'sync_conflicts', 'sync_rows', 'sync_peers', 'app_settings']) {
        for (final r in await s.db.rawQuery('SELECT * FROM $t')) {
          dump.writeln(r.values.join('|'));
        }
      }
      final text = dump.toString();
      for (final x in secrets) {
        expect(text.contains(x), isFalse, reason: '${s.name} leaks a key');
      }
      final json = await s.act(() => BackupService.buildBackupJsonForTest());
      final data = (jsonDecode(json) as Map<String, dynamic>)['data'] as Map<String, dynamic>;
      expect(data.keys.where((k) => k.startsWith('sync_')), isEmpty);
      for (final x in secrets) {
        expect(json.contains(x), isFalse, reason: '${s.name} backup leaks a key');
      }
    }
  });

  test('a revoked device holding the old key cannot read later batches', () async {
    await pair(pc, phone);
    await settle(phone, pc);
    final oldKeys = Keyring.fromList(Canonical.decodeString(phone.secrets.keyring!) as List<Object?>);
    await pc.engine.revokeDevice(phone.engine.deviceId);
    await pc.engine.seal();
    await pc.act(() async => sell(Random(1)));
    await pc.sealer.sealDirty();
    await pc.engine.seal();
    final own = await pc.store.transaction((t) => t.batchesByStatus({BatchStatus.own}));
    own.sort((a, b) => b.seq.compareTo(a.seq));
    final latest = SealedEnvelope.decode(own.first.envelope);
    expect(oldKeys.find(latest.epoch, latest.keyId), isNull);
  });
}
