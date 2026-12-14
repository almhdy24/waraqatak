import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:warqatek/services/analytics/v2/pa_contract.dart';
import 'package:warqatek/services/analytics/v2/pa_queue.dart';
import 'package:warqatek/services/analytics/v2/pa_referrer.dart';
import 'package:warqatek/services/analytics/v2/product_analytics.dart';

const _install = '55b6b7c8-acc7-4d2f-8db5-4db2940f563c';
const _session = 'd1146973-1446-49a0-8f38-6678aa157e77';

int _n = 0;
String _id() {
  _n++;
  final hex = _n.toRadixString(16).padLeft(12, '0');
  return 'dd43e658-c0dc-420c-987d-$hex';
}

Map<String, Object?> _event(
  String name, {
  Map<String, Object?>? props,
  DateTime? at,
}) {
  final t = (at ?? DateTime.now()).toUtc().toIso8601String();
  return {
    'event': name,
    'event_id': _id(),
    'session_id': _session,
    'install_id': _install,
    'ts': '${t.substring(0, 19)}.123Z',
    'app_version': '1.5.0',
    'build': '33',
    'locale': 'ar',
    'device_class': 'phone',
    'os': 'android',
    'os_version': '14',
    if (props != null) 'properties': props,
  };
}

class _Server {
  final List<List<Map<String, dynamic>>> batches = [];
  final List<Map<String, String>> headers = [];
  http.Response Function(List<Map<String, dynamic>> events) reply;
  _Server(this.reply);

  MockClient client() => MockClient((req) async {
    final body = jsonDecode(req.body) as Map<String, dynamic>;
    final events = (body['events'] as List).cast<Map<String, dynamic>>();
    batches.add(events);
    headers.add(req.headers);
    return reply(events);
  });
}

http.Response _results(List<String> statuses, {Map<String, String>? h}) =>
    http.Response(
      jsonEncode({
        'accepted': statuses.where((s) => s == 'accepted').length,
        'duplicates': statuses.where((s) => s == 'duplicate').length,
        'results': [
          for (final s in statuses)
            {
              'status': s,
              if (s == 'rejected') 'reason': 'invalid_event',
              if (s == 'deferred') 'reason': 'install_limit',
            },
        ],
        'ignored': 0,
      }),
      200,
      headers: h ?? const {},
    );

/// Store whose writes block until [release] (models a slow disk).
class _SlowStore implements PaQueueStore {
  String? data;
  int writesStarted = 0;
  int _active = 0;
  int maxConcurrent = 0;
  final List<Completer<void>> _gates = [];

  void release() {
    for (final g in _gates) {
      if (!g.isCompleted) {
        g.complete();
        return;
      }
    }
  }

  @override
  Future<String?> read() async => data;

  @override
  Future<void> write(String d) async {
    writesStarted++;
    _active++;
    maxConcurrent = _active > maxConcurrent ? _active : maxConcurrent;
    final gate = Completer<void>();
    _gates.add(gate);
    await gate.future;
    data = d; // the rename lands after the wait
    _active--;
  }

  @override
  Future<void> clear() async => data = null;
}

