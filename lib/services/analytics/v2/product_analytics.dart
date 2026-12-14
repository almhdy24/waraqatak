import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/constants/app_constants.dart';
import '../../../screens/main_shell.dart';
import 'pa_contract.dart';
import 'pa_queue.dart';
import 'pa_referrer.dart';
import 'pa_screens.dart';

/// Funnel milestones, sent at most once per install.
enum PaMilestone {
  onboardingDone('onboarding_done'),
  firstItemCreated('first_item_created'),
  firstCustomerCreated('first_customer_created'),
  firstInvoiceSaved('first_invoice_saved'),
  firstPaymentSaved('first_payment_saved'),
  firstReportViewed('first_report_viewed'),
  trialStarted('trial_started'),
  activationSucceeded('activation_succeeded');

  final String wire;
  const PaMilestone(this.wire);
}

/// Features. [wire] null = known locally but not yet in the server registry
/// (the call is a no-op until a label is registered on both sides).
enum PaFeature {
  sharePdf('pdf_export'),
  print('printing'),
  backup('backup'),
  restore('restore'),
  search('search'),
  reports('reports'),
  barcodeScan(null),
  import(null),
  export(null),
  filters(null),
  shifts(null),
  cheques(null);

  final String? wire;
  const PaFeature(this.wire);
}

class _View {
  final PaScreen spec;
  final Route<dynamic>? route;
  final String? previous;
  final Stopwatch dwell = Stopwatch()..start();
  final Set<String> once = {};
  bool searchActive = false;
  _View(this.spec, this.route, this.previous);
  String? get wire => spec.wire;
}

class _Flow {
  final String flow;
  final String screen;
  String step = 'start';
  _Flow(this.flow, this.screen);
}

/// Product analytics v2: anonymous, allowlisted, opt-out aware.
///
/// Thin facade: every public method is synchronous for callers, never
/// throws and never awaits I/O on the UI path. Nothing is collected unless
/// the user's analytics consent is on, an ingest key is configured and the
/// platform is Android/iOS. Turning consent off ([disable]) drops the queue,
/// the pending session and the install id.
class ProductAnalytics with WidgetsBindingObserver {
  ProductAnalytics._();
  static final ProductAnalytics instance = ProductAnalytics._();

  /// Ingest key of the dedicated v2 project, injected at build time:
  /// `--dart-define=PA_INGEST_KEY=ak_...`. Empty disables v2 entirely.
  static const String _ingestKey = String.fromEnvironment('PA_INGEST_KEY');
  static const String _baseUrl = String.fromEnvironment(
    'PA_BASE_URL',
    defaultValue: 'https://api.almhdy24.com',
  );

  static const String kInstallId = 'pa_install_id';
  static const String kFirstOpenSent = 'pa_first_open_sent';
  static const String kMilestones = 'pa_milestones';
  static const String kPendingSession = 'pa_pending_session';

  /// Background time after which the next foreground starts a new session.
  static const Duration sessionGrace = Duration(minutes: 5);
  static const int maxErrorsPerSession = 20;
  static const int flushThreshold = 20;

  static const MethodChannel _deviceChannel = MethodChannel(
    'com.elmahdi.waraqatak/device',
  );
  static const MethodChannel _referrerChannel = MethodChannel(
    'almhdy_analytics/install_referrer',
  );

  PaUploader? _uploader;
  SharedPreferences? _prefs;
  bool _enabled = false;
  bool _enabling = false;
  int _epoch = 0;

  late Map<String, String> _meta;
  String? _sessionId;
  final Stopwatch _sessionClock = Stopwatch();
  DateTime? _pausedAt;
  bool _inBackground = false;
  int _errorsThisSession = 0;
  Timer? _flushTimer;

  _View? _view;
  String? _lastWire;
  final List<(String, int)> _recent = [];
  final Map<Route<dynamic>, _Flow> _flows = {};
  Set<String> _milestones = {};
  Type _shellTab = PaScreens.shellTabs.first;
  Route<dynamic>? _shellRoute;
  PaNavigatorObserver? _observer;

