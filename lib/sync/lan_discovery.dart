import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart' show LanChannel, LanDiscovery, lanDefaultPort;

/// Network state of the phone (Android ConnectivityManager/PowerManager).
class NetState {
  const NetState({
    required this.connected,
    required this.local,
    required this.metered,
    required this.powerSave,
  });

  /// Some network with internet.
  final bool connected;

  /// Wi-Fi or Ethernet: a PC on the shop network can be reached.
  final bool local;

  /// Mobile data or a metered hotspot.
  final bool metered;

  /// Battery saver is on.
  final bool powerSave;

  static const unknown = NetState(connected: true, local: true, metered: false, powerSave: false);
}

/// Android side of the LAN transport (contract 7.1, 7.2). Phones are LAN
/// clients only: they never listen. Native calls go through one channel
/// (`SyncNetChannel.kt`); tests replace [instance].
class SyncNet {
  SyncNet();

  static SyncNet instance = SyncNet();
  static const MethodChannel _ch = MethodChannel('com.elmahdi.waraqatak/sync_net');

  /// `_waraqatak._tcp` services found by NsdManager, as `host:port`. The
  /// multicast lock is taken and released on the native side.
  Future<List<String>> discover({Duration timeout = const Duration(milliseconds: 2500)}) async {
    try {
      final r = await _ch.invokeListMethod<String>('discover', {'timeoutMs': timeout.inMilliseconds});
      return [for (final s in r ?? const <String>[]) if (parseHostPort(s) != null) s];
    } on Object {
      return const [];
    }
  }

  Future<NetState> state() async {
    try {
      final m = await _ch.invokeMapMethod<String, bool>('netState');
      if (m == null) return NetState.unknown;
      return NetState(
        connected: m['connected'] ?? true,
        local: m['local'] ?? true,
        metered: m['metered'] ?? false,
        powerSave: m['powerSave'] ?? false,
      );
    } on Object {
      return NetState.unknown;
    }
  }

  /// No screenshots or screen recording while a pairing QR or code shows.
  Future<void> setSecure(bool on) async {
    try {
      await _ch.invokeMethod<void>('setSecure', {'on': on});
    } on Object {
      // Not available (tests, other platforms): nothing to do.
    }
  }

  /// Own private IPv4 address on Wi-Fi, for the bounded subnet probe.
  Future<String?> ownWifiIpv4() async {
    try {
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final a in i.addresses) {
          if (isPrivateIpv4(a.rawAddress)) return a.address;
        }
      }
    } on Object {
      return null;
    }
    return null;
  }

  /// Whether a Waraqatak sync server answers at [hostPort].
  Future<bool> ping(String hostPort) async {
    final hp = parseHostPort(hostPort);
    if (hp == null) return false;
    return LanChannel.ping(hp.$1, hp.$2);
  }

  /// Subnet probe (contract 7.2 step 4): at most 254 hosts, 16 at a time.
  Future<String?> probeSubnet(int port) async {
    final me = await ownWifiIpv4();
    if (me == null) return null;
    final host = await LanDiscovery.firstReachable(LanDiscovery.subnetHosts(me), port);
    return host == null ? null : '$host:$port';
  }
}

/// 10/8, 172.16/12, 192.168/16 only.
bool isPrivateIpv4(List<int> b) =>
    b.length == 4 &&
    (b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] <= 31) || (b[0] == 192 && b[1] == 168));

/// `host:port` with a private IPv4 host and a valid port, or null.
(String, int)? parseHostPort(String s) {
  final i = s.lastIndexOf(':');
  if (i <= 0) return null;
  final host = s.substring(0, i);
  final port = int.tryParse(s.substring(i + 1));
  final a = InternetAddress.tryParse(host);
  if (port == null || port < 1 || port > 65535 || a == null || a.type != InternetAddressType.IPv4) return null;
  if (!isPrivateIpv4(a.rawAddress)) return null;
  return (host, port);
}

/// Where to look for the PC, in the contract's order (7.2): last address
/// that worked, the QR candidates, NSD, then the subnet probe. The first
/// that answers the ping wins. Only private IPv4 addresses are tried.
Future<String?> findPc({
  required SyncNet net,
  String? lastKnown,
  List<String> qrCandidates = const [],
  int port = lanDefaultPort,
  bool allowProbe = true,
  void Function(String source, int nsdFound)? report,
}) async {
  final tried = <String>{};
  Future<String?> first(Iterable<String> list) async {
    for (final c in list) {
      if (!tried.add(c) || parseHostPort(c) == null) continue;
      if (await net.ping(c)) return c;
    }
    return null;
  }

  final a = await first([?lastKnown]);
  if (a != null) {
    report?.call('last_address', 0);
    return a;
  }
  final q = await first(qrCandidates);
  if (q != null) {
    report?.call('qr_address', 0);
    return q;
  }
  final found = await net.discover();
  final b = await first(found);
  if (b != null) {
    report?.call('nsd', found.length);
    return b;
  }
  if (!allowProbe) {
    report?.call('none_probe_skipped', found.length);
    return null;
  }
  final c = await net.probeSubnet(port);
  report?.call(c == null ? 'none' : 'subnet_probe', found.length);
  return c;
}

@visibleForTesting
String hostPortOf(String host, int port) => '$host:$port';