PaUploader _uploader(
  _Server s, {
  PaQueueStore? store,
  DateTime Function()? clock,
}) => PaUploader(
  store: store ?? PaMemoryStore(),
  endpoint: Uri.parse('https://example.invalid/api/v1/analytics/v2/events'),
  projectKey: 'ak_test_key_1234567890',
  clientFactory: s.client,
  clock: clock,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('contract', () {
    test('dwell buckets match the server boundaries (lower inclusive)', () {
      expect(PaContract.dwellBucket(0), 'lt_2s');
      expect(PaContract.dwellBucket(1999), 'lt_2s');
      expect(PaContract.dwellBucket(2000), '2_5s');
      expect(PaContract.dwellBucket(5000), '5_15s');
      expect(PaContract.dwellBucket(15000), '15_30s');
      expect(PaContract.dwellBucket(30000), '30_60s');
      expect(PaContract.dwellBucket(60000), '60_120s');
      expect(PaContract.dwellBucket(120000), '120_300s');
      expect(PaContract.dwellBucket(300000), 'gte_300s');
    });

    test('validation mirrors server rules', () {
      expect(PaContract.isValidEvent(_event('session_start')), isTrue);
      expect(
        PaContract.isValidEvent(
          _event(
            'screen_view',
            props: {
              'screen': 'home',
              'previous_screen': null,
              'dwell_bucket': 'lt_2s',
              'quick_bounce': true,
            },
          ),
        ),
        isTrue,
      );
      // quick_bounce must be true exactly for lt_2s.
      expect(
        PaContract.isValidEvent(
          _event(
            'screen_view',
            props: {
              'screen': 'home',
              'previous_screen': null,
              'dwell_bucket': '2_5s',
              'quick_bounce': true,
            },
          ),
        ),
        isFalse,
      );
      expect(PaContract.isValidEvent(_event('unknown_event')), isFalse);
      expect(
        PaContract.isValidEvent(_event('feature_used', props: {'name': 'x'})),
        isFalse,
      );
      expect(
        PaContract.isValidEvent(
          _event('error', props: {'code': 'network', 'message': 'boom'}),
        ),
        isFalse,
      );
      expect(
        PaContract.isValidEvent({..._event('session_start'), 'amount': 5}),
        isFalse,
      );
      expect(
        PaContract.isValidEvent({..._event('session_start'), 'locale': 'AR'}),
        isFalse,
      );
    });
  });

  group('referrer', () {
    test('maps components independently, unknown when missing', () {
      expect(PaReferrer.map('utm_source=google-play&utm_medium=organic'), {
        'source': 'google_play',
        'medium': 'organic',
        'campaign': 'unknown',
      });
      expect(PaReferrer.map(null), {
        'source': 'unknown',
        'medium': 'unknown',
        'campaign': 'unknown',
      });
      expect(PaReferrer.map('gclid=abc123')['medium'], 'paid');
      // Unregistered campaign slugs are never sent.
      expect(
        PaReferrer.map('utm_source=fb&utm_campaign=secret_promo')['campaign'],
        'unknown',
      );
      expect(PaReferrer.map('utm_source=evil.example')['source'], 'unknown');
      for (final raw in ['%%%', 'a=b=c&&', 'utm_medium=cpc']) {
        final m = PaReferrer.map(raw);
        expect(PaContract.sources, contains(m['source']));
        expect(PaContract.mediums, contains(m['medium']));
      }
    });
  });

  group('uploader per-event outcomes', () {
    test(
      'drops accepted/duplicate/rejected, keeps deferred and unacked',
      () async {
        final s = _Server(
          (_) => _results(['accepted', 'duplicate', 'rejected', 'deferred']),
        );
        final up = _uploader(s);
        final evs = [for (var i = 0; i < 5; i++) _event('session_start')];
        evs.forEach(up.enqueue);
        final status = await up.flush();
        expect(status, PaUploadStatus.partial);
        // Index 3 deferred, index 4 had no result: both kept, in order.
        expect(up.pending.map((e) => e['event_id']), [
          evs[3]['event_id'],
          evs[4]['event_id'],
        ]);
        // Deferred => wait before retrying; no immediate resend.
        expect(up.notBefore, isNotNull);
        expect(await up.flush(), PaUploadStatus.retryLater);
        expect(s.batches, hasLength(1));
        expect(s.headers.single['x-project-key'], 'ak_test_key_1234567890');
        expect(s.headers.single.containsKey('origin'), isFalse);
      },
    );

    test('a partial ack never resends acknowledged events', () async {
      var now = DateTime.now();
      var round = 0;
      final s = _Server((events) {
        round++;
        if (round == 1) return _results(['accepted', 'deferred', 'accepted']);
        return _results(List.filled(events.length, 'accepted'));
      });
      final up = _uploader(s, clock: () => now);
      final evs = [for (var i = 0; i < 3; i++) _event('session_start')];
      evs.forEach(up.enqueue);
      await up.flush();
      now = now.add(const Duration(minutes: 2));
      await up.flush();
      expect(s.batches, hasLength(2));
      expect(s.batches[1].map((e) => e['event_id']), [evs[1]['event_id']]);
      expect(up.length, 0);
    });

    test('429 keeps every event and honours a long Retry-After', () async {
      final now = DateTime.utc(2026, 12, 13, 12);
      final s = _Server(
        (events) => http.Response(
          jsonEncode({'error': 'rate_limited'}),
          429,
          headers: {'retry-after': '43200'},
        ),
      );
      final up = _uploader(s, clock: () => now);
      up.enqueue(_event('session_start', at: now));
      expect(await up.flush(), PaUploadStatus.rateLimited);
      expect(up.length, 1);
      expect(up.notBefore, now.add(const Duration(hours: 12)));
      expect(await up.flush(), PaUploadStatus.retryLater);
      expect(s.batches, hasLength(1));
    });

    test('Retry-After survives a restart through the store', () async {
      final store = PaMemoryStore();
      final now = DateTime.now();
      final s = _Server(
        (_) => http.Response('{}', 429, headers: {'retry-after': '600'}),
      );
      final up = _uploader(s, store: store, clock: () => now);
      up.enqueue(_event('session_start', at: now));
      await up.flush();
      final again = _uploader(s, store: store, clock: () => now);
      await again.load();
      expect(again.length, 1);
      expect(await again.flush(), PaUploadStatus.retryLater);
      expect(s.batches, hasLength(1));
    });

    test('server errors back off without losing events', () async {
      final s = _Server((_) => http.Response('{"error":"x"}', 503));
      final up = _uploader(s);
      up.enqueue(_event('session_start'));
      expect(await up.flush(), PaUploadStatus.retryLater);
      expect(up.length, 1);
    });

    test(
      '422/413 halve the batch, a single failing event is dropped',
      () async {
        final s = _Server((events) {
          if (events.any((e) => e['event'] == 'session_end')) {
            return http.Response('{"error":"invalid_batch"}', 422);
          }
          return _results(List.filled(events.length, 'accepted'));
        });
        final up = _uploader(s);
        up.enqueue(_event('session_start'));
        up.enqueue(_event('session_end', props: {'duration_seconds': 3}));
        await up.flush(maxBatches: 10);
        expect(up.length, 0);
        expect(s.batches.first, hasLength(2));
        expect(s.batches.last.single['event'], 'session_end');
      },
    );

    test('401 stops uploading but keeps the queue', () async {
      final s = _Server((_) => http.Response('{"error":"unauthorized"}', 401));
      final up = _uploader(s);
      up.enqueue(_event('session_start'));
      expect(await up.flush(), PaUploadStatus.configError);
      expect(await up.flush(), PaUploadStatus.idle);
      expect(up.length, 1);
      expect(s.batches, hasLength(1));
    });

    test(
      'response without results acknowledges the batch (older server)',
      () async {
        final s = _Server(
          (_) =>
              http.Response('{"accepted":1,"duplicates":0,"ignored":0}', 202),
        );
        final up = _uploader(s);
        up.enqueue(_event('session_start'));
        expect(await up.flush(), PaUploadStatus.sent);
        expect(up.length, 0);
      },
    );

    test('ignored debug batch (empty results) is acknowledged once', () async {
      final s = _Server(
        (events) => http.Response(
          jsonEncode({
            'accepted': 0,
            'duplicates': 0,
            'results': [],
            'ignored': events.length,
          }),
          200,
        ),
      );
      final up = _uploader(s);
      up.enqueue(_event('session_start'));
      up.enqueue(_event('session_start'));
      expect(await up.flush(), PaUploadStatus.sent);
      expect(up.length, 0);
      expect(s.batches, hasLength(1));
    });

    test('deferred events are dropped after the attempt cap', () async {
      var now = DateTime.now();
      final s = _Server((_) => _results(['deferred']));
      final up = _uploader(s, clock: () => now);
      up.enqueue(_event('session_start', at: now));
      for (var i = 0; i < PaUploader.maxAttempts; i++) {
        await up.flush();
        now = now.add(const Duration(minutes: 2));
      }
      expect(up.length, 0);
      expect(s.batches, hasLength(PaUploader.maxAttempts));
    });

    test('batches hold at most 50 events', () async {
      final s = _Server(
        (events) => _results(List.filled(events.length, 'accepted')),
      );
      final up = _uploader(s);
      for (var i = 0; i < 120; i++) {
        up.enqueue(_event('session_start'));
      }
      await up.flush(maxBatches: 10);
      expect(s.batches.map((b) => b.length), [50, 50, 20]);
    });

    test(
      'drop-oldest beyond the cap; stale and invalid events are not queued',
      () async {
        final s = _Server((_) => http.Response('', 503));
        final up = _uploader(s);
        final first = _event('session_start');
        up.enqueue(first);
        for (var i = 0; i < PaUploader.maxQueueEvents; i++) {
          up.enqueue(_event('session_start'));
        }
        expect(up.length, PaUploader.maxQueueEvents);
        expect(up.pending.first['event_id'], isNot(first['event_id']));
        final stale = _event(
          'session_start',
          at: DateTime.now().subtract(const Duration(days: 31)),
        );
        expect(up.enqueue(stale), isFalse);
        expect(up.length, PaUploader.maxQueueEvents);
        expect(
          () => up.enqueue({..._event('session_start'), 'name': 'Ali'}),
          throwsA(isA<AssertionError>()),
        );
      },
    );

    test(
      'clear() during an upload drops the queue and ignores the reply',
      () async {
        late PaUploader up;
        final store = PaMemoryStore();
        up = PaUploader(
          store: store,
          endpoint: Uri.parse('https://example.invalid/e'),
          projectKey: 'ak_test_key_1234567890',
          clientFactory: () => MockClient((req) async {
            await up.clear();
            return _results(['deferred']);
          }),
        );
        up.enqueue(_event('session_start'));
        await up.flush();
        expect(up.length, 0);
        expect(store.data, isNull);
      },
    );

    test('opt-out racing a slow save never resurrects the queue', () async {
      final store = _SlowStore();
      final up = _uploader(_Server((e) => _results([])), store: store);
      up.enqueue(_event('session_start'));
      final saving = up.save();
      await pumpEventQueue();
      expect(store.writesStarted, 1, reason: 'write is in progress');
      final clearing = up.clear();
      store.release();
      await saving;
      await clearing;
      expect(store.data, isNull);
    });

    test('concurrent saves never write at the same time', () async {
      final store = _SlowStore();
      final up = _uploader(_Server((e) => _results([])), store: store);
      up.enqueue(_event('session_start'));
      final a = up.save();
      final b = up.save();
      await pumpEventQueue();
      store.release();
      await pumpEventQueue();
      store.release();
      await a;
      await b;
      expect(store.maxConcurrent, 1);
      expect(store.data, isNotNull);
    });

    test('file store creates its folder only on the first write', () async {
      final tmp = Directory.systemTemp.createTempSync('pa_store_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final store = PaFileStore(() async => tmp);
      final folder = Directory('${tmp.path}/product_analytics');
      expect(await store.read(), isNull);
      await store.clear();
      expect(folder.existsSync(), isFalse);
      await store.write('{}');
      expect(folder.existsSync(), isTrue);
      expect(await store.read(), '{}');
      await store.clear();
      expect(await store.read(), isNull);
    });
  });

  group('facade', () {
    late _Server server;
    late PaUploader up;
    final pa = ProductAnalytics.instance;

    setUp(() async {
      SharedPreferences.setMockInitialValues({'language': 'en'});
      server = _Server(
        (events) => _results(List.filled(events.length, 'accepted')),
      );
      up = _uploader(server);
      pa.configureForTesting(
        uploader: () => up,
        meta: {
          'app_version': '1.5.0',
          'build': '33',
          'locale': 'en',
          'device_class': 'phone',
          'os': 'android',
          'os_version': '14',
        },
        referrer: () => 'utm_source=google-play&utm_medium=organic',
      );
    });

    tearDown(() async => pa.resetForTesting());

    Future<void> drain() async {
      await up.flush(maxBatches: 10);
      await up.flush(maxBatches: 10);
    }

    List<String> sent() => [
      for (final b in server.batches)
        for (final e in b) e['event'] as String,
    ];

    test('start sends session_start and first_open once', () async {
      await pa.enable();
      await drain();
      expect(sent(), ['session_start', 'first_open']);
      final fo = server.batches.expand((b) => b).last;
      expect(fo['properties'], {
        'source': 'google_play',
        'medium': 'organic',
        'campaign': 'unknown',
      });
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(ProductAnalytics.kInstallId), fo['install_id']);
      // Every event carries only the contract envelope.
      for (final e in server.batches.expand((b) => b)) {
        expect(PaContract.isValidEvent(e.cast<String, Object?>()), isTrue);
      }
    });

    test(
      'milestones go out once per install; bridge maps legacy events',
      () async {
        await pa.enable();
        PaLegacyBridge.forward('document_created', {
          'type': 'invoice',
          'has_payment': true,
          'item_count_bucket': '1',
        });
        PaLegacyBridge.forward('document_created', {'type': 'invoice'});
        PaLegacyBridge.forward('product_saved', {'is_new': false});
        PaLegacyBridge.forward('contact_saved', {
          'kind': 'supplier',
          'is_new': true,
        });
        PaLegacyBridge.forward('trial_started', null);
        await drain();
        expect(
          sent().where((e) => e.startsWith('first_') || e == 'trial_started'),
          [
            'first_open',
            'first_invoice_saved',
            'first_payment_saved',
            'trial_started',
          ],
        );
      },
    );

    test('opt-out stops sending and wipes queue, ids and milestones', () async {
      server.reply = (_) => http.Response('', 503);
      await pa.enable();
      pa.milestone(PaMilestone.firstItemCreated);
      expect(up.length, greaterThan(0));
      await pa.disable();
      expect(up.length, 0);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(ProductAnalytics.kInstallId), isNull);
      expect(prefs.getStringList(ProductAnalytics.kMilestones), isNull);
      final before = server.batches.length;
      pa.milestone(PaMilestone.firstInvoiceSaved);
      pa.feature(PaFeature.backup);
      pa.error('network');
      expect(server.batches.length, before);
      expect(pa.isEnabled, isFalse);
    });

    test('opt-out while starting never ends up enabled', () async {
      final starting = pa.enable();
      await pa.disable();
      await starting;
      expect(pa.isEnabled, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(ProductAnalytics.kInstallId), isNull);
      await pa.enable();
      expect(pa.isEnabled, isTrue, reason: 'a later opt-in still starts');
    });

    test('opt-out and opt-in while reading the referrer send one first_open',
        () async {
      final slow = Completer<String?>();
      var calls = 0;
      pa.configureForTesting(
        uploader: () => up,
        meta: {
          'app_version': '1.5.0',
          'build': '33',
          'locale': 'en',
          'device_class': 'phone',
          'os': 'android',
          'os_version': '14',
        },
        referrer: () => ++calls == 1 ? slow.future : 'utm_source=google-play',
      );
      server.reply = (_) => http.Response('', 503); // keep events queued
      final first = pa.enable();
      await pumpEventQueue();
      expect(calls, 1, reason: 'first enable is waiting for the referrer');
      await pa.disable();
      up = _uploader(server);
      await pa.enable();
      slow.complete('utm_source=stale');
      await first;
      expect(pa.isEnabled, isTrue);
      final opens = up.pending.where((e) => e['event'] == 'first_open').toList();
      expect(opens.length, 1);
    });

    test('a new opt-in is a new install', () async {
      await pa.enable();
      final prefs = await SharedPreferences.getInstance();
      final first = prefs.getString(ProductAnalytics.kInstallId);
      await pa.disable();
      up = _uploader(server);
      await pa.enable();
      expect(prefs.getString(ProductAnalytics.kInstallId), isNot(first));
    });

    test('features without a registered label are not sent', () async {
      await pa.enable();
      pa.feature(PaFeature.barcodeScan);
      pa.feature(PaFeature.sharePdf);
      await drain();
      final features = server.batches
          .expand((b) => b)
          .where((e) => e['event'] == 'feature_used')
          .map((e) => (e['properties'] as Map)['name']);
      expect(features, ['pdf_export']);
    });

    test('errors are codes only and capped per session', () async {
      await pa.enable();
      for (var i = 0; i < 30; i++) {
        pa.error(i.isEven ? 'network' : 'not-a-code');
      }
      await drain();
      final errors = server.batches
          .expand((b) => b)
          .where((e) => e['event'] == 'error')
          .toList();
      expect(errors, hasLength(ProductAnalytics.maxErrorsPerSession));
      expect(errors.map((e) => (e['properties'] as Map)['code']).toSet(), {
        'network',
        'unknown',
      });
    });

    test(
      'a session left in the background is ended at the next start',
      () async {
        await pa.enable();
        final sid = pa.sessionId;
        pa.didChangeAppLifecycleState(AppLifecycleState.paused);
        // Process killed in the background: memory state is gone.
        final prefs = await SharedPreferences.getInstance();
        await Future<void>.delayed(Duration.zero);
        final pending = prefs.getString(ProductAnalytics.kPendingSession);
        expect(pending, isNotNull);
        await pa.disableForRestartForTesting();
        up = _uploader(server);
        await prefs.setString(ProductAnalytics.kPendingSession, pending!);
        await pa.enable();
        await up.flush(maxBatches: 10);
        final all = server.batches.expand((b) => b).toList();
        final end = all.lastWhere((e) => e['event'] == 'session_end');
        expect(end['session_id'], sid);
        expect(all.last['event'] == 'session_end', isFalse);
        expect(pa.sessionId, isNot(sid));
      },
    );
  });
}