  // --- test hooks ---------------------------------------------------------
  PaUploader Function()? _uploaderFactory;
  Map<String, String>? _testMeta;
  FutureOr<String?> Function()? _testReferrer;
  DateTime Function() _now = DateTime.now;

  @visibleForTesting
  void configureForTesting({
    required PaUploader Function() uploader,
    Map<String, String>? meta,
    FutureOr<String?> Function()? referrer,
    DateTime Function()? now,
  }) {
    _uploaderFactory = uploader;
    _testMeta = meta;
    _testReferrer = referrer;
    _now = now ?? DateTime.now;
  }

  @visibleForTesting
  PaUploader? get uploader => _uploader;
  bool get isEnabled => _enabled;
  @visibleForTesting
  String? get sessionId => _sessionId;
  @visibleForTesting
  String? get currentScreenId => _view?.spec.id;

  @visibleForTesting
  Future<void> resetForTesting() async {
    await disable();
    _uploaderFactory = null;
    _testMeta = null;
    _testReferrer = null;
    _now = DateTime.now;
    _shellTab = PaScreens.shellTabs.first;
    _shellRoute = null;
    _observer = null;
  }

  // --- lifecycle ------------------------------------------------------------

  /// Starts collection (consent granted). Idempotent.
  Future<void> enable() async {
    if (_enabled || _enabling) return;
    _enabling = true;
    final epoch = ++_epoch;
    try {
      // Let a running opt-out finish wiping storage before a new install id.
      await _pendingDisable;
      if (epoch != _epoch) return;
      final PaUploader up;
      if (_uploaderFactory != null) {
        up = _uploaderFactory!();
      } else {
        if (_ingestKey.isEmpty) return;
        if (!(Platform.isAndroid || Platform.isIOS)) return;
        if (Platform.environment.containsKey('FLUTTER_TEST')) return;
        up = PaUploader(
          store: PaFileStore(getApplicationSupportDirectory),
          endpoint: Uri.parse('$_baseUrl${PaContract.endpointPath}'),
          projectKey: _ingestKey,
          debugBatch: kDebugMode,
        );
      }
      final prefs = await SharedPreferences.getInstance();
      await up.load();
      final meta = _testMeta ?? await _resolveMeta(prefs);
      if (epoch != _epoch) return; // disabled meanwhile
      var installId = prefs.getString(kInstallId);
      if (!PaContract.isUuid(installId)) {
        installId = _uuid();
        await prefs.setString(kInstallId, installId);
      }
      if (epoch != _epoch) return;
      _prefs = prefs;
      _uploader = up;
      _meta = {...meta, 'install_id': installId!};
      _milestones = (prefs.getStringList(kMilestones) ?? const []).toSet();
      _enabled = true;
      WidgetsBinding.instance.addObserver(this);
      _finalizePendingSession();
      _startSession();
      if (prefs.getBool(kFirstOpenSent) != true) {
        await _sendFirstOpen(prefs, epoch);
        // Opt-out (and maybe a new opt-in) while the referrer was read: that
        // newer enable owns the timers now.
        if (epoch != _epoch) return;
      }
      _flushTimer?.cancel();
      _flushTimer = Timer.periodic(const Duration(seconds: 90), (_) {
        if (!_inBackground && (_uploader?.length ?? 0) > 0) _flush();
      });
      _observer?._scheduleTop();
      _flush();
    } catch (e) {
      debugPrint('product analytics: not started ($e)');
    } finally {
      _enabling = false;
    }
  }

  /// Opt-out: stops everything and deletes unsent events, the pending
  /// session, milestones and the install id (a later opt-in is a new install).
  Future<void>? _pendingDisable;

  Future<void> disable() {
    final up = _uploader;
    _resetMemory();
    final f = _wipe(up);
    _pendingDisable = f;
    return f;
  }

