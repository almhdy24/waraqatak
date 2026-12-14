import 'dart:convert';
import 'dart:io';

import 'package:almhdy_analytics/almhdy_analytics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:warqatek/services/analytics/analytics_service.dart';

/// The legacy endpoint must receive exactly main's (SDK 1.2.0) envelope:
/// no sent_at/locale/tz_offset_min/device_class/debug, and the paywall
/// event keeps its production name.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('legacy_wire_');
    AlmHdyAnalytics.resetForTesting();
  });

  tearDown(() {
    AlmHdyAnalytics.resetForTesting();
    AlmHdyAnalytics.httpClient = null;
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('legacy sink sends the 1.2.0 envelope only', () async {
    Map<String, dynamic>? sent;
    AlmHdyAnalytics.httpClient = MockClient((req) async {
      sent = jsonDecode(req.body) as Map<String, dynamic>;
      return http.Response('{}', 202);
    });
    final sink = AlmHdyAnalyticsSink();
    await sink.initialize(
      projectKey: 'ak_test',
      appVersion: '1.0.0',
      platform: 'android',
      storagePath: '${tempDir.path}/buffer.json',
      debug: true,
    );
    sink.track('paywall_viewed', properties: {'feature': 'general'});
    await AlmHdyAnalytics.instance.flush(force: true);

    final events = (sent!['events'] as List).cast<Map<String, dynamic>>();
    expect(events.map((e) => e['event']), ['paywall_viewed']);
    for (final k in [
      'sent_at',
      'locale',
      'tz_offset_min',
      'device_class',
      'debug',
    ]) {
      expect(events.single.containsKey(k), isFalse, reason: k);
    }
  });

  test('paywall event keeps its production name', () {
    expect(AnalyticsEvent.paywallViewed.eventName, 'paywall_viewed');
    expect(
      AnalyticsEvent.values.map((e) => e.eventName),
      isNot(contains('feature_gate_shown')),
    );
  });
}
