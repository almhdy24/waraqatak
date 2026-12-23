import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:waraqatak_sync/waraqatak_sync.dart' show RelayError, SyncErrorCodes, SyncException;

/// Why a sync connection failed, as one short code with its own plain
/// message (`SyncStrings.syncErrorText`); ANDROID_SYNC_INVESTIGATION.md.
///
/// "No internet" ([offline]) is only ever the answer after a real request
/// failed with a network error while the phone had no network at all. No
/// local connectivity check gates a request.
abstract final class SyncIssues {
  static const offline = 'offline';
  static const serverUnreachable = 'server_unreachable';
  static const serverBusy = 'server_busy';
  static const relayRouteMissing = 'relay_route_missing';
  static const keyScopeMissing = 'key_scope_missing';
  static const cloudNotConfigured = 'cloud_not_configured';
  static const licenceStale = 'licence_stale';
  static const licenceInvalid = 'licence_invalid';
  static const licenceLegacyKey = 'licence_legacy_key';
  static const licenceNotActivated = 'licence_not_activated';
  static const mobileDataOff = 'mobile_data_off';
  static const batterySaver = 'battery_saver';

  static final RegExp _safe = RegExp(r'[^a-z0-9_]');

  /// A network failure: [present] is whether the phone had any network
  /// when the request failed (read after the failure, never before).
  static String network(bool present) => present ? serverUnreachable : offline;

  /// True for exceptions thrown when no HTTP answer came back at all.
  static bool isNetworkError(Object e) =>
      e is SocketException ||
      e is TimeoutException ||
      e is HandshakeException ||
      e is TlsException ||
      e is http.ClientException ||
      e is HttpException ||
      (e is SyncException && e is! RelayError && e.code == SyncErrorCodes.transport);

  /// A relay answer (HTTP status and the gateway's `code`).
  static String fromHttp(int status, String code) {
    switch (code) {
      case SyncErrorCodes.clockSkew:
        return SyncErrorCodes.clockSkew;
      case SyncErrorCodes.helloRequired:
        return licenceStale;
      case SyncErrorCodes.licenceRequired:
        return licenceInvalid;
      case 'denied':
        // The key was accepted for config (tested at start), so on a sync
        // route this is the missing `sync.use` scope.
        return keyScopeMissing;
      case SyncErrorCodes.syncDisabled:
      case SyncErrorCodes.relayDisabled:
      case SyncErrorCodes.protocolMismatch:
        return code;
      case 'not_found':
        return relayRouteMissing;
      case SyncErrorCodes.rateLimited:
      case SyncErrorCodes.busy:
      case 'unavailable':
        return serverBusy;
    }
    if (status == 404 && code.startsWith('http_')) return relayRouteMissing;
    if (status == 429 || status >= 500) return serverBusy;
    final c = code.replaceAll(_safe, '');
    return c.isEmpty || c.length > 40 ? 'unknown_http_$status' : c;
  }

  /// Any failure of a sync step.
  static String classify(Object e, {required bool networkPresent}) {
    if (e is RelayError) return fromHttp(e.status, e.code);
    // An answer that was not the relay's JSON (web server error page).
    final m = e is SyncException ? RegExp(r'^HTTP (\d{3})$').firstMatch(e.message) : null;
    if (m != null) return fromHttp(int.parse(m.group(1)!), 'http_${m.group(1)}');
    if (isNetworkError(e)) return network(networkPresent);
    if (e is SyncException) return e.code;
    final t = e.runtimeType.toString().toLowerCase().replaceAll(_safe, '');
    return 'unknown_${t.isEmpty ? 'error' : t}';
  }
}

/// What the last relay requests answered (diagnostics): status per route,
/// the server's Date header and the time of the request. No bodies, no
/// headers other than Date, no query strings.
class RelayTrace {
  final Map<String, String> lastByRoute = {};
  DateTime? lastServerDate;
  DateTime? lastLocalAt;

  /// Phone clock minus server clock, from the last answer with a Date.
  Duration? get clockSkew {
    final s = lastServerDate;
    final l = lastLocalAt;
    return s == null || l == null ? null : l.difference(s);
  }

  /// Known relay routes only; anything else is `other`.
  static String routeOf(Uri u) {
    final i = u.path.indexOf('/sync/');
    final r = i < 0 ? '' : u.path.substring(i + 1);
    return RegExp(r'^sync/(status|hello|push|pull|ack|group/create|devices/(add|revoke|list)|snapshot/(get|put)|pair/(post|get)|keys/(put|get))$')
            .hasMatch(r)
        ? r
        : 'other';
  }

  void record(Uri url, String outcome, {String? date}) {
    lastByRoute[routeOf(url)] = outcome;
    DateTime? d;
    try {
      d = date == null ? null : HttpDate.parse(date);
    } on Object {
      d = null;
    }
    // The skew pairs one answer's Date with the time it arrived.
    if (d != null) {
      lastServerDate = d.toUtc();
      lastLocalAt = DateTime.now().toUtc();
    }
  }
}

/// Wraps the relay's HTTP client to fill a [RelayTrace].
class TracingClient extends http.BaseClient {
  TracingClient(this._inner, this.trace);
  final http.Client _inner;
  final RelayTrace trace;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    try {
      final r = await _inner.send(request);
      String? date;
      try {
        date = r.headers['date'];
        if (date != null) HttpDate.parse(date);
      } on Object {
        date = null;
      }
      trace.record(request.url, 'http_${r.statusCode}', date: date);
      return r;
    } on Object catch (e) {
      trace.record(request.url, 'error_${e.runtimeType.toString().toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '')}');
      rethrow;
    }
  }

  @override
  void close() => _inner.close();
}

/// Adds fixed headers to every request (the relay client builds its own
/// headers and has no hook for extra ones).
class HeaderClient extends http.BaseClient {
  HeaderClient(this._inner, this.headers);
  final http.Client _inner;
  final Map<String, String> headers;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    headers.forEach((k, v) => request.headers.putIfAbsent(k, () => v));
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