  Future<void> _wipe(PaUploader? up) async {
    try {
      if (up != null) {
        await up.clear();
      } else if (_uploaderFactory == null &&
          !Platform.environment.containsKey('FLUTTER_TEST')) {
        await PaFileStore(getApplicationSupportDirectory).clear();
      }
    } catch (e) {
      debugPrint('product analytics: queue file not removed ($e)');
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final k in [kInstallId, kFirstOpenSent, kMilestones]) {
        await prefs.remove(k);
      }
      await prefs.remove(kPendingSession);
    } catch (e) {
      debugPrint('product analytics: prefs not cleared ($e)');
    }
  }

  void _resetMemory() {
    _epoch++;
    if (_enabled) WidgetsBinding.instance.removeObserver(this);
    _enabled = false;
    _enabling = false;
    _flushTimer?.cancel();
    _flushTimer = null;
    _uploader = null;
    _sessionId = null;
    _sessionClock
      ..stop()
      ..reset();
    _view = null;
    _lastWire = null;
    _recent.clear();
    _flows.clear();
    _milestones = {};
    _pausedAt = null;
    _inBackground = false;
  }

  /// Simulates a process restart: memory state goes, storage stays.
  @visibleForTesting
  Future<void> disableForRestartForTesting() async => _resetMemory();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_enabled) return;
    try {
      if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.detached) {
        _onBackground();
      } else if (state == AppLifecycleState.resumed) {
        _onForeground();
      }
    } catch (e) {
      debugPrint('product analytics: lifecycle ($e)');
    }
  }

  void _onBackground() {
    if (_inBackground) return;
    _inBackground = true;
    _pausedAt = _now();
    _sessionClock.stop();
    _view?.dwell.stop();
    _persistPendingSession();
    _flush(force: true);
  }

  void _onForeground() {
    if (!_inBackground) return;
    _inBackground = false;
    final pausedAt = _pausedAt;
    _pausedAt = null;
    if (pausedAt != null && _now().difference(pausedAt) < sessionGrace) {
      _sessionClock.start();
      _view?.dwell.start();
      unawaited(_prefs?.remove(kPendingSession));
      return;
    }
    // Long background: close the old session at the time it went away.
    final spec = _view?.spec;
    final route = _view?.route;
    _endSession(at: pausedAt);
    unawaited(_prefs?.remove(kPendingSession));
    _startSession();
    if (spec != null) _openView(spec, route, null);
  }

  void _startSession() {
    _sessionId = _uuid();
    _sessionClock
      ..reset()
      ..start();
    _errorsThisSession = 0;
    _lastWire = null;
    _recent.clear();
    _refreshLocale();
    _emit('session_start');
  }

  /// Emits the open view, abandons open flows and ends the session.
  void _endSession({DateTime? at}) {
    final ts = at ?? _now();
    _closeView(at: ts);
    for (final f in _flows.values) {
      _emitAt('flow_abandoned', {
        'flow': f.flow,
        'step': f.step,
        'screen': f.screen,
      }, at: ts);
    }
    _flows.clear();
    _emitAt('session_end', {
      'duration_seconds': min(_sessionClock.elapsed.inSeconds, 86400),
    }, at: ts);
    _sessionClock
      ..stop()
      ..reset();
    _sessionId = null;
  }

  /// Saved on background so a process kill still ends the session (with the
  /// right duration and last screen) at the next start.
  void _persistPendingSession() {
    final prefs = _prefs;
    final sid = _sessionId;
    if (prefs == null || sid == null) return;
    final v = _view;
    final data = {
      'sid': sid,
      'at': (_pausedAt ?? _now()).toUtc().toIso8601String(),
      'dur': min(_sessionClock.elapsed.inSeconds, 86400),
      if (v != null && v.wire != null)
        'view': {
          's': v.wire,
          'p': v.previous,
          'ms': v.dwell.elapsedMilliseconds,
        },
      'flows': [
        for (final f in _flows.values)
          {'f': f.flow, 's': f.screen, 'st': f.step},
      ],
    };
    unawaited(prefs.setString(kPendingSession, jsonEncode(data)));
  }

  void _finalizePendingSession() {
    final prefs = _prefs;
    final raw = prefs?.getString(kPendingSession);
    if (prefs == null || raw == null) return;
    unawaited(prefs.remove(kPendingSession));
    try {
      final d = jsonDecode(raw) as Map<String, dynamic>;
      final sid = d['sid'] as String?;
      final at = DateTime.tryParse(d['at'] as String? ?? '');
      if (!PaContract.isUuid(sid) || at == null) return;
      _sessionId = sid;
      final view = d['view'];
      if (view is Map) {
        final ms = (view['ms'] as num?)?.toInt() ?? 0;
        final bucket = PaContract.dwellBucket(ms);
        _emitAt('screen_view', {
          'screen': view['s'],
          'previous_screen': view['p'],
          'dwell_bucket': bucket,
          'quick_bounce': bucket == 'lt_2s',
        }, at: at);
      }
      for (final f in (d['flows'] as List? ?? const [])) {
        if (f is! Map) continue;
        _emitAt('flow_abandoned', {
          'flow': f['f'],
          'step': f['st'],
          'screen': f['s'],
        }, at: at);
      }
      final dur = (d['dur'] as num?)?.toInt() ?? 0;
      _emitAt('session_end', {'duration_seconds': dur.clamp(0, 86400)}, at: at);
    } catch (e) {
      debugPrint('product analytics: pending session dropped ($e)');
    } finally {
      _sessionId = null;
    }
  }

  // --- screens ------------------------------------------------------------

  /// Called by [PaNavigatorObserver] when [route] became the visible page.
  void showRoute(Route<dynamic> route, Type? screenType, Widget? widget) {
    if (!_enabled) return;
    try {
      if (screenType == MainShell) {
        _shellRoute = route;
        screenType = _shellTab;
        widget = null;
      }
      final spec = screenType == null ? null : PaScreens.registry[screenType];
      if (spec == null) {
        _closeView();
        return;
      }
      if (_view?.route == route && _view?.spec == spec) return;
      _openView(spec, route, widget);
    } catch (e) {
      debugPrint('product analytics: screen ($e)');
    }
  }

  /// [MainShell] tab change (tabs are not routes).
  void shellTabSelected(int index) {
    if (index < 0 || index >= PaScreens.shellTabs.length) return;
    _shellTab = PaScreens.shellTabs[index];
    if (!_enabled) return;
    final route = _shellRoute;
    if (route != null && route.isCurrent) {
      showRoute(route, _shellTab, null);
    }
  }

  /// Called by the observer when a page route left the stack.
  void routeRemoved(Route<dynamic> route) {
    if (!_enabled) return;
    try {
      final f = _flows.remove(route);
      if (f != null) {
        _emitAt('flow_abandoned', {
          'flow': f.flow,
          'step': f.step,
          'screen': f.screen,
        });
      }
      if (route == _shellRoute) _shellRoute = null;
      if (_view?.route == route) _closeView();
    } catch (e) {
      debugPrint('product analytics: route ($e)');
    }
  }

  void _openView(PaScreen spec, Route<dynamic>? route, Widget? widget) {
    _closeView();
    final wire = spec.wire;
    _view = _View(spec, route, wire == null ? null : _lastWire);
    if (spec.feature != null) feature(spec.feature!);
    if (_inBackground) _view!.dwell.stop();
    if (wire == null) return;
    _detectBackAndForth(wire);
    final flow = widget == null ? null : spec.flow?.call(widget);
    if (flow != null && route != null && !_flows.containsKey(route)) {
      if (flow == 'onboarding' &&
          _milestones.contains(PaMilestone.onboardingDone.wire)) {
        return;
      }
      _flows[route] = _Flow(flow, wire);
      _emitAt('flow_started', {'flow': flow, 'step': 'start', 'screen': wire});
    }
  }

  void _closeView({DateTime? at}) {
    final v = _view;
    _view = null;
    if (v == null || v.wire == null) return;
    final bucket = PaContract.dwellBucket(v.dwell.elapsedMilliseconds);
    _emitAt('screen_view', {
      'screen': v.wire,
      'previous_screen': v.previous,
      'dwell_bucket': bucket,
      'quick_bounce': bucket == 'lt_2s',
    }, at: at);
    _lastWire = v.wire;
  }

  /// A -> B -> A -> B within 20 s: one back_and_forth per episode.
  void _detectBackAndForth(String wire) {
    final now = _sessionClock.elapsedMilliseconds;
    _recent.add((wire, now));
    if (_recent.length > 4) _recent.removeAt(0);
    if (_recent.length < 4) return;
    final a = _recent[0].$1, b = _recent[1].$1;
    if (a != b &&
        _recent[2].$1 == a &&
        _recent[3].$1 == b &&
        now - _recent[0].$2 <= 20000) {
      _emitAt('back_and_forth', {'screen': b, 'previous_screen': a});
      _recent.clear();
    }
  }

  // --- public facade --------------------------------------------------------

  void milestone(PaMilestone m) {
    if (!_enabled) return;
    try {
      if (_milestones.contains(m.wire)) return;
      _milestones.add(m.wire);
      unawaited(_prefs?.setStringList(kMilestones, _milestones.toList()));
      _emit(m.wire);
    } catch (e) {
      debugPrint('product analytics: milestone ($e)');
    }
  }

  void feature(PaFeature f) {
    final wire = f.wire;
    if (!_enabled || wire == null) return;
    _emitAt('feature_used', {'name': wire});
  }

  /// Completes the most recent open flow named in [flows] (if any).
  void flowCompleted(List<String> flows) {
    if (!_enabled) return;
    try {
      final entries = _flows.entries.toList().reversed;
      for (final e in entries) {
        if (flows.contains(e.value.flow)) {
          _flows.remove(e.key);
          _emitAt('flow_completed', {
            'flow': e.value.flow,
            'step': 'done',
            'screen': e.value.screen,
          });
          return;
        }
      }
    } catch (e) {
      debugPrint('product analytics: flow ($e)');
    }
  }

  /// A save was refused because [field] is invalid (name of the field only).
  void validationError(String field) {
    final wire = _view?.wire;
    if (!_enabled || wire == null || !PaContract.fields.contains(field)) {
      return;
    }
    final f = _flows[_view?.route];
    if (f != null) f.step = 'save';
    _emitAt('validation_error', {'field': field, 'screen': wire});
  }

  /// Non-fatal error counted by [code]; never a message or stack trace.
  void error(String code) {
    if (!_enabled || _errorsThisSession >= maxErrorsPerSession) return;
    _errorsThisSession++;
    final wire = _view?.wire;
    _emitAt('error', {
      'code': PaContract.errorCodes.contains(code) ? code : 'unknown',
      'screen': ?wire,
    });
  }

  /// An empty list/state was shown on the current screen (once per view).
  void emptyStateSeen() {
    final v = _view;
    if (!_enabled || v == null || v.wire == null) return;
    final event = v.searchActive ? 'search_no_result' : 'empty_state_seen';
    if (!v.once.add(event)) return;
    _emit(event, {'screen': v.wire});
  }

  /// The search box of the current screen changed (query text is not kept).
  void searchChanged(bool hasQuery) {
    final v = _view;
    if (!_enabled || v == null) return;
    v.searchActive = hasQuery;
    if (hasQuery && v.once.add('search')) feature(PaFeature.search);
  }

  // --- internals ------------------------------------------------------------

  void _emit(String event, [Map<String, Object?> props = const {}]) =>
      _emitAt(event, props);

  void _emitAt(String event, Map<String, Object?> props, {DateTime? at}) {
    final up = _uploader;
    final sid = _sessionId;
    if (!_enabled || up == null || sid == null) return;
    try {
      final e = <String, Object?>{
        'event': event,
        'event_id': _uuid(),
        'session_id': sid,
        'install_id': _meta['install_id'],
        'ts': _ts(at ?? _now()),
        'app_version': _meta['app_version'],
        'build': _meta['build'],
        'locale': _meta['locale'],
        'device_class': _meta['device_class'],
        'os': _meta['os'],
        'os_version': _meta['os_version'],
        if (props.isNotEmpty) 'properties': props,
      };
      if (!PaContract.isValidEvent(e)) {
        debugPrint('product analytics: invalid $event dropped');
        return;
      }
      up.enqueue(e);
      if (!_inBackground && up.length >= flushThreshold) _flush();
    } catch (e) {
      debugPrint('product analytics: emit ($e)');
    }
  }

  void _flush({bool force = false}) {
    final up = _uploader;
    if (up == null) return;
    unawaited(() async {
      try {
        if (force) await up.save();
        await up.flush();
      } catch (e) {
        debugPrint('product analytics: flush ($e)');
      }
    }());
  }

  Future<void> _sendFirstOpen(SharedPreferences prefs, int epoch) async {
    String? raw;
    try {
      raw = _testReferrer != null
          ? await _testReferrer!()
          : await _referrerChannel
                .invokeMethod<String>('getInstallReferrer')
                .timeout(const Duration(seconds: 5));
    } catch (_) {
      raw = null;
    }
    if (!_enabled || epoch != _epoch) return;
    _emit('first_open', PaReferrer.map(raw));
    await prefs.setBool(kFirstOpenSent, true);
  }

  void _refreshLocale() {
    final lang = _prefs?.getString('language');
    if (_testMeta == null && (lang == 'ar' || lang == 'en')) {
      _meta['locale'] = lang!;
    }
  }

  static Future<Map<String, String>> _resolveMeta(
    SharedPreferences prefs,
  ) async {
    var version = AppConstants.appVersion;
    var build = '0';
    try {
      final info = await PackageInfo.fromPlatform();
      if (PaContract.isAppVersion(info.version)) version = info.version;
      if (PaContract.isBuild(info.buildNumber)) build = info.buildNumber;
    } catch (_) {}
    var osVersion = '0';
    try {
      final info = await _deviceChannel.invokeMapMethod<String, dynamic>(
        'getDeviceInfo',
      );
      final release = '${info?['release'] ?? ''}';
      final m = RegExp(r'^\d{1,3}(?:\.\d{1,3}){0,3}').firstMatch(release);
      if (m != null) osVersion = m.group(0)!;
    } catch (_) {}
    final lang = prefs.getString('language');
    return {
      'app_version': version,
      'build': build,
      'locale': lang == 'en' ? 'en' : 'ar',
      'device_class': _deviceClass(),
      'os': Platform.isIOS ? 'ios' : 'android',
      'os_version': osVersion,
    };
  }

  static String _deviceClass() {
    try {
      final view = WidgetsBinding.instance.platformDispatcher.views.first;
      final size = view.physicalSize / view.devicePixelRatio;
      return size.shortestSide >= 600 ? 'tablet' : 'phone';
    } catch (_) {
      return 'phone';
    }
  }

  static final Random _rnd = Random.secure();

  static String _uuid() {
    final b = List<int>.generate(16, (_) => _rnd.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    String h(int i) => b[i].toRadixString(16).padLeft(2, '0');
    final s = List.generate(16, h).join();
    return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}-'
        '${s.substring(16, 20)}-${s.substring(20)}';
  }

  /// UTC, millisecond precision, `Z` suffix (server pattern).
  static String _ts(DateTime t) {
    final u = t.toUtc();
    String p(int v, [int w = 2]) => v.toString().padLeft(w, '0');
    return '${p(u.year, 4)}-${p(u.month)}-${p(u.day)}T${p(u.hour)}:'
        '${p(u.minute)}:${p(u.second)}.${p(u.millisecond, 3)}Z';
  }
}

