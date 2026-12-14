import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'pa_contract.dart';

/// Persistence for the offline queue (file in production, memory in tests).
abstract class PaQueueStore {
  Future<String?> read();
  Future<void> write(String data);
  Future<void> clear();
}

class PaMemoryStore implements PaQueueStore {
  String? data;
  @override
  Future<String?> read() async => data;
  @override
  Future<void> write(String d) async => data = d;
  @override
  Future<void> clear() async => data = null;
}

/// Atomic JSON file (write to .tmp, then rename). The folder is created
/// only on the first write, so reading or clearing (e.g. at startup without
/// consent) never creates it.
class PaFileStore implements PaQueueStore {
  final Future<Directory> Function() dir;
  PaFileStore(this.dir);

  Future<File> _file({bool create = false}) async {
    final d = Directory('${(await dir()).path}/product_analytics');
    if (create && !d.existsSync()) d.createSync(recursive: true);
    return File('${d.path}/queue.json');
  }

  @override
  Future<String?> read() async {
    final f = await _file();
    return f.existsSync() ? f.readAsString() : null;
  }

  @override
  Future<void> write(String data) async {
    final f = await _file(create: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(data, flush: true);
    await tmp.rename(f.path);
  }

  @override
  Future<void> clear() async {
    final f = await _file();
    if (f.existsSync()) await f.delete();
    final tmp = File('${f.path}.tmp');
    if (tmp.existsSync()) await tmp.delete();
  }
}

class _Entry {
  final Map<String, Object?> event;
  final int bytes;
  int attempts;
  _Entry(this.event, [this.attempts = 0])
    : bytes = utf8.encode(jsonEncode(event)).length;
  String get id => event['event_id'] as String;
  Map<String, Object?> toJson() => {'e': event, 'a': attempts};
}

/// Outcome of one upload attempt, for tests and diagnostics.
enum PaUploadStatus {
  idle,
  sent,
  partial,
  retryLater,
  rateLimited,
  configError,
  shrunk,
}

/// Offline queue + batching uploader with per-event outcomes.
///
/// Rules (server contract, `ProductEventsController::record`):
/// * 200/202 with `results[i].status`: accepted / duplicate / rejected are
///   removed; deferred (and any event without a result) stay for a retry.
///   A batch is never resent as a whole after a partial ack: only the kept
///   events go out again, with their original ids and timestamps.
/// * 200/202 without `results` (older server, debug batch): whole batch acked.
/// * 429: nothing removed; wait Retry-After (may be until Khartoum midnight).
/// * 413 / 400 / 422: halve the batch; a single event that still fails is
///   dropped as poison so it cannot block the queue.
/// * 401 / 403 / 415: configuration problem; stop uploading until restart.
/// * 5xx, timeouts, no network: exponential backoff, events unchanged.
class PaUploader {
  static const int maxQueueEvents = 1000;
  static const int maxQueueBytes = 400 * 1024;
  static const Duration maxEventAge = Duration(days: 30);
  static const int maxAttempts = 8;
  static const Duration maxRetryAfter = Duration(hours: 26);

  final PaQueueStore store;
  final Uri endpoint;
  final String projectKey;
  final bool debugBatch;
  final http.Client Function() clientFactory;
  final DateTime Function() clock;

  PaUploader({
    required this.store,
    required this.endpoint,
    required this.projectKey,
    this.debugBatch = false,
    http.Client Function()? clientFactory,
    DateTime Function()? clock,
  }) : clientFactory = clientFactory ?? http.Client.new,
       clock = clock ?? DateTime.now;

  final List<_Entry> _queue = [];
  bool _loaded = false;
  bool _sending = false;
  bool _configError = false;
  int _batchCap = PaContract.maxBatchEvents;
  int _failures = 0;
  DateTime? _notBefore;
  Timer? _saveTimer;
  int _generation = 0;
  // Serializes store writes: two saves never share the .tmp file.
  Future<void> _io = Future.value();
  final Random _rnd = Random();

