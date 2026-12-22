// Two app instances over a real encrypted TCP connection (contract 7):
// pairing frames, snapshot join, two-way sync, ping, and refusal of an
// unknown device. Bound to loopback so the runner shows no firewall prompt.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';
import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/services/backup_service.dart';
import 'package:warqatek/sync/lan_discovery.dart';

import 'support/sync_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Side pc;
  late Side phone;
  late LanServer server;
  PairingInvite? invite;
  PendingJoin? pending;
  Uint8List? answer;

  setUpAll(() async {
    await initSyncTests();
    BackupService.safetyBackupOverride = () async => 'test-safety-backup';
  });

  setUp(() async {
    root = Directory.systemTemp.createTempSync('sync-lan-');
    pc = await Side.create(root, 'pc', platform: 'windows');
    phone = await Side.create(root, 'phone');
    await seedShop(pc, products: 5, invoices: 4);
    await pc.found();
    server = LanServer(
      EnginePeerService(pc.engine),
      port: 0,
      address: InternetAddress.loopbackIPv4,
      onPairRequest: (rv, req) async {
        if (invite == null || rv != await invite!.qr.rendezvous()) {
          throw const SyncException(SyncErrorCodes.pairingRejected);
        }
        pending = await invite!.handle(req, nowMs: DateTime.now().millisecondsSinceEpoch);
      },
      onPairPoll: (rv) async {
        final a = answer;
        answer = null;
        return a;
      },
    );
    await server.start();
  });

  tearDown(() async {
    await server.close();
    await phone.close();
    await pc.close();
    DatabaseHelper.documentSeries = null;
    invite = null;
    pending = null;
    answer = null;
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // temp dir
    }
  });

  Future<LanChannel> connect(Side s) => LanChannel.connect(
    host: '127.0.0.1',
    port: server.boundPort,
    me: s.engine.identity,
    group: s.engine.group!,
    serverKeyOf: (id) => id == pc.engine.deviceId ? pc.engine.identity.signPublic : null,
    nowMs: () => DateTime.now().millisecondsSinceEpoch,
  );

  test('pair over LAN frames, join from a snapshot, then sync both ways', () async {
    expect(await LanChannel.ping('127.0.0.1', server.boundPort), isTrue);
    final now = DateTime.now().millisecondsSinceEpoch;
    invite = PairingInvite.create(
      group: pc.engine.group!,
      inviter: pc.engine.identity,
      nowMs: now,
      lan: const [LanCandidate([127, 0, 0, 1], 47913)],
      relay: false,
    );
    final qr = QrPayload.decode(invite!.qr.encode());
    final rv = await qr.rendezvous();
    final req = await PairingJoiner.buildRequest(qr, phone.engine.identity, name: 'phone', platform: 'android', nowMs: now);
    await LanChannel.pairExchange('127.0.0.1', server.boundPort, rv, request: req);
    expect(pending, isNotNull);
    // Nothing to read before the owner approved.
    expect(await LanChannel.pairExchange('127.0.0.1', server.boundPort, rv), isNull);
    await pc.engine.admitDevice(
      signPublic: pending!.request.signPublic,
      kxPublic: pending!.request.kxPublic,
      name: pending!.request.name,
      platform: pending!.request.platform,
    );
    answer = await invite!.accept(pending!, pc.engine.keyring, nowMs: now);
    final acc = await LanChannel.pairExchange('127.0.0.1', server.boundPort, rv);
    expect(acc, isNotNull);
    // The answer is read once.
    expect(await LanChannel.pairExchange('127.0.0.1', server.boundPort, rv), isNull);
    final keys = await PairingJoiner.openAccept(qr, phone.engine.identity, acc!);
    await phone.engine.joinGroup(
      groupId: qr.group,
      keys: keys,
      inviterDevice: qr.inviterDevice,
      inviterSignPublic: pc.engine.identity.signPublic,
      platform: 'android',
    );
    await phone.db.delete('sync_dirty');
    await pc.engine.seal();

    var ch = await connect(phone);
    final first = await SyncSession(phone.engine, ch).run();
    await ch.close();
    expect(first.snapshotImported, isTrue);
    // Verification runs when both vectors are equal; a mismatch is false.
    expect(first.verified, isNot(isFalse));

    final r = Random(3);
    await phone.act(() => sell(r));
    await pc.act(() => sell(r));
    await pc.sealer.sealDirty();
    await phone.sealer.sealDirty();
    ch = await connect(phone);
    final second = await SyncSession(phone.engine, ch).run();
    await ch.close();
    expect(second.pushed, greaterThan(0));
    expect(second.applied, greaterThan(0));
    ch = await connect(phone);
    final third = await SyncSession(phone.engine, ch).run();
    await ch.close();
    expect(third.verified, isTrue);
    await expectParity([pc, phone], reason: 'lan');
  });

  test('a device that is not in the roster is refused before any data', () async {
    final stranger = await DeviceIdentity.generate();
    await expectLater(
      LanChannel.connect(
        host: '127.0.0.1',
        port: server.boundPort,
        me: stranger,
        group: pc.engine.group!,
        serverKeyOf: (_) => pc.engine.identity.signPublic,
        nowMs: () => DateTime.now().millisecondsSinceEpoch,
      ),
      throwsA(isA<SyncException>().having((e) => e.code, 'code', SyncErrorCodes.unknownDevice)),
    );
  });

  test('pairing frames are refused when no QR is shown', () async {
    await expectLater(
      LanChannel.pairExchange('127.0.0.1', server.boundPort, '0' * 32, request: Uint8List(8)),
      throwsA(isA<SyncException>()),
    );
  });

  test('only private IPv4 host:port strings are ever tried', () {
    expect(isPrivateIpv4([192, 168, 1, 2]), isTrue);
    expect(isPrivateIpv4([10, 0, 0, 1]), isTrue);
    expect(isPrivateIpv4([172, 20, 0, 1]), isTrue);
    expect(isPrivateIpv4([8, 8, 8, 8]), isFalse);
    expect(isPrivateIpv4([127, 0, 0, 1]), isFalse);
    expect(parseHostPort('192.168.1.20:47913'), ('192.168.1.20', 47913));
    expect(parseHostPort('8.8.8.8:47913'), isNull);
    expect(parseHostPort('example.com:47913'), isNull);
    expect(parseHostPort('192.168.1.20:0'), isNull);
    expect(parseHostPort('192.168.1.20'), isNull);
    expect(parseHostPort('[fe80::1]:47913'), isNull);
  });

  test('discovery order: last address, QR candidates, NSD, then the subnet probe', () async {
    final net = _ScriptedNet(alive: {'192.168.1.30:47913'}, nsd: ['192.168.1.30:47913']);
    // Last known address answers: nothing else is tried.
    expect(await findPc(net: net, lastKnown: '192.168.1.30:47913', qrCandidates: ['10.0.0.9:47913']), '192.168.1.30:47913');
    expect(net.pinged, ['192.168.1.30:47913']);
    expect(net.discovered, 0);
    // Old address gone: QR candidates next, then NSD finds the PC.
    net.pinged.clear();
    expect(await findPc(net: net, lastKnown: '192.168.1.99:47913', qrCandidates: ['10.0.0.9:47913']), '192.168.1.30:47913');
    expect(net.pinged, ['192.168.1.99:47913', '10.0.0.9:47913', '192.168.1.30:47913']);
    expect(net.discovered, 1);
    expect(net.probed, 0);
    // Nothing answers: the bounded probe runs last, and not on battery saver.
    final none = _ScriptedNet(alive: {}, nsd: []);
    expect(await findPc(net: none, allowProbe: false), isNull);
    expect(none.probed, 0);
    expect(await findPc(net: none), isNull);
    expect(none.probed, 1);
    // A public address from a forged QR is never contacted.
    final pub = _ScriptedNet(alive: {'8.8.8.8:47913'}, nsd: []);
    expect(await findPc(net: pub, qrCandidates: ['8.8.8.8:47913'], allowProbe: false), isNull);
    expect(pub.pinged, isEmpty);
  });

  test('the phone LAN client pings the PC server on loopback', () async {
    expect(await LanChannel.ping('127.0.0.1', server.boundPort), isTrue);
    expect(await LanChannel.ping('127.0.0.1', 1), isFalse);
  });
}

class _ScriptedNet extends SyncNet {
  _ScriptedNet({required this.alive, required this.nsd});
  final Set<String> alive;
  final List<String> nsd;
  final pinged = <String>[];
  int discovered = 0;
  int probed = 0;

  @override
  Future<bool> ping(String hostPort) async {
    pinged.add(hostPort);
    return alive.contains(hostPort);
  }

  @override
  Future<List<String>> discover({Duration timeout = const Duration(milliseconds: 2500)}) async {
    discovered++;
    return nsd;
  }

  @override
  Future<String?> probeSubnet(int port) async {
    probed++;
    return null;
  }
}