/// Reports the visible page to [ProductAnalytics]. One instance is added to
/// `MaterialApp.navigatorObservers`; screens need no code of their own: the
/// screen widget is found in the route's subtree and looked up in
/// [PaScreens.registry]. Dialogs and sheets (non-page routes) are ignored.
class PaNavigatorObserver extends NavigatorObserver {
  final ProductAnalytics analytics;
  PaNavigatorObserver([ProductAnalytics? analytics])
    : analytics = analytics ?? ProductAnalytics.instance {
    this.analytics._observer = this;
  }

  final List<Route<dynamic>> _pages = [];
  final Map<Route<dynamic>, (Type, Widget)?> _resolved = {};

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! PageRoute) return;
    _pages.add(route);
    _scheduleTop();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _removed(route);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _removed(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) _removed(oldRoute, reschedule: false);
    if (newRoute is PageRoute) _pages.add(newRoute);
    _scheduleTop();
  }

  void _removed(Route<dynamic> route, {bool reschedule = true}) {
    if (!_pages.remove(route)) return;
    _resolved.remove(route);
    analytics.routeRemoved(route);
    if (reschedule) _scheduleTop();
  }

  void _scheduleTop() {
    if (_pages.isEmpty) return;
    final top = _pages.last;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pages.isEmpty || _pages.last != top) return;
      if (!analytics.isEnabled) return;
      try {
        final hit = _resolved[top] ?? _find(top);
        if (hit != null) _resolved[top] = hit;
        analytics.showRoute(top, hit?.$1, hit?.$2);
      } catch (e) {
        debugPrint('product analytics: observer ($e)');
      }
    });
  }

  static (Type, Widget)? _find(Route<dynamic> route) {
    final ctx = route is ModalRoute ? route.subtreeContext : null;
    if (ctx is! Element) return null;
    var budget = 400;
    (Type, Widget)? hit;
    void visit(Element e, int depth) {
      if (hit != null || depth > 40 || budget-- <= 0) return;
      final type = e.widget.runtimeType;
      if (PaScreens.registry.containsKey(type)) {
        hit = (type, e.widget);
        return;
      }
      e.visitChildElements((c) => visit(c, depth + 1));
    }

    visit(ctx, 0);
    return hit;
  }
}

