// Connection problems are classified into one code each, with its own
// plain Arabic message (ANDROID_SYNC_INVESTIGATION.md). The relay is driven
// through the real RelayHttpClient with a fake HTTP layer. "No internet"
// appears only for a failed request with no network at all.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/localization/sync_strings.dart';
import 'package:warqatek/sync/sync_issue.dart';

final l = AppLocalizations('ar');

/// The exact Arabic messages (copied from sync_strings.dart).
const ar = <String, String>{
  'offline': 'لا يوجد اتصال بالإنترنت. اتصل بالواي فاي أو ببيانات الجوال ثم أعد المحاولة.',
  'server_unreachable': 'تعذّر الوصول إلى خدمة ورقتك. أعد المحاولة بعد قليل أو جرّب شبكة أخرى.',
  'server_busy': 'الخدمة مشغولة حالياً. أعد المحاولة بعد قليل.',
  'relay_route_missing': 'خدمة المزامنة عبر الإنترنت غير متاحة. أرسل تقرير المزامنة إلى الدعم.',
  'sync_disabled': 'المزامنة غير متاحة حالياً. تابع العمل وحاول لاحقاً.',
  'relay_disabled': 'المزامنة عبر الإنترنت غير متاحة حالياً. جرّب شبكة المحل إن أمكن.',
  'key_scope_missing': 'هذا الإصدار لا يدعم المزامنة عبر الإنترنت. حدّث ورقتك.',
  'protocol_mismatch': 'إصدارا ورقتك غير متوافقين. حدّث التطبيق على الجهازين.',
  'licence_stale': 'نحتاج إلى التحقق من الترخيص مجدداً. أعد المحاولة وأنت متصل بالإنترنت.',
  'licence_invalid': 'الترخيص أو التجربة غير سارية. افتح «التفعيل والترخيص» للتحقق.',
  'licence_legacy_key': 'هذا الترخيص يحتاج إلى تحديث لتشغيل المزامنة. تواصل مع الدعم.',
  'licence_not_activated': 'لم يكتمل تفعيل الجهاز. افتح «التفعيل والترخيص» وأنت متصل بالإنترنت.',
  'mobile_data_off': 'المزامنة عبر بيانات الجوال متوقفة. استخدم الواي فاي أو فعّل بيانات الجوال للمزامنة.',
  'battery_saver': 'توفير البطارية يوقف المزامنة التلقائية عبر الإنترنت. اختر «مزامنة الآن» للمتابعة.',
  'clock_skew': 'يختلف الوقت بين الجهازين. اضبط التاريخ والوقت والمنطقة الزمنية على الجهازين ثم أعد المحاولة.',
  'cloud_not_configured': 'تعذّر إعداد خدمة المزامنة. حدّث ورقتك أو تواصل مع الدعم.',
};

Future<String> codeFor(http.Client client, {required bool networkPresent}) async {
  final c = RelayHttpClient(
    appBase: Uri.parse('https://relay.test/api/v1/projects/p/envs/prod/apps/waraqatak/'),
    projectKey: 'test-key',
    identity: await DeviceIdentity.generate(),
    group: 'a' * 32,
    installationKey: 'b' * 64,
    client: client,
  );
  try {
    await c.status();
    return 'no_error';
  } on Object catch (e) {
    return SyncIssues.classify(e, networkPresent: networkPresent);
  }
}

http.Client answer(int status, Object body, {String contentType = 'application/json'}) => MockClient(
  (_) async => http.Response(body is String ? body : jsonEncode(body), status, headers: {'content-type': contentType}),
);

http.Client failing(Object error) => MockClient((_) async => throw error);

