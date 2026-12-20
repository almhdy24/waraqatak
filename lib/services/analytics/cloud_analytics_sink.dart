import 'dart:async';

import 'package:elmahdi_cloud/elmahdi_cloud.dart' show CloudError;
import 'package:shared_preferences/shared_preferences.dart';

import '../cloud/cloud_clients.dart';
import 'analytics_service.dart';
import 'usage_events.dart';

/// Sends event names and crash reports to Elmahdi Cloud.
///
/// The cloud events route takes only names (`a-z`, digits and `_`, 2 to 40
/// characters, 25 per call, 40 distinct names per app per day), so event
/// properties are never sent. Names are queued in memory, flushed in batches,
/// and lost if the process dies before a flush: events are statistics, not
/// records. Nothing is sent while the user has not consented.
class CloudAnalyticsSink implements AnalyticsSink {
  CloudAnalyticsSink({
    this.flushInterval = const Duration(seconds: 30),
    this.maxQueue = 200,
  });

  /// Pref flag set once `first_open` was accepted by the server.
  static const String firstOpenSentKey = 'cloud_first_open_sent';
  static const int batchSize = 25;
  static final RegExp validName = RegExp(r'^[a-z][a-z0-9_]{1,39}$');

  final Duration flushInterval;
  final int maxQueue;
  final List<String> _queue = <String>[];
  Timer? _timer;
  bool _enabled = false;
  bool _flushing = false;

  /// Names waiting to be sent. Tests only.
  List<String> get pending => List.unmodifiable(_queue);

  @override
  Future<void> initialize({
    required String projectKey,
    bool autoFirstOpen = false,
  }) async {
    _enabled = CloudClients.isConfigured;
    if (_enabled && autoFirstOpen) {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (prefs.getBool(firstOpenSentKey) != true) _enqueue('first_open');
      } catch (_) {}
    }
    unawaited(flush());
  }

  @override
  void track(String event, {Map<String, dynamic>? properties}) {
    if (!_enabled) return;
    _enqueue(event);
    if (_queue.length >= batchSize) unawaited(flush());
  }

  void _enqueue(String name) {
    if (!validName.hasMatch(name) || !UsageEvents.isAllowed(name)) return;
    if (name == 'first_open' && _queue.contains(name)) return;
    if (_queue.length >= maxQueue) _queue.removeAt(0);
    _queue.add(name);
    _timer ??= Timer(flushInterval, () {
      _timer = null;
      unawaited(flush());
    });
  }

  /// Sends queued names. Failures keep the names for the next flush, except
  /// answers that can never succeed, which drop the batch.
  Future<void> flush() async {
    final app = CloudClients.app;
    if (!_enabled || app == null || _flushing || _queue.isEmpty) return;
    _flushing = true;
    try {
      while (_enabled && _queue.isNotEmpty) {
        final batch = _queue.take(batchSize).toList();
        try {
          await app.track(batch);
        } on CloudError catch (e) {
          // 429 and 5xx: keep and retry later. Anything else (bad name, daily
          // distinct-name limit) will not succeed on retry.
          if (!(e.retryable && e.code != 'event_limit')) {
            _drop(batch);
            continue;
          }
          return;
        } catch (_) {
          return; // offline or timeout: keep the queue
        }
        _drop(batch);
        if (batch.contains('first_open')) {
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setBool(firstOpenSentKey, true);
          } catch (_) {}
        }
      }
    } finally {
      _flushing = false;
    }
  }

  void _drop(List<String> batch) {
    for (final n in batch) {
      _queue.remove(n);
    }
  }

  @override
  Future<void> reportCrash(String message, String stack) async {
    final app = CloudClients.app;
    if (!_enabled || app == null) return;
    try {
      await app.reportCrash(
        message.isEmpty ? 'error' : message,
        StackTrace.fromString(stack),
      );
    } catch (_) {
      // Crash reporting must never throw or disrupt the app.
    }
  }

  @override
  Future<void> optOut() async {
    _enabled = false;
    _queue.clear();
    _timer?.cancel();
    _timer = null;
  }

  @override
  Future<void> optIn() async {
    _enabled = CloudClients.isConfigured;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _queue.clear();
    _enabled = false;
  }
}
