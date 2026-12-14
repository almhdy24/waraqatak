import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'event_payload.dart';
import 'session_manager.dart';

/// Main client for AlmHdy Analytics across Flutter Android, iOS, and Desktop.
class AlmHdyAnalytics {
  static AlmHdyAnalytics? _instance;
  static AlmHdyAnalytics get instance {
    _instance ??= AlmHdyAnalytics._internal();
    return _instance!;
  }

  factory AlmHdyAnalytics() => instance;

  AlmHdyAnalytics._internal();

  String _projectKey = '';
  String _endpoint = 'https://api.almhdy24.com/api/v1/analytics/events';
  String _optOutEndpoint = 'https://api.almhdy24.com/api/v1/analytics/opt-out';
  String _appVersion = '1.0.0';
  String _platform = 'android';
  String? _platformVersion;
  String? _deviceModel;
  String? _country;
  String? _region;
  String _installationId = '';
  String? _userPseudoId;
  int _batchSize = 10;
  int _maxQueueSize = 500;
  Duration _flushInterval = const Duration(seconds: 5);
  bool _debug = false;

  final SessionManager _sessionManager = SessionManager();
  final List<AlmHdyEvent> _queue = [];
  Timer? _flushTimer;
  bool _isFlushing = false;
  bool _isOptedOut = false;
  int _backoffSeconds = 1;
  File? _bufferFile;

  // v1.3.0 state
  Duration _maxEventAge = const Duration(days: 7); // matches server late-event window
  DateTime _nextAttemptAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _persistTimer;
  bool _firstOpenSent = false;
  String? _locale;
  int? _tzOffsetMin;
  String? _deviceClass;
  bool _flagDebugBuilds = true;
  bool _envelopeExtras = true;
  final Map<String, dynamic> _superProps = {};
  final Map<String, Stopwatch> _timings = {};
  _LifecycleObserver? _observer;
  static const MethodChannel _referrerChannel =
      MethodChannel('almhdy_analytics/install_referrer');

  static const List<String> _piiKeys = [
    'password',
    'pass',
    'secret',
    'token',
    'auth',
    'card',
    'cvv',
    'credit_card',
    'ssn',
    'phone',
    'mobile',
    'whatsapp',
    'phone_number',
    'name',
    'first_name',
    'last_name',
    'full_name',
    'customer_name',
    'supplier_name',
    'client_name',
    'username',
    'email',
    'amount',
    'price',
    'cost',
    'total',
    'subtotal',
    'balance',
    'grand_total',
    'unit_price',
    'tax_amount',
    'vat_number',
    'tax_number',
    'national_id',
    'license',
    'license_key',
  ];

