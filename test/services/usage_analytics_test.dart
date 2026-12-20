import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:warqatek/services/analytics/analytics_service.dart';
import 'package:warqatek/services/analytics/cloud_analytics_sink.dart';
import 'package:warqatek/services/analytics/usage_analytics.dart';
import 'package:warqatek/services/analytics/usage_events.dart';
import 'package:warqatek/services/cloud/cloud_clients.dart';

class _Sink implements AnalyticsSink {
  final List<String> names = [];
  bool optedOut = false;
  @override
  Future<void> initialize({required String projectKey, bool autoFirstOpen = false}) async {}
  @override
  void track(String event, {Map<String, dynamic>? properties}) {
    if (!optedOut) names.add(event);
  }
  @override
  Future<void> reportCrash(String message, String stack) async {}
  @override
  Future<void> optOut() async => optedOut = true;
  @override
  Future<void> optIn() async => optedOut = false;
  @override
  void dispose() {}
}

/// Usage names through the Cloud SDK sink: fixed whitelist, consent as the
/// only gate, a bounded queue and a flush when the app goes to the background.
/// No SQLite and no native plugins.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final key = 'ecp_${'d' * 64}';
  late List<http.Request> requests;

  Future<void> reset() async {
    SharedPreferences.setMockInitialValues({});
    await UsageAnalytics.instance.resetForTesting();
    requests = [];
    CloudClients.debugUse(
      publicKey: key,
      client: MockClient((r) async {
        requests.add(r);
        return http.Response(jsonEncode({'ok': true, 'accepted': 1}), 200, headers: {'content-type': 'application/json'});
      }),
    );
  }

  setUp(reset);
  tearDown(() async {
    await UsageAnalytics.instance.resetForTesting();
    AnalyticsService.instance.resetForTesting();
    CloudClients.debugReset();
  });

  group('whitelist', () {
    test('is fixed, valid for the cloud route and within its 40 names a day', () {
      final route = RegExp(r'^[a-z][a-z0-9_]{1,39}$');
      expect(UsageEvents.all.length, lessThanOrEqualTo(UsageEvents.cloudDailyLimit));
      for (final n in UsageEvents.all) {
        expect(route.hasMatch(n), isTrue, reason: n);
      }
      expect(UsageEvents.all, containsAll(['session_end', 'ms_first_invoice', 'screen_home', 'first_open']));
    });

    test('every name AnalyticsService can produce is on the list', () {
      for (final e in AnalyticsEvent.values) {
        final names = <String>{AnalyticsService.wireName(e, null)};
        for (final t in ['invoice', 'purchase', 'quotation', 'receipt', 'expense', 'custom']) {
          names.add(AnalyticsService.wireName(e, {'type': t}));
        }
        for (final ok in [true, false]) {
          names.add(AnalyticsService.wireName(e, {'ok': ok}));
        }
        for (final s in UsageEvents.screens) {
          names.add(AnalyticsService.wireName(e, {'screen': s}));
        }
        for (final n in names) {
          // Events dropped to stay under the daily limit, and the bare names
          // used when a property is missing, are not sent: the sink refuses them.
          if (const {'screen_viewed', 'feature_used', 'error_report', 'document_created', 'activation_result'}.contains(n)) {
            expect(UsageEvents.isAllowed(n), isFalse, reason: n);
          } else {
            expect(UsageEvents.isAllowed(n), isTrue, reason: n);
          }
        }
      }
    });

    test('names with ids, free text or other shapes are refused by the sink', () async {
      final sink = CloudAnalyticsSink(maxQueue: 50);
      await sink.initialize(projectKey: 'x');
      for (final bad in ['customer_12345', 'Invoice', 'rogue_event', 'ms_first_sale', 'screen_secret', 'a b', '']) {
        sink.track(bad);
      }
      sink.track('document_created_invoice');
      expect(sink.pending, ['document_created_invoice']);
      sink.dispose();
    });
  });

  group('consent is the only gate', () {
    test('nothing is queued or sent with consent off, and milestones are not recorded', () async {
      final sink = _Sink();
      AnalyticsService.instance.setSinkForTesting(sink);
      AnalyticsService.instance.setProjectKeyForTesting('ak_test');
      await AnalyticsService.instance.initialize(); // default: consent off
      expect(AnalyticsService.instance.trackUsage('session_end'), isFalse);
      UsageAnalytics.instance.enable();
      UsageAnalytics.instance.milestone(UsageMilestone.firstItem);
      AnalyticsService.instance.track(AnalyticsEvent.productSaved, {'type': 'x'});
      expect(sink.names, isEmpty);
      expect(UsageAnalytics.instance.sentMilestones, isEmpty);
      expect(requests, isEmpty);
    });

    test('with consent on only whitelisted names go out; a name off the list is refused', () async {
      final sink = _Sink();
      AnalyticsService.instance.setSinkForTesting(sink);
      AnalyticsService.instance.setProjectKeyForTesting('ak_test');
      await AnalyticsService.instance.initialize(forceEnable: true);
      expect(AnalyticsService.instance.trackUsage('session_end'), isTrue);
      expect(AnalyticsService.instance.trackUsage('customer_42'), isFalse);
      expect(sink.names, ['session_end']);
    });

    test('turning consent off drops the milestones that were remembered', () async {
      final sink = _Sink();
      AnalyticsService.instance.setSinkForTesting(sink);
      AnalyticsService.instance.setProjectKeyForTesting('ak_test');
      await AnalyticsService.instance.initialize(forceEnable: true);
      UsageAnalytics.instance.enable();
      await pumpEventQueue();
      UsageAnalytics.instance.milestone(UsageMilestone.firstCustomer);
      await pumpEventQueue();
      expect(sink.names, ['ms_first_customer']);
      expect((await SharedPreferences.getInstance()).getStringList(UsageAnalytics.kMilestones), ['ms_first_customer']);
      await AnalyticsService.instance.setConsent(false);
      expect(UsageAnalytics.instance.sentMilestones, isEmpty);
      expect((await SharedPreferences.getInstance()).containsKey(UsageAnalytics.kMilestones), isFalse);
      expect(sink.optedOut, isTrue);
    });
  });

  group('milestones', () {
    test('each is sent once; app events map to them by name and document type only', () async {
      final sink = _Sink();
      AnalyticsService.instance.setSinkForTesting(sink);
      AnalyticsService.instance.setProjectKeyForTesting('ak_test');
      await AnalyticsService.instance.initialize(forceEnable: true);
      UsageAnalytics.instance.enable();
      await pumpEventQueue();
      UsageAnalytics.instance.onEvent('product_saved', null);
      UsageAnalytics.instance.onEvent('product_saved', null);
      UsageAnalytics.instance.onEvent('contact_saved', null);
      UsageAnalytics.instance.onEvent('document_created', {'type': 'quotation'});
      UsageAnalytics.instance.onEvent('document_created', {'type': 'invoice', 'has_payment': true});
      UsageAnalytics.instance.onEvent('report_opened', null);
      UsageAnalytics.instance.onEvent('csv_exported', null);
      expect(sink.names, ['ms_first_item', 'ms_first_customer', 'ms_first_invoice', 'ms_first_payment', 'ms_first_report']);
    });
  });

  group('queue and flush', () {
    test('the queue is capped and drops the oldest names', () async {
      final sink = CloudAnalyticsSink(maxQueue: 3, flushInterval: const Duration(hours: 1));
      await sink.initialize(projectKey: 'x');
      for (final n in ['product_saved', 'contact_saved', 'pdf_shared', 'csv_exported', 'report_opened']) {
        sink.track(n);
      }
      expect(sink.pending, ['pdf_shared', 'csv_exported', 'report_opened']);
      sink.dispose();
    });

    test('going to the background ends the session and flushes the queue', () async {
      final sink = CloudAnalyticsSink(flushInterval: const Duration(hours: 1));
      AnalyticsService.instance.setSinkForTesting(sink);
      AnalyticsService.instance.setProjectKeyForTesting('ak_test');
      await AnalyticsService.instance.initialize(forceEnable: true);
      UsageAnalytics.instance.enable();
      await pumpEventQueue();
      requests.clear();
      AnalyticsService.instance.track(AnalyticsEvent.stocktakeFinalized);
      UsageAnalytics.instance.didChangeAppLifecycleState(AppLifecycleState.paused);
      await pumpEventQueue();
      expect(requests, isNotEmpty);
      final names = requests.expand((r) => (jsonDecode(r.body)['events'] as List).cast<String>()).toList();
      expect(names, containsAll(['session_end', 'stocktake_finalized']));
      expect(requests.every((r) => r.url.path.endsWith('/events')), isTrue);
      expect(sink.pending, isEmpty);
    });

    test('coming back after the grace time starts a new session, a short pause does not', () async {
      final sink = _Sink();
      AnalyticsService.instance.setSinkForTesting(sink);
      AnalyticsService.instance.setProjectKeyForTesting('ak_test');
      await AnalyticsService.instance.initialize(forceEnable: true);
      var now = DateTime(2026, 12, 1, 10);
      UsageAnalytics.instance.setClockForTesting(() => now);
      UsageAnalytics.instance.enable();
      await pumpEventQueue();
      UsageAnalytics.instance.didChangeAppLifecycleState(AppLifecycleState.paused);
      now = now.add(const Duration(minutes: 1));
      UsageAnalytics.instance.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(sink.names, ['session_end']);
      UsageAnalytics.instance.didChangeAppLifecycleState(AppLifecycleState.paused);
      now = now.add(const Duration(minutes: 10));
      UsageAnalytics.instance.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(sink.names, ['session_end', 'session_end', 'app_opened']);
    });
  });
}
