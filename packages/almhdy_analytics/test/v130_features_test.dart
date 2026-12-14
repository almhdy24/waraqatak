import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:almhdy_analytics/almhdy_analytics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('almhdy_v130_');
    AlmHdyAnalytics.resetForTesting();
  });

  tearDown(() {
    AlmHdyAnalytics.resetForTesting();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('first_open fires exactly once and carries the raw referrer', () async {
    final c = AlmHdyAnalytics.instance;
    await c.initialize(
        projectKey: 'k', storagePath: '${tempDir.path}/b.json', batchSize: 50);
    await c.trackFirstOpen(installReferrer: 'utm_source=fb&utm_campaign=x');
    await c.trackFirstOpen(installReferrer: 'utm_source=other');
    final opens = c.queue.where((e) => e.event == 'first_open').toList();
    expect(opens.length, 1);
    expect(opens.first.properties['install_referrer'],
        'utm_source=fb&utm_campaign=x');
  });

  test('flush sends sent_at, locale/tz and the debug flag', () async {
    Map<String, dynamic>? sent;
    AlmHdyAnalytics.httpClient = MockClient((req) async {
      sent = jsonDecode(req.body) as Map<String, dynamic>;
      return http.Response('{}', 202);
    });
    final c = AlmHdyAnalytics.instance;
    await c.initialize(
        projectKey: 'k', storagePath: '${tempDir.path}/b2.json', batchSize: 50);
    c.track('app_open');
    await c.flush(force: true);
    final ev = (sent!['events'] as List).first as Map<String, dynamic>;
    expect(ev['sent_at'], isNotNull);
    expect(ev['tz_offset_min'], isA<int>());
    expect(ev['debug'], true); // tests run in debug mode
    expect(c.queueLength, 0);
  });

  test('envelopeExtras false keeps the 1.2.0 wire format', () async {
    Map<String, dynamic>? sent;
    AlmHdyAnalytics.httpClient = MockClient((req) async {
      sent = jsonDecode(req.body) as Map<String, dynamic>;
      return http.Response('{}', 202);
    });
    final c = AlmHdyAnalytics.instance;
    await c.initialize(
        projectKey: 'k',
        storagePath: '${tempDir.path}/b6.json',
        batchSize: 50,
        deviceClass: 'phone',
        envelopeExtras: false);
    c.track('app_open');
    await c.flush(force: true);
    final ev = (sent!['events'] as List).first as Map<String, dynamic>;
    for (final k in ['sent_at', 'locale', 'tz_offset_min', 'device_class', 'debug']) {
      expect(ev.containsKey(k), isFalse, reason: k);
    }
    expect(ev['event'], 'app_open');
  });

  test('non-retryable 422 drops the batch, 500 keeps it', () async {
    var code = 422;
    AlmHdyAnalytics.httpClient =
        MockClient((req) async => http.Response('x', code));
    final c = AlmHdyAnalytics.instance;
    await c.initialize(
        projectKey: 'k', storagePath: '${tempDir.path}/b3.json', batchSize: 50);
    c.track('a');
    await c.flush(force: true);
    expect(c.queueLength, 0);
    code = 500;
    c.track('b');
    await c.flush(force: true);
    expect(c.queueLength, 1);
  });

  test('corrupt buffer file is survived and a fresh install id is created',
      () async {
    final f = File('${tempDir.path}/b4.json')..writeAsStringSync('{not json');
    final c = AlmHdyAnalytics.instance;
    await c.initialize(projectKey: 'k', storagePath: f.path);
    expect(c.installationId, isNotEmpty);
    expect(c.queueLength, 0);
  });

  test('super properties are attached and PII keys are still stripped', () async {
    final c = AlmHdyAnalytics.instance;
    await c.initialize(
        projectKey: 'k', storagePath: '${tempDir.path}/b5.json', batchSize: 50);
    c.setSuperProperties({'plan': 'pro', 'email': 'a@b.c'});
    c.track('x');
    final p = c.queue.last.properties;
    expect(p['plan'], 'pro');
    expect(p.containsKey('email'), isFalse);
  });
}