  /// Initializes the analytics client. Call early in main() before runApp().
  Future<void> initialize({
    required String projectKey,
    String? endpoint,
    String? optOutEndpoint,
    String? appVersion,
    String? platform,
    String? platformVersion,
    String? deviceModel,
    String? country,
    String? region,
    int? batchSize,
    int? maxQueueSize,
    Duration? flushInterval,
    String? storagePath,
    bool debug = false,
    Duration? maxEventAge,
    String? deviceClass,
    bool flagDebugBuilds = true,
    bool autoFirstOpen = false,
    bool flushOnBackground = true,
    bool envelopeExtras = true,
  }) async {
    _projectKey = projectKey.trim();
    if (endpoint != null && endpoint.isNotEmpty) _endpoint = endpoint;
    if (optOutEndpoint != null && optOutEndpoint.isNotEmpty) {
      _optOutEndpoint = optOutEndpoint;
    }
    if (appVersion != null && appVersion.isNotEmpty) _appVersion = appVersion;
    if (platform != null && platform.isNotEmpty) {
      _platform = platform.toLowerCase();
    } else {
      _platform = _detectPlatform();
    }
    _platformVersion = platformVersion;
    _deviceModel = deviceModel;
    _country = country;
    _region = region;
    if (batchSize != null) _batchSize = batchSize.clamp(1, 50);
    if (maxQueueSize != null && maxQueueSize > 0) _maxQueueSize = maxQueueSize;
    if (flushInterval != null) _flushInterval = flushInterval;
    _debug = debug;
    if (maxEventAge != null && maxEventAge > Duration.zero) {
      _maxEventAge = maxEventAge;
    }
    _deviceClass = deviceClass;
    _flagDebugBuilds = flagDebugBuilds;
    // false = 1.2.0 wire format: no sent_at/locale/tz_offset_min/device_class/debug.
    _envelopeExtras = envelopeExtras;
    _tzOffsetMin = DateTime.now().timeZoneOffset.inMinutes;
    try {
      final l = WidgetsBinding.instance.platformDispatcher.locale;
      _locale = l.countryCode != null && l.countryCode!.isNotEmpty
          ? '${l.languageCode}_${l.countryCode}'
          : l.languageCode;
    } catch (_) {}

    await _initStorage(storagePath);
    _dropExpired();
    if (flushOnBackground) _attachLifecycle();
    if (_queue.isNotEmpty) {
      _startTimer();
    }
    if (autoFirstOpen) {
      unawaited(trackFirstOpen());
    }
    _log('AlmHdyAnalytics initialized for platform: $_platform');
  }

  String _detectPlatform() {
    try {
      if (Platform.isWindows) return 'windows';
      if (Platform.isAndroid) return 'android';
      if (Platform.isIOS) return 'ios';
      if (Platform.isMacOS) return 'macos';
      if (Platform.isLinux) return 'linux';
    } catch (_) {}
    return 'unknown';
  }

  /// Pluggable directory resolver for application support directory (customizable in tests).
  @visibleForTesting
  static Future<Directory> Function() pathProviderResolver =
      getApplicationSupportDirectory;

  /// Optional HTTP client override for testing.
  @visibleForTesting
  static http.Client? httpClient;

  bool _isMobilePlatform() {
    if (_platform == 'android' || _platform == 'ios') return true;
    try {
      if (Platform.isAndroid || Platform.isIOS) return true;
    } catch (_) {}
    return false;
  }

  Future<String> _resolveStoragePath(String? customPath) async {
    if (customPath != null && customPath.isNotEmpty) {
      return customPath;
    }

    if (_isMobilePlatform()) {
      try {
        final dir = await pathProviderResolver();
        return '${dir.path}/almhdy_analytics_buffer.json';
      } catch (e) {
        _log(
            'Automatic storagePath resolution failed ($e), falling back to relative file');
      }
    }

    return 'almhdy_analytics_buffer.json';
  }

  Future<void> _initStorage(String? customPath) async {
    try {
      final path = await _resolveStoragePath(customPath);
      _bufferFile = File(path);
      final decoded = await _readStateFile(_bufferFile!) ??
          await _readStateFile(File('$path.tmp'));
      if (decoded != null) {
        _installationId = decoded['installation_id'] as String? ?? '';
        _userPseudoId = decoded['user_pseudo_id'] as String?;
        _isOptedOut = decoded['opted_out'] as bool? ?? false;
        _firstOpenSent = decoded['first_open_sent'] as bool? ?? false;

        final savedEvents = decoded['queue'] as List<dynamic>?;
        if (savedEvents != null) {
          for (final item in savedEvents) {
            if (item is Map) {
              try {
                _queue.add(AlmHdyEvent.fromJson(Map<String, dynamic>.from(item)));
              } catch (_) {
                // skip a single bad record instead of losing the whole queue
              }
            }
          }
          if (_queue.length > _maxQueueSize) {
            final excess = _queue.length - _maxQueueSize;
            _queue.removeRange(0, excess);
            _log(
                'Offline buffer exceeded maxQueueSize ($_maxQueueSize). Evicted $excess oldest events on load.');
          }
        }
      }
    } catch (e) {
      _log('Failed to read offline buffer: $e');
    }

    if (_installationId.isEmpty) {
      _installationId = _generateUuid('inst_');
      await _persistNow();
    }
  }

