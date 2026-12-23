import 'dart:convert';
import 'dart:typed_data';

import 'package:waraqatak_sync/waraqatak_sync.dart';

/// Gets the inviter's link (the `WQS1…` pairing text of contract 6.5) to the
/// joiner without copying it by hand. The pairing itself is unchanged: once the
/// joiner has the link it continues exactly as with a scanned or pasted link,
/// including the 6-digit comparison on both screens.
///
/// Both ways use one relay pairing slot (`acc`: write-once, deleted when read,
/// 5 minutes on the server) and a sealed box, so the relay never sees the link:
///
/// 1. **Ticket QR** (primary when the joiner has no camera, e.g. a PC): the
///    joiner shows `WQD1` + base32(version 1, slot 16, X25519 public key 32,
///    expiry u32 seconds). The inviter scans it, seals its link to that key
///    and posts it to the slot; the joiner polls the slot and opens it.
/// 2. **Short code** (secondary): the inviter shows 10 characters of Crockford
///    base32 (50 bits, no I L O U), e.g. `7K4Q-M9XA-2C`. Both sides derive the
///    same key pair and slot from the code (HKDF-SHA256); the inviter seals to
///    it and posts, the joiner types the code and opens.
///
/// This file is shared word for word by the Android and Windows apps
/// (docs/LINK_DELIVERY.md); keep both copies identical.
abstract final class InviteDelivery {
  static const String ticketPrefix = 'WQD1';
  static const int _version = 1;
  static const String _context = 'waraqatak-sync/v1/link-delivery';
  static const String _codeSalt = 'waraqatak-sync/v1/short-code';
  static const Duration lifetime = Duration(minutes: 2);

  /// Crockford base32 (no I, L, O, U).
  static const String _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  static const int codeLength = 10;

  // ------------------------------------------------------------ ticket QR

  /// A new ticket for the joiner to show (fresh key pair, never the device
  /// identity, so the ticket links to nothing).
  static Future<DeliveryTicket> newTicket({required int nowMs}) async {
    final identity = await DeviceIdentity.generate();
    final slot = randomBytes(16);
    final expires = nowMs ~/ 1000 + lifetime.inSeconds;
    final b = BytesBuilder()
      ..addByte(_version)
      ..add(slot)
      ..add(identity.kxPublic)
      ..add(Uint8List(4)..buffer.asByteData().setUint32(0, expires));
    return DeliveryTicket._(
      text: '$ticketPrefix${b32Encode(b.toBytes())}',
      slot: hexEncode(slot),
      identity: identity,
      expiresAtSec: expires,
    );
  }

  /// True for text that looks like a ticket (scanner filter).
  static bool isTicket(String text) => text.trim().toUpperCase().startsWith(ticketPrefix);

  /// The slot and key of a scanned ticket. Throws `qr_invalid` or
  /// `qr_expired` (SyncException).
  static DeliveryTarget parseTicket(String text, {required int nowMs}) {
    final t = text.trim().toUpperCase();
    if (!t.startsWith(ticketPrefix)) throw const SyncException(SyncErrorCodes.qrInvalid);
    final Uint8List b;
    try {
      b = b32Decode(t.substring(ticketPrefix.length));
    } on FormatException {
      throw const SyncException(SyncErrorCodes.qrInvalid);
    }
    if (b.length != 1 + 16 + 32 + 4 || b[0] != _version) throw const SyncException(SyncErrorCodes.qrInvalid);
    final expires = ByteData.sublistView(b, 49, 53).getUint32(0);
    if (nowMs ~/ 1000 > expires) throw const SyncException(SyncErrorCodes.qrExpired);
    return DeliveryTarget(slot: hexEncode(b.sublist(1, 17)), kxPublic: Uint8List.fromList(b.sublist(17, 49)));
  }

  // ----------------------------------------------------------- short code

  /// A new 10-character code (shown as `XXXX-XXXX-XX`).
  static String newCode() {
    final r = randomBytes(codeLength);
    return String.fromCharCodes([for (final x in r) _alphabet.codeUnitAt(x & 31)]);
  }

  /// `7K4QM9XA2C` -> `7K4Q-M9XA-2C`.
  static String formatCode(String code) =>
      code.length == codeLength ? '${code.substring(0, 4)}-${code.substring(4, 8)}-${code.substring(8)}' : code;

  /// What the owner typed, normalised: case, spaces and dashes ignored; O read
  /// as 0, I and L as 1. Null when it is not a valid code.
  static String? normaliseCode(String input) {
    final s = input
        .toUpperCase()
        .replaceAll(RegExp(r'[\s\-_.]'), '')
        .replaceAll('O', '0')
        .replaceAll(RegExp('[IL]'), '1');
    if (s.length != codeLength) return null;
    for (final c in s.codeUnits) {
      if (!_alphabet.codeUnits.contains(c)) return null;
    }
    return s;
  }

  /// The slot and key pair both sides derive from a (normalised) code.
  static Future<DeliveryTicket> fromCode(String code) async {
    final ikm = utf8.encode(code);
    final seed = await Prims.hkdf(ikm, salt: utf8.encode(_codeSalt), info: utf8.encode('keys'), length: 64);
    final slot = await Prims.hkdf(ikm, salt: utf8.encode(_codeSalt), info: utf8.encode('slot'), length: 16);
    final identity = await DeviceIdentity.fromSeeds(seed.sublist(0, 32), seed.sublist(32, 64));
    return DeliveryTicket._(text: code, slot: hexEncode(slot), identity: identity, expiresAtSec: 0);
  }

  // ------------------------------------------------------------- the box

  /// The inviter seals its link for the joiner's key.
  static Future<Uint8List> seal(String link, List<int> kxPublic) async =>
      Canonical.encode(await SealedBox.seal(kxPublic, utf8.encode(link), context: _context));

  /// The joiner opens the box; the link must be a pairing link (`WQS1`).
  /// Throws `qr_invalid` when it cannot be opened (wrong code, damaged).
  static Future<String> open(DeviceIdentity me, Uint8List box) async {
    try {
      final plain = await SealedBox.open(me, asMap(Canonical.decode(box)), context: _context);
      final link = utf8.decode(plain);
      if (!link.startsWith(QrPayload.prefix)) throw const FormatException('not a link');
      return link;
    } on Object {
      throw const SyncException(SyncErrorCodes.qrInvalid);
    }
  }
}

/// What the joiner keeps while waiting (ticket or code).
class DeliveryTicket {
  const DeliveryTicket._({required this.text, required this.slot, required this.identity, required this.expiresAtSec});

  /// The QR text (ticket) or the code.
  final String text;

  /// Relay pairing rendezvous (32 hex).
  final String slot;
  final DeviceIdentity identity;
  final int expiresAtSec;
}

/// Where the inviter delivers its link.
class DeliveryTarget {
  const DeliveryTarget({required this.slot, required this.kxPublic});
  final String slot;
  final Uint8List kxPublic;
}