/// Maps the existing (legacy) allowlisted events, already fired at the real
/// call sites, to v2 milestones, flows, features and error codes. Only event
/// names and allowlisted enum-like values are read; nothing else is copied.
abstract final class PaLegacyBridge {
  static void forward(String event, Map<String, dynamic>? p) {
    final pa = ProductAnalytics.instance;
    if (!pa.isEnabled) return;
    try {
      switch (event) {
        case 'document_created':
          final type = p?['type'];
          if (type == 'invoice') {
            pa.milestone(PaMilestone.firstInvoiceSaved);
            if (p?['has_payment'] == true) {
              pa.milestone(PaMilestone.firstPaymentSaved);
            }
            pa.flowCompleted(const ['create_invoice']);
          } else if (type == 'receipt' || type == 'expense') {
            if (type == 'receipt') pa.milestone(PaMilestone.firstPaymentSaved);
            pa.flowCompleted(const ['save_payment']);
          } else {
            pa.flowCompleted(const ['create_document']);
          }
        case 'payment_recorded':
          pa.milestone(PaMilestone.firstPaymentSaved);
          pa.flowCompleted(const ['save_payment']);
        case 'product_saved':
          if (p?['is_new'] == true) {
            pa.milestone(PaMilestone.firstItemCreated);
            pa.flowCompleted(const ['create_item']);
          }
        case 'contact_saved':
          if (p?['is_new'] == true && p?['kind'] == 'customer') {
            pa.milestone(PaMilestone.firstCustomerCreated);
            pa.flowCompleted(const ['create_customer']);
          }
        case 'report_opened':
          pa.milestone(PaMilestone.firstReportViewed);
          pa.feature(PaFeature.reports);
        case 'csv_exported':
          pa.feature(PaFeature.export);
        case 'csv_imported':
          pa.feature(PaFeature.import);
        case 'backup_created':
          pa.feature(PaFeature.backup);
        case 'backup_restored':
          if (p?['ok'] == true) pa.feature(PaFeature.restore);
        case 'trial_started':
          pa.milestone(PaMilestone.trialStarted);
        case 'activation_result':
          if (p?['ok'] == true) {
            pa.milestone(PaMilestone.activationSucceeded);
            pa.flowCompleted(const ['activate']);
          } else {
            pa.error(
              p?['reason'] == 'network_error' ? 'network' : 'activation_failed',
            );
          }
        case 'error_caught':
          pa.error(switch ((p?['kind'], p?['area'])) {
            ('network', _) => 'network',
            ('timeout', _) => 'timeout',
            ('io', _) => 'storage',
            (_, 'export') => 'export_failed',
            (_, 'activation') => 'activation_failed',
            (_, 'backup') => 'save_failed',
            _ => 'unknown',
          });
      }
    } catch (e) {
      debugPrint('product analytics: bridge ($e)');
    }
  }
}