  /// Returns the decoded state or null when the file is missing/corrupt.
  Future<Map<String, dynamic>?> _readStateFile(File f) async {
    try {
      if (!await f.exists()) return null;
      final content = await f.readAsString();
      if (content.isEmpty) return null;
      final d = jsonDecode(content);
      return d is Map ? Map<String, dynamic>.from(d) : null;
    } catch (e) {
      _log('State file unreadable (${f.path}): $e');
      return null;
    }
  }

  /// Debounced persist: coalesces bursts of events into one disk write (battery/IO friendly).
  Future<void> _persistState() async {
    _persistTimer ??= Timer(const Duration(milliseconds: 800), () {
      _persistTimer = null;
      unawaited(_persistNow());
    });
  }

  /// Atomic write: temp file + rename, so a kill mid-write never corrupts the queue.
  Future<void> _persistNow() async {
    final f = _bufferFile;
    if (f == null) return;
    _persistTimer?.cancel();
    _persistTimer = null;
    try {
      final map = {
        'installation_id': _installationId,
        'user_pseudo_id': _userPseudoId,
        'opted_out': _isOptedOut,
        'first_open_sent': _firstOpenSent,
        'queue': _queue.map((e) => e.toJson()).toList(),
      };
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(map), flush: true);
      await tmp.rename(f.path);
    } catch (e) {
      _log('Failed to persist offline buffer: $e');
    }
  }

  void _dropExpired() {
    final cutoff = DateTime.now().toUtc().subtract(_maxEventAge);
    final before = _queue.length;
    _queue.removeWhere((e) {
      final t = DateTime.tryParse(e.timestamp);
      return t != null && t.isBefore(cutoff);
    });
    if (_queue.length != before) {
      _log('Dropped ${before - _queue.length} expired event(s)');
    }
  }

  /// Checks if tracking is disabled.
  bool get isOptedOut => _isOptedOut;

  /// Maximum permitted events in the offline buffer.
  int get maxQueueSize => _maxQueueSize;

  /// Current number of queued events in memory awaiting flush.
  int get queueLength => _queue.length;

  /// Read-only snapshot of queued events (for inspection/testing).
  List<AlmHdyEvent> get queue => List.unmodifiable(_queue);

  /// Resolved path of the underlying buffer file (if initialized).
  String? get storageFilePath => _bufferFile?.path;

  /// Resolved path to the underlying offline buffer file on disk.
  String? get bufferFilePath => _bufferFile?.path;

  /// Whether the periodic background flush timer is currently running.
  bool get isTimerActive => _flushTimer != null && _flushTimer!.isActive;

  /// Resets internal singleton instance for testing purposes.
  @visibleForTesting
  static void resetForTesting() {
    _instance?._stopTimer();
    _instance = null;
    pathProviderResolver = getApplicationSupportDirectory;
    httpClient = null;
  }

  /// Installation ID assigned to this client.
  String get installationId => _installationId;

  /// Current user pseudo ID if identified.
  String? get userPseudoId => _userPseudoId;

  /// Hardware device model.
  String? get deviceModel => _deviceModel;

  /// Geographic country code.
  String? get country => _country;

  /// Geographic region/subdivision.
  String? get region => _region;

  /// Platform OS version.
  String? get platformVersion => _platformVersion;

  /// Updates or enriches device technical metadata after initialization.
  void setDeviceInfo({
    String? deviceModel,
    String? country,
    String? region,
    String? platformVersion,
  }) {
    if (deviceModel != null) _deviceModel = deviceModel;
    if (country != null) _country = country;
    if (region != null) _region = region;
    if (platformVersion != null) _platformVersion = platformVersion;
  }

  /// User opt-out from telemetry tracking.
  Future<void> optOut() async {
    _isOptedOut = true;
    _stopTimer();
    _queue.clear();
    await _persistNow();
    _log('User opted out of telemetry');

    try {
      final client = httpClient;
      final res = client != null
          ? await client.post(
              Uri.parse(_optOutEndpoint),
              headers: {
                'Content-Type': 'application/json',
                'X-Project-Key': _projectKey,
              },
              body: jsonEncode({
                'installation_id': _installationId,
                if (_userPseudoId != null) 'user_pseudo_id': _userPseudoId,
              }),
            )
          : await http.post(
              Uri.parse(_optOutEndpoint),
              headers: {
                'Content-Type': 'application/json',
                'X-Project-Key': _projectKey,
              },
              body: jsonEncode({
                'installation_id': _installationId,
                if (_userPseudoId != null) 'user_pseudo_id': _userPseudoId,
              }),
            );
      _log('Opt-out notified to backend (HTTP ${res.statusCode})');
    } catch (e) {
      _log('Failed to notify backend of opt-out: $e');
    }
  }

  /// Re-enable telemetry after previous opt-out.
  Future<void> optIn() async {
    _isOptedOut = false;
    await _persistNow();
    _log('User opted back in to telemetry');
  }

  /// Associates subsequent events with an anonymous or pseudonymous user ID.
  void identify(String userPseudoId) {
    if (_isOptedOut) return;
    final clean = userPseudoId.trim();
    if (clean.contains('@') || RegExp(r'^[0-9+]{9,15}$').hasMatch(clean)) {
      _log('Rejected identify() string containing potential PII');
      return;
    }
    _userPseudoId = clean.length > 64 ? clean.substring(0, 64) : clean;
    _persistState();
    _log('User identified: $_userPseudoId');
  }

  /// Resets user identity and generates a new session.
  void resetUser() {
    _userPseudoId = null;
    _sessionManager.reset();
    _persistState();
    _log('User identity reset');
  }

  /// Tracks a named event with optional key-value properties.
  void track(String event, {Map<String, dynamic>? properties}) {
    if (_isOptedOut) return;
    final cleanEvent = event.trim();
    if (cleanEvent.isEmpty) return;

    final sanitizedProps = _sanitizeProperties({..._superProps, ...?properties});
    final ev = AlmHdyEvent(
      eventId: _generateUuid('ev_'),
      event: cleanEvent.length > 64 ? cleanEvent.substring(0, 64) : cleanEvent,
      platform: _platform,
      platformVersion: _platformVersion,
      appVersion: _appVersion,
      deviceModel: _deviceModel,
      country: _country,
      region: _region,
      installationId: _installationId,
      sessionId: _sessionManager.sessionId,
      userPseudoId: _userPseudoId,
      properties: sanitizedProps,
      locale: _envelopeExtras ? _locale : null,
      tzOffsetMin: _envelopeExtras ? _tzOffsetMin : null,
      deviceClass: _envelopeExtras ? _deviceClass : null,
      debug: _envelopeExtras && _flagDebugBuilds && kDebugMode,
    );

    if (_queue.length >= _maxQueueSize) {
      final excess = (_queue.length - _maxQueueSize) + 1;
      _queue.removeRange(0, excess);
      _log(
          'Queue reached cap ($_maxQueueSize). Evicted $excess oldest event(s).');
    }

    _queue.add(ev);
    _log('Enqueued event: ${ev.event} (Queue size: ${_queue.length})');

    _persistState();

    if (_queue.length >= _batchSize) {
      flush();
    } else {
      _startTimer();
    }
  }

  /// Convenience helper for recording screen transitions.
  void screenView(String screenName, {Map<String, dynamic>? properties}) {
    final props = <String, dynamic>{'screen_name': screenName};
    if (properties != null) {
      props.addAll(properties);
    }
    track('screen_view', properties: props);
  }

  /// Flushes queued events to the ingestion endpoint. [force] ignores the backoff window
  /// (used when the app goes to background).
  Future<void> flush({bool force = false}) async {
    if (_isFlushing || _isOptedOut || _queue.isEmpty) {
      if (_queue.isEmpty) _stopTimer();
      return;
    }
    if (!force && DateTime.now().isBefore(_nextAttemptAt)) return;
    _isFlushing = true;
    _dropExpired();
    if (_queue.isEmpty) {
      _isFlushing = false;
      _stopTimer();
      return;
    }

    final batch = _queue.take(_batchSize).toList();
    final sentAt = DateTime.now().toUtc().toIso8601String();
    final payload = {
      'events': batch
          .map((e) => {...e.toJson(), if (_envelopeExtras) 'sent_at': sentAt})
          .toList()
    };

    try {
      final headers = {
        'Content-Type': 'application/json',
        'X-Project-Key': _projectKey,
        'X-Client-Version': _appVersion,
      };
      final client = httpClient;
      final res = await (client != null
              ? client.post(Uri.parse(_endpoint),
                  headers: headers, body: jsonEncode(payload))
              : http.post(Uri.parse(_endpoint),
                  headers: headers, body: jsonEncode(payload)))
          .timeout(const Duration(seconds: 20));

      if (res.statusCode >= 200 && res.statusCode < 300) {
        _queue.removeRange(0, batch.length);
        _backoffSeconds = 1;
        _nextAttemptAt = DateTime.fromMillisecondsSinceEpoch(0);
        _log('Flushed ${batch.length} events successfully');
        await _persistNow();

        if (_queue.length >= _batchSize) {
          _isFlushing = false;
          unawaited(flush());
          return;
        }
      } else if (const {400, 413, 422}.contains(res.statusCode)) {
        // Non-retryable: dropping avoids a poison batch blocking the queue forever.
        _queue.removeRange(0, batch.length);
        _log('Dropped ${batch.length} events rejected with HTTP ${res.statusCode}');
        await _persistNow();
      } else {
        _handleFailure(res.statusCode);
      }
    } catch (e) {
      _log('Network failure during flush: $e');
      _handleFailure(null);
    } finally {
      _isFlushing = false;
      if (_queue.isEmpty) {
        _stopTimer();
      } else {
        _startTimer();
      }
    }
  }

  /// Exponential backoff with ±25 % jitter, capped at 15 minutes.
  void _handleFailure(int? statusCode) {
    _backoffSeconds = min(_backoffSeconds * 2, 900);
    final jitter = 0.75 + Random().nextDouble() * 0.5;
    _nextAttemptAt = DateTime.now()
        .add(Duration(milliseconds: (_backoffSeconds * 1000 * jitter).round()));
    _log('Backing off flush for ~$_backoffSeconds seconds');
  }

  Map<String, dynamic> _sanitizeProperties(Map<String, dynamic>? props) {
    if (props == null || props.isEmpty) return {};
    final clean = <String, dynamic>{};
    for (final entry in props.entries) {
      final key = entry.key.toLowerCase().trim();
      if (_piiKeys.contains(key)) continue;

      final val = entry.value;
      if (val is String) {
        clean[entry.key] = val.length > 500 ? val.substring(0, 500) : val;
      } else if (val is num || val is bool || val == null) {
        clean[entry.key] = val;
      } else if (val is List || val is Map) {
        clean[entry.key] = val;
      }
    }
    return clean;
  }

  void _startTimer() {
    if (_flushTimer != null && _flushTimer!.isActive) return;
    _flushTimer?.cancel();
    _flushTimer = Timer.periodic(_flushInterval, (_) => flush());
    _log('Flush timer started');
  }

  void _stopTimer() {
    if (_flushTimer != null) {
      _flushTimer?.cancel();
      _flushTimer = null;
      _log('Flush timer paused');
    }
  }

  static String _generateUuid(String prefix) {
    final rand = Random.secure();
    final values = List<int>.generate(16, (i) => rand.nextInt(256));
    values[6] = (values[6] & 0x0f) | 0x40;
    values[8] = (values[8] & 0x3f) | 0x80;
    final hex = values.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '$prefix${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  void _log(String msg) {
    if (_debug) {
      // ignore: avoid_print
      print('[AlmHdyAnalytics:Flutter] $msg');
    }
  }

  // ───────────────────────── v1.3.0 additions ─────────────────────────

  /// Properties attached to every subsequent event (still PII-sanitized).
  void setSuperProperties(Map<String, dynamic> props) {
    _superProps.addAll(_sanitizeProperties(props));
  }

  void clearSuperProperties() => _superProps.clear();

  /// Alias of [setSuperProperties] for per-user traits (kept anonymous; no PII keys).
  void setUserProperties(Map<String, dynamic> props) => setSuperProperties(props);

  /// Starts a named timer; pair with [endTiming].
  void startTiming(String name) {
    _timings[name] = Stopwatch()..start();
  }

  /// Emits a `timing` event with `duration_ms` for [name] (no-op if not started).
  void endTiming(String name, {Map<String, dynamic>? properties}) {
    final sw = _timings.remove(name);
    if (sw == null) return;
    track('timing', properties: {
      ...?properties,
      'name_key': name,
      'duration_ms': sw.elapsedMilliseconds,
    });
  }

  /// Fires `first_open` exactly once per install, carrying the raw Play install-referrer string
  /// (server parses it). Safe to call on every launch; never throws.
  Future<void> trackFirstOpen({String? installReferrer}) async {
    try {
      if (_firstOpenSent || _isOptedOut) return;
      String? ref = installReferrer;
      if (ref == null && _platform == 'android') {
        ref = await readInstallReferrer();
      }
      _firstOpenSent = true;
      await _persistNow();
      track('first_open', properties: {
        if (ref != null && ref.isNotEmpty) 'install_referrer': ref,
      });
    } catch (e) {
      _log('trackFirstOpen failed: $e');
    }
  }

  /// Reads the Google Play Install Referrer through the optional native channel.
  /// Returns null on any failure (no plugin, non-Play install, timeout).
  Future<String?> readInstallReferrer() async {
    try {
      final r = await _referrerChannel
          .invokeMethod<String>('getInstallReferrer')
          .timeout(const Duration(seconds: 5));
      return (r != null && r.length <= 1024) ? r : null;
    } catch (_) {
      return null;
    }
  }

  void _attachLifecycle() {
    if (_observer != null) return;
    try {
      _observer = _LifecycleObserver(this);
      WidgetsBinding.instance.addObserver(_observer!);
    } catch (_) {
      // binding not ready (pure Dart tests): lifecycle flush simply stays off
    }
  }

  /// Navigator observer that records `screen_view` for pushed/popped routes.
  NavigatorObserver get navigatorObserver => _ScreenObserver(this);

  /// Disposes timers and resources.
  void dispose() {
    _stopTimer();
    _persistTimer?.cancel();
    if (_observer != null) {
      try {
        WidgetsBinding.instance.removeObserver(_observer!);
      } catch (_) {}
      _observer = null;
    }
  }
}

class _LifecycleObserver extends WidgetsBindingObserver {
  _LifecycleObserver(this._client);
  final AlmHdyAnalytics _client;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      unawaited(_client._persistNow());
      unawaited(_client.flush(force: true));
    }
  }
}

class _ScreenObserver extends NavigatorObserver {
  _ScreenObserver(this._client);
  final AlmHdyAnalytics _client;

  void _report(Route<dynamic>? route) {
    final n = route?.settings.name;
    if (n != null && n.isNotEmpty) _client.screenView(n);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _report(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _report(previousRoute);
}