  int get length => _queue.length;
  DateTime? get notBefore => _notBefore;
  bool get isSending => _sending;
  @visibleForTesting
  List<Map<String, Object?>> get pending =>
      _queue.map((e) => e.event).toList(growable: false);

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = await store.read();
      if (raw == null || raw.isEmpty) return;
      final json = jsonDecode(raw);
      if (json is! Map) return;
      final na = json['not_before'];
      if (na is String) {
        final t = DateTime.tryParse(na);
        if (t != null && t.isAfter(clock())) _notBefore = t;
      }
      final list = json['events'];
      if (list is! List) return;
      final known = _queue.map((e) => e.id).toSet();
      final restored = <_Entry>[];
      for (final item in list) {
        if (item is! Map) continue;
        final e = item['e'];
        if (e is! Map) continue;
        final ev = e.cast<String, Object?>();
        if (!PaContract.isValidEvent(ev)) continue;
        if (known.contains(ev['event_id'])) continue;
        restored.add(_Entry(ev, (item['a'] as num?)?.toInt() ?? 0));
      }
      // Persisted events are older than anything enqueued since start.
      _queue.insertAll(0, restored);
      _trim(checkAge: true);
    } catch (e) {
      debugPrint('product analytics: queue unreadable, reset ($e)');
      await store.clear();
    }
  }

  /// Adds a validated event. Never throws, never blocks on I/O.
  bool enqueue(Map<String, Object?> event) {
    if (!PaContract.isValidEvent(event)) {
      assert(false, 'invalid analytics event ${event['event']}');
      return false;
    }
    final t = DateTime.tryParse(event['ts'] as String? ?? '');
    if (t == null || t.isBefore(clock().toUtc().subtract(maxEventAge))) {
      return false;
    }
    _queue.add(_Entry(event));
    _trim();
    _scheduleSave();
    return true;
  }

  /// Drop-oldest beyond the caps; with [checkAge], also drop events older
  /// than [maxEventAge] (done on load and before each upload, not per add).
  void _trim({bool checkAge = false}) {
    if (checkAge) {
      final cutoff = clock().toUtc().subtract(maxEventAge);
      _queue.removeWhere((e) {
        final t = DateTime.tryParse(e.event['ts'] as String? ?? '');
        return t == null || t.isBefore(cutoff);
      });
    }
    var overflow = _queue.length - maxQueueEvents;
    if (overflow > 0) _queue.removeRange(0, overflow);
    var bytes = 0;
    for (final e in _queue) {
      bytes += e.bytes;
    }
    var i = 0;
    while (bytes > maxQueueBytes && i < _queue.length) {
      bytes -= _queue[i].bytes;
      i++;
    }
    if (i > 0) _queue.removeRange(0, i);
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), () => unawaited(save()));
  }

  Future<void> _serial(Future<void> Function() op) {
    final next = _io.then((_) => op());
    _io = next.catchError((Object _) {});
    return _io;
  }

  Future<void> save() {
    _saveTimer?.cancel();
    _saveTimer = null;
    final gen = _generation;
    return _serial(() async {
      if (gen != _generation) return; // cleared meanwhile
      try {
        final data = jsonEncode({
          'v': 1,
          'not_before': _notBefore?.toUtc().toIso8601String(),
          'events': _queue.map((e) => e.toJson()).toList(),
        });
        await store.write(data);
        // Opt-out raced the write: the rename may have recreated the file.
        if (gen != _generation) await store.clear();
      } catch (e) {
        debugPrint('product analytics: queue not saved ($e)');
      }
    });
  }

  /// Opt-out: forget everything, including an upload in flight.
  Future<void> clear() async {
    _generation++;
    _saveTimer?.cancel();
    _saveTimer = null;
    _queue.clear();
    _notBefore = null;
    _failures = 0;
    _batchCap = PaContract.maxBatchEvents;
    // Not queued behind a write in progress (that could wait on a stalled
    // disk): such a write re-checks the generation and deletes the file
    // again itself, and queued saves see the new generation and skip.
    try {
      await store.clear();
    } catch (e) {
      debugPrint('product analytics: queue not cleared ($e)');
    }
  }

  List<_Entry> _nextBatch() {
    final batch = <_Entry>[];
    var bytes = 80; // envelope
    for (final e in _queue) {
      if (batch.length >= _batchCap) break;
      final size = e.bytes + 1;
      if (batch.isNotEmpty && bytes + size > PaContract.maxBatchBytes) break;
      batch.add(e);
      bytes += size;
    }
    return batch;
  }

  /// Uploads queued events (up to [maxBatches] batches). Safe to call often:
  /// returns immediately while sending, backing off or rate limited.
  Future<PaUploadStatus> flush({int maxBatches = 4}) {
    final running = _inFlight;
    if (running != null) return running;
    final f = _flush(maxBatches);
    _inFlight = f;
    return f.whenComplete(() => _inFlight = null);
  }

  Future<PaUploadStatus>? _inFlight;

  Future<PaUploadStatus> _flush(int maxBatches) async {
    if (_sending || _configError) return PaUploadStatus.idle;
    final nb = _notBefore;
    if (nb != null && clock().isBefore(nb)) return PaUploadStatus.retryLater;
    _sending = true;
    final gen = _generation;
    _trim(checkAge: true);
    var last = PaUploadStatus.idle;
    try {
      for (var i = 0; i < maxBatches && _queue.isNotEmpty; i++) {
        last = await _sendOne();
        if (last != PaUploadStatus.sent && last != PaUploadStatus.shrunk) {
          break;
        }
      }
    } finally {
      _sending = false;
      if (gen == _generation) await save();
    }
    return last;
  }

  Future<PaUploadStatus> _sendOne() async {
    final batch = _nextBatch();
    if (batch.isEmpty) return PaUploadStatus.idle;
    final gen = _generation;
    final body = jsonEncode({
      'schema_version': PaContract.schemaVersion,
      'debug': debugBatch,
      'test': false,
      'events': batch.map((e) => e.event).toList(),
    });
    http.Response res;
    final client = clientFactory();
    try {
      res = await client
          .post(
            endpoint,
            headers: {
              'Content-Type': 'application/json',
              'X-Project-Key': projectKey,
            },
            body: body,
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      return _backoff();
    } finally {
      client.close();
    }
    if (gen != _generation) return PaUploadStatus.idle; // opted out meanwhile

    final code = res.statusCode;
    if (code == 200 || code == 202) {
      _failures = 0;
      return _applyResults(batch, res);
    }
    if (code == 429) {
      _setNotBefore(_retryAfter(res) ?? const Duration(seconds: 60));
      return PaUploadStatus.rateLimited;
    }
    if (code == 413 || code == 400 || code == 422) {
      if (batch.length == 1) {
        _queue.remove(batch.single);
        debugPrint('product analytics: dropped poison event ($code)');
        return PaUploadStatus.shrunk;
      }
      _batchCap = max(1, batch.length ~/ 2);
      return PaUploadStatus.shrunk;
    }
    if (code == 401 || code == 403 || code == 415) {
      _configError = true;
      debugPrint('product analytics: upload disabled (HTTP $code)');
      return PaUploadStatus.configError;
    }
    return _backoff(_retryAfter(res));
  }

  PaUploadStatus _applyResults(List<_Entry> batch, http.Response res) {
    Object? results;
    try {
      final json = jsonDecode(res.body);
      if (json is Map) results = json['results'];
    } catch (_) {}
    final statuses = List<String?>.filled(batch.length, null);
    if (results is List && results.isNotEmpty) {
      for (var i = 0; i < results.length && i < batch.length; i++) {
        final r = results[i];
        if (r is Map) statuses[i] = r['status'] as String?;
      }
    } else if (results is Map && results.isNotEmpty) {
      results.forEach((k, v) {
        final i = int.tryParse('$k');
        if (i != null && i >= 0 && i < batch.length && v is Map) {
          statuses[i] = v['status'] as String?;
        }
      });
    } else {
      // No or empty results (older server, or a debug/test batch the server
      // ignored): the whole batch is acknowledged.
      _queue.removeWhere(batch.contains);
      _batchCap = PaContract.maxBatchEvents;
      return PaUploadStatus.sent;
    }

    var kept = 0;
    for (var i = 0; i < batch.length; i++) {
      final s = statuses[i];
      final e = batch[i];
      if (s == 'accepted' || s == 'duplicate' || s == 'rejected') {
        _queue.remove(e);
      } else {
        e.attempts++;
        if (e.attempts >= maxAttempts) {
          _queue.remove(e);
        } else {
          kept++;
        }
      }
    }
    _batchCap = PaContract.maxBatchEvents;
    if (kept > 0) {
      _setNotBefore(_retryAfter(res) ?? const Duration(seconds: 60));
      return PaUploadStatus.partial;
    }
    return PaUploadStatus.sent;
  }

  PaUploadStatus _backoff([Duration? hint]) {
    _failures++;
    final base = 30 * pow(2, min(_failures - 1, 7)).toInt();
    final secs = min(base, 3600) + _rnd.nextInt(15);
    final wait = hint != null && hint.inSeconds > secs
        ? hint
        : Duration(seconds: secs);
    _setNotBefore(wait);
    return PaUploadStatus.retryLater;
  }

  void _setNotBefore(Duration wait) {
    final capped = wait > maxRetryAfter ? maxRetryAfter : wait;
    _notBefore = clock().add(capped);
  }

  static Duration? _retryAfter(http.Response res) {
    final h = res.headers['retry-after'];
    if (h == null) return null;
    final secs = int.tryParse(h.trim());
    if (secs != null && secs >= 0) return Duration(seconds: secs);
    return null;
  }
}
