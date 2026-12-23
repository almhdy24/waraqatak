// Link delivery without copying (docs/LINK_DELIVERY.md): the PC's ticket QR
// and the short code. Same checks the live cross-app test ran.
import 'package:flutter_test/flutter_test.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';
import 'package:warqatek/sync/invite_delivery.dart';

int now() => DateTime.now().millisecondsSinceEpoch;

Future<String> link() async =>
    PairingInvite.create(group: hexEncode(randomBytes(16)), inviter: await DeviceIdentity.generate(), nowMs: now()).qr.encode();

void main() {
  test('ticket: round trip, told apart from a link, expiry and damage refused', () async {
    final t = await InviteDelivery.newTicket(nowMs: now());
    final target = InviteDelivery.parseTicket(t.text, nowMs: now());
    expect(target.slot, t.slot);
    expect(hexEncode(target.kxPublic), hexEncode(t.identity.kxPublic));
    expect(InviteDelivery.isTicket(t.text), isTrue);
    expect(InviteDelivery.isTicket(await link()), isFalse);
    expect(() => InviteDelivery.parseTicket(t.text, nowMs: now() + 3 * 60 * 1000),
        throwsA(isA<SyncException>().having((e) => e.code, 'code', 'qr_expired')));
    expect(() => InviteDelivery.parseTicket('WQD1ABC', nowMs: now()),
        throwsA(isA<SyncException>().having((e) => e.code, 'code', 'qr_invalid')));
  });

  test('sealed link opens only with the right key', () async {
    final l = await link();
    final t = await InviteDelivery.newTicket(nowMs: now());
    final box = await InviteDelivery.seal(l, t.identity.kxPublic);
    expect(await InviteDelivery.open(t.identity, box), l);
    await expectLater(InviteDelivery.open(await DeviceIdentity.generate(), box),
        throwsA(isA<SyncException>().having((e) => e.code, 'code', 'qr_invalid')));
  });

  test('short code: 10 characters, typed loosely, same slot and key on both sides', () async {
    final code = InviteDelivery.newCode();
    expect(code, hasLength(10));
    expect(InviteDelivery.formatCode(code), matches(RegExp(r'^[0-9A-Z]{4}-[0-9A-Z]{4}-[0-9A-Z]{2}$')));
    final typed = InviteDelivery.formatCode(code).toLowerCase().replaceAll('0', 'o').replaceAll('1', 'l').replaceAll('-', ' ');
    expect(InviteDelivery.normaliseCode(typed), code);
    expect(InviteDelivery.normaliseCode('ABC'), isNull);
    expect(InviteDelivery.normaliseCode('UUUUUUUUUU'), isNull);
    final a = await InviteDelivery.fromCode(code), b = await InviteDelivery.fromCode(code);
    expect(a.slot, b.slot);
    expect(hexEncode(a.identity.kxPublic), hexEncode(b.identity.kxPublic));
    final l = await link();
    expect(await InviteDelivery.open(b.identity, await InviteDelivery.seal(l, a.identity.kxPublic)), l);
    expect((await InviteDelivery.fromCode(InviteDelivery.newCode())).slot, isNot(a.slot));
  });
}