void main() {
  test('no network at all after a failed request -> offline', () async {
    final code = await codeFor(failing(SocketException('x')), networkPresent: false);
    expect(code, 'offline');
    expect(l.syncErrorText(code), ar['offline']);
  });

  test('network present but DNS/connect fails -> server_unreachable', () async {
    final code = await codeFor(failing(SocketException('Failed host lookup')), networkPresent: true);
    expect(code, 'server_unreachable');
    expect(l.syncErrorText(code), ar['server_unreachable']);
  });

  test('timeout with network present -> server_unreachable', () async {
    final code = await codeFor(failing(TimeoutException('t')), networkPresent: true);
    expect(code, 'server_unreachable');
    expect(l.syncErrorText(code), ar['server_unreachable']);
  });

  test('TLS handshake failure -> server_unreachable', () async {
    final code = await codeFor(failing(const HandshakeException('h')), networkPresent: true);
    expect(code, 'server_unreachable');
    expect(l.syncErrorText(code), ar['server_unreachable']);
  });

  test('relay route missing (404 JSON) -> relay_route_missing', () async {
    final code = await codeFor(answer(404, {'ok': false, 'code': 'not_found', 'message_key': 'x'}), networkPresent: true);
    expect(code, 'relay_route_missing');
    expect(l.syncErrorText(code), ar['relay_route_missing']);
  });

  test('relay route missing (404 web page) -> relay_route_missing', () async {
    final code = await codeFor(answer(404, '<html><body>error</body></html>', contentType: 'text/html'), networkPresent: true);
    expect(code, 'relay_route_missing');
    expect(l.syncErrorText(code), ar['relay_route_missing']);
  });

  test('sync switched off by the server -> sync_disabled', () async {
    final code = await codeFor(answer(503, {'ok': false, 'code': 'sync_disabled', 'message_key': 'x'}), networkPresent: true);
    expect(code, 'sync_disabled');
    expect(l.syncErrorText(code), ar['sync_disabled']);
  });

  test('relay switched off, Wi-Fi possible -> relay_disabled', () async {
    final code = await codeFor(answer(503, {'ok': false, 'code': 'relay_disabled', 'message_key': 'x'}), networkPresent: true);
    expect(code, 'relay_disabled');
    expect(l.syncErrorText(code), ar['relay_disabled']);
  });

  test('key lacks sync.use (403 denied) -> key_scope_missing', () async {
    final code = await codeFor(answer(403, {'ok': false, 'code': 'denied', 'message_key': 'x'}), networkPresent: true);
    expect(code, 'key_scope_missing');
    expect(l.syncErrorText(code), ar['key_scope_missing']);
  });

  test('protocol too old -> protocol_mismatch', () async {
    final code = await codeFor(answer(422, {'ok': false, 'code': 'protocol_mismatch', 'message_key': 'x'}), networkPresent: true);
    expect(code, 'protocol_mismatch');
    expect(l.syncErrorText(code), ar['protocol_mismatch']);
  });

  test('licence stale after the hello retry -> licence_stale', () async {
    final code = await codeFor(answer(428, {'ok': false, 'code': 'hello_required', 'message_key': 'x'}), networkPresent: true);
    expect(code, 'licence_stale');
    expect(l.syncErrorText(code), ar['licence_stale']);
  });

  test('licence invalid -> licence_invalid', () async {
    final code = await codeFor(answer(402, {'ok': false, 'code': 'licence_required', 'message_key': 'x'}), networkPresent: true);
    expect(code, 'licence_invalid');
    expect(l.syncErrorText(code), ar['licence_invalid']);
  });

  test('clock skew -> clock_skew', () async {
    final code = await codeFor(answer(401, {'ok': false, 'code': 'clock_skew', 'message_key': 'x'}), networkPresent: true);
    expect(code, 'clock_skew');
    expect(l.syncErrorText(code), ar['clock_skew']);
  });

  test('server busy (429) -> server_busy', () async {
    final code = await codeFor(answer(429, {'ok': false, 'code': 'rate_limited', 'message_key': 'x'}), networkPresent: true);
    expect(code, 'server_busy');
    expect(l.syncErrorText(code), ar['server_busy']);
  });

  test('server error page (500) -> server_busy', () async {
    final code = await codeFor(answer(500, '<html><body>error</body></html>', contentType: 'text/html'), networkPresent: true);
    expect(code, 'server_busy');
    expect(l.syncErrorText(code), ar['server_busy']);
  });

  test('the owner\'s policies have their own messages', () {
    expect(l.syncErrorText(SyncIssues.mobileDataOff), ar['mobile_data_off']);
    expect(ar['mobile_data_off'], startsWith('المزامنة عبر بيانات الجوال متوقفة'));
    expect(l.syncErrorText(SyncIssues.batterySaver), ar['battery_saver']);
    expect(l.syncErrorText(SyncIssues.licenceLegacyKey), ar['licence_legacy_key']);
    expect(l.syncErrorText(SyncIssues.licenceNotActivated), ar['licence_not_activated']);
    expect(l.syncErrorText(SyncIssues.cloudNotConfigured), ar['cloud_not_configured']);
    expect(ar['clock_skew'], startsWith('يختلف الوقت بين الجهازين'));
  });

  test('an unknown relay code is preserved for diagnostics but hidden in ordinary text', () async {
    final code = await codeFor(answer(409, {'ok': false, 'code': 'strange_thing'}), networkPresent: true);
    expect(code, 'strange_thing');
    expect(l.syncErrorText(code), isNot(contains('strange_thing')));
    expect(l.syncErrorText(code), 'تعذّر إكمال المزامنة. أعد المحاولة، وإن تكررت المشكلة فأرسل التقرير إلى الدعم.');
  });

  test('shop quota and transfer size have distinct recovery steps in both languages', () {
    final en = AppLocalizations('en');
    expect(l.syncErrorText('group_quota'), 'امتلأت مساحة المزامنة المخصّصة للمحل. تواصل مع الدعم لزيادة المساحة.');
    expect(l.syncErrorText('too_large'), 'تعذّر نقل بعض البيانات لأن حجمها يتجاوز الحد المسموح. حدّث ورقتك على الجهازين، وإن تكرر ذلك فأرسل التقرير إلى الدعم.');
    expect(en.syncErrorText('group_quota'), 'The shop’s sync storage is full. Contact support for more space.');
    expect(en.syncErrorText('too_large'), 'Some data exceeds the transfer size limit. Update Waraqatak on both devices. If this continues, send the report to support.');
    for (final locale in [l, en]) {
      expect(locale.syncErrorText('group_quota'), isNot(locale.syncErrorText('too_large')));
    }
  });

  test('"no internet" appears only for the offline case', () {
    final all = {...ar.keys, 'transport', 'pc_not_found', 'unknown_x', 'device_revoked', 'qr_expired'};
    for (final c in all) {
      final t = l.syncErrorText(c);
      final saysNoInternet = t.contains('لا يوجد اتصال بالإنترنت') || t.contains('اتصل بالإنترنت');
      expect(saysNoInternet, c == SyncIssues.offline, reason: '$c: $t');
    }
  });

  test('the network flag is only used after a failure, to name it', () {
    expect(SyncIssues.network(false), SyncIssues.offline);
    expect(SyncIssues.network(true), SyncIssues.serverUnreachable);
    // An HTTP answer means the network worked, whatever the flag says.
    expect(SyncIssues.fromHttp(403, 'denied'), SyncIssues.keyScopeMissing);
    expect(SyncIssues.classify(const RelayError(503, 'relay_disabled'), networkPresent: false), 'relay_disabled');
  });

  test('relay trace keeps the route, status and server date only', () {
    final t = RelayTrace();
    t.record(Uri.parse('https://relay.test/api/v1/projects/p/envs/prod/apps/waraqatak/sync/pair/get?x=secret'), 'http_200',
        date: 'Wed, 23 Dec 2026 01:04:51 GMT');
    expect(t.lastByRoute, {'sync/pair/get': 'http_200'});
    expect(t.lastServerDate, DateTime.utc(2026, 12, 23, 1, 4, 51));
    expect(t.clockSkew, isNotNull);
  });
}
