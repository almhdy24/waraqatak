import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart';

import '../core/constants/cloud_config.dart';
import '../database/database_helper.dart';
import '../services/activation_service.dart';
import '../services/app_ops_service.dart';
import '../services/backup_encryption_service.dart';
import '../services/backup_service.dart';
import '../services/cloud/cloud_clients.dart';
import '../services/license_service.dart';
import 'lan_discovery.dart';
import 'sqlite_sync_store.dart';
import 'sync_derived.dart';
import 'sync_crypto.dart';
import 'sync_gate.dart';
import 'invite_delivery.dart';
import 'sync_issue.dart';
import 'sync_schema.dart';
import 'sync_sealer.dart';
import 'sync_secrets.dart';
import 'sync_founding.dart';

/// How this phone currently reaches the group (status chip, contract 12).
enum SyncLink { off, local, internet, offline, paused, syncing, attention }

@immutable
class SyncStatus {
  const SyncStatus({
    this.linked = false,
    this.block = SyncBlock.ownerOff,
    this.link = SyncLink.off,
    this.lastSync,
    this.error,
    this.firstSync = false,
    this.progress,
    this.conflicts = 0,
    this.admin = false,
    this.needsSnapshot = false,
  });

  final bool linked;
  final SyncBlock block;
  final SyncLink link;
  final DateTime? lastSync;

  /// Last error code (contract 8.6 codes plus client codes), or null.
  final String? error;

  /// The first full sync (founding or joining) is running.
  final bool firstSync;

  /// 0..1 while a long step runs.
  final double? progress;
  final int conflicts;
  final bool admin;
  final bool needsSnapshot;

  SyncStatus copyWith({
    bool? linked,
    SyncBlock? block,
    SyncLink? link,
    DateTime? lastSync,
    String? error,
    bool clearError = false,
    bool? firstSync,
    double? progress,
    bool clearProgress = false,
    int? conflicts,
    bool? admin,
    bool? needsSnapshot,
  }) => SyncStatus(
    linked: linked ?? this.linked,
    block: block ?? this.block,
    link: link ?? this.link,
    lastSync: lastSync ?? this.lastSync,
    error: clearError ? null : (error ?? this.error),
    firstSync: firstSync ?? this.firstSync,
    progress: clearProgress ? null : (progress ?? this.progress),
    conflicts: conflicts ?? this.conflicts,
    admin: admin ?? this.admin,
    needsSnapshot: needsSnapshot ?? this.needsSnapshot,
  );
}

/// A device of the group, for the devices screen.
class SyncDevice {
  const SyncDevice({
    required this.id,
    required this.name,
    required this.platform,
    required this.admin,
    required this.revoked,
    required this.me,
  });
  final String id;
  final String name;
  final String platform;
  final bool admin;
  final bool revoked;
  final bool me;
}

/// A request to link that arrived for the QR on screen.
class LinkRequest {
  const LinkRequest(this.id, this.name, this.platform, this.code);
  final String id;
  final String name;
  final String platform;
  final String code;
}

enum InviteState { waiting, request, approved, expired, rejected, failed }

/// The QR currently shown on this PC (inviter side, contract 6.5).
class LinkInvite extends ChangeNotifier {
  LinkInvite._(this.invite, this.rendezvous, this.text);

  final PairingInvite invite;
  final String rendezvous;

  /// `WQS1…` QR text.
  final String text;
  PendingJoin? _pending;
  InviteState state = InviteState.waiting;
  String? error;
  Timer? _poll;

  /// Why the PC's request cannot reach this phone right now (a SyncIssues
  /// code, from the last failed poll), or null while polling works.
  String? problem;

  /// Short code the owner can type on the PC instead of copying the link
  /// (InviteDelivery), or null when it could not be published.
  String? shortCode;

  /// The link was delivered to a PC that showed its code (scanned).
  bool deliveredToPc = false;

  RelayHttpClient? _client;

  void _problemChanged() => notifyListeners();

  DateTime get expiresAt =>
      DateTime.fromMillisecondsSinceEpoch(invite.qr.expiresAtSec * 1000);

  LinkRequest? get request => _pending == null
      ? null
      : LinkRequest(
          _pending!.request.deviceId,
          _pending!.request.name,
          _pending!.request.platform,
          _pending!.code,
        );

  void _set(InviteState s, [String? err]) {
    state = s;
    error = err;
    notifyListeners();
  }

  void _close() {
    _poll?.cancel();
    _poll = null;
  }
}

enum JoinState { sending, waiting, confirm, joining, done, failed }

/// This PC joining a group shown on a phone (first run "import from
/// phone"). The phone is the inviter; the PC cannot scan, so the owner
/// pastes the link text the phone shows under its QR.
class JoinAttempt extends ChangeNotifier {
  JoinAttempt._(this.qr);
  final QrPayload qr;
  JoinState state = JoinState.sending;
  String? error;
  String? code;
  List<GroupKey>? _keys;
  Uint8List? _inviterSign;
  Timer? _poll;

  void _set(JoinState s, [String? err]) {
    state = s;
    error = err;
    notifyListeners();
  }
}

/// Orchestrates device sync on this phone: engine, sealing, LAN client
/// sessions with the PC, relay sessions, pairing, unlinking, restore hook
/// and safety backups. Phones never listen on the network (contract 7.1)
/// and sync only while the app is in the foreground (no background work).
class SyncService with WidgetsBindingObserver {
  SyncService._();
  static final SyncService instance = SyncService._();

  final ValueNotifier<SyncStatus> status = ValueNotifier(const SyncStatus());

  /// Bumped after changes from other devices were applied (screens reload).
  final ValueNotifier<int> dataRevision = ValueNotifier(0);

  SyncEngine? _engine;
  SqliteSyncStore? _store;
  SyncSealer? _sealer;
  LinkInvite? _invite;
  SyncNet _net = SyncNet.instance;
  bool _foreground = true;
  bool? _licenceActive;
  DateTime? _licenceCheckedAt;
  Timer? _timer;
  Timer? _sealDebounce;
  bool _session = false;
  bool _initialized = false;
  DateTime? _lanSeen;
  DateTime? _relayOk;
  SyncSecrets _secrets = const SecureSyncSecrets();
  http.Client Function() _http = http.Client.new;
  Database? _dbOverride;

  /// LAN port (contract 7.1).
  static const int port = lanDefaultPort;
  static const platform = 'android';

  /// Tests only: another database, in-memory secrets, HTTP client, native
  /// network helpers and licence state.
  @visibleForTesting
  void debugConfigure({
    Database? db,
    SyncSecrets? secrets,
    http.Client Function()? client,
    SyncNet? net,
    bool? licenceActive,
  }) {
    if (db != null) _dbOverride = db;
    if (secrets != null) _secrets = secrets;
    if (client != null) _http = client;
    if (net != null) _net = net;
    if (licenceActive != null) {
      _licenceActive = licenceActive;
      _licenceCheckedAt = DateTime.now().add(const Duration(days: 3650));
    }
  }

  @visibleForTesting
  Future<void> debugReset() async {
    await idle();
    await _stopRunning();
    _dbOverride = null;
    _engine = null;
    _store = null;
    _sealer = null;
    _invite = null;
    _initialized = false;
    debugRelayAvailable = null;
    debugLicenceConfirmedAt = null;
    debugHardwareFingerprint = null;
    lastLicenceIssue = null;
    lastRelayIssue = null;
    lastFlagsIssue = null;
    _flagsTriedAt = null;
    relayTrace.lastByRoute.clear();
    status.value = const SyncStatus();
  }

  /// Tests only: a pairing request as the relay slot would deliver it.
  @visibleForTesting
  Future<void> debugPairRequest(String rendezvous, Uint8List request) async {
    final inv = _invite;
    if (inv == null || inv.rendezvous != rendezvous || inv.state != InviteState.waiting) {
      throw const SyncException(SyncErrorCodes.pairingRejected);
    }
    await _handleRequest(inv, request);
  }

  /// Tests only: the QR currently shown.
  @visibleForTesting
  LinkInvite? get debugInvite => _invite;

  Future<void> _bg = Future.value();

  /// Sessions started in the background are remembered so leaving or a
  /// reset waits for them instead of pulling the database away.
  void _background(Future<void> f) {
    _bg = Future.wait([_bg, f.catchError((Object _) {})]);
  }

  /// Completes when background sessions have finished.
  Future<void> idle() => _bg;

  SyncEngine? get engine => _engine;
  bool get isLinked => _engine?.isMember ?? false;

  /// Admin devices write fixed assets and bank reconciliation (5.6).
  bool get canWriteAdminOnly => !isLinked || status.value.admin;

  Future<Database> _db() async => _dbOverride ?? DatabaseHelper.instance.database;

  // ================================================================ state

  static const _kEnabled = 'app_enabled';
  static const _kPaused = 'app_paused';
  static const _kLastSync = 'app_last_sync';
  static const _kRelayGroup = 'app_relay_group';
  static const _kRelayDevices = 'app_relay_devices';
  static const _kPendingRevoke = 'app_pending_revoke';
  static const _kUpload = 'app_upload_snapshot';
  static const _kSafety = 'app_safety_backup';
  static const _kPcAddress = 'app_pc_address';
  static const _kPcCandidates = 'app_pc_candidates';
  static const _kLicenceOk = 'app_licence_ok';
  static const _kMobileData = 'app_mobile_data';

  Future<String?> _get(String key) async {
    final db = await _db();
    final r = await db.rawQuery('SELECT value FROM sync_state WHERE key = ?', [key]);
    return r.isEmpty ? null : r.first['value'] as String?;
  }

  Future<void> _put(String key, String? value) async {
    final db = await _db();
    if (value == null) {
      await db.delete('sync_state', where: 'key = ?', whereArgs: [key]);
    } else {
      await db.rawInsert(
        'INSERT OR REPLACE INTO sync_state (key, value) VALUES (?, ?)',
        [key, value],
      );
    }
  }

  /// Path of the newest safety backup made for sync (rollback).
  Future<String?> safetyBackupPath() => _get(_kSafety);

  // ============================================================ lifecycle

  /// Called once after the database opened. Does nothing until the owner
  /// has linked this phone (sync is off by default, contract 11).
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      WidgetsBinding.instance.addObserver(this);
    } on Object {
      // No binding (pure Dart tests): foreground assumed.
    }
    if (!kIsWeb && Platform.isAndroid) {
      // Platform crypto checked against the contract vectors; large batch
      // and snapshot encryption off the UI isolate.
      await SyncCrypto.install();
    }
    BackupService.beforeRestoreHook = onBeforeRestore;
    BackupService.afterRestoreHook = onAfterRestore;
    AppOpsService.instance.configRevision.addListener(_onConfig);
    final db = await _db();
    final has = await db.rawQuery(
      "SELECT 1 FROM sqlite_master WHERE type='table' AND name='sync_state'",
    );
    if (has.isEmpty) return;
    if (await _get(StateKeys.group) == null) return;
    await _open();
    await refresh();
  }

  Future<SyncEngine> _open() async {
    final e = _engine;
    if (e != null) return e;
    final store = SqliteSyncStore(await _db());
    final engine = await SyncEngine.open(
      store: store,
      secrets: _secrets,
      schema: waraqatakSchemaV1,
    );
    _store = store;
    _engine = engine;
    _sealer = SyncSealer(engine, store);
    return engine;
  }

  void _onConfig() => unawaited(refresh());

  /// Re-evaluates switches and licence, starts or stops the LAN server and
  /// the timer, and publishes the status. Safe to call often.
  Future<void> refresh() async {
    final e = _engine;
    final linked = e?.isMember ?? false;
    final ownerOn = await _get(_kEnabled) == '1' && linked;
    final paused = await _get(_kPaused) == '1';
    final block = SyncGate.current(
      ownerOn: ownerOn,
      paused: paused,
      licenceActive: await _licenceIsActive(),
      licenceConfirmedAt: await _licenceConfirmedAt(),
    );
    final last = DateTime.tryParse(await _get(_kLastSync) ?? '');
    var admin = false;
    var needs = false;
    var conflicts = 0;
    if (e != null && linked) {
      admin = (await e.roster())[e.deviceId]?.isAdmin ?? false;
      needs = await e.needsSnapshot();
      DatabaseHelper.documentSeries = await _series(e);
      final db = await _db();
      conflicts = ((await db.rawQuery(
                'SELECT COUNT(*) AS n FROM sync_conflicts WHERE resolved_at IS NULL '
                "AND conflict_id NOT LIKE 'roster%'",
              )).first['n'] as num?)
              ?.toInt() ??
          0;
    } else {
      DatabaseHelper.documentSeries = null;
    }
    if (block == SyncBlock.none && linked) {
      await _startRunning();
    } else {
      await _stopRunning();
    }
    final now = DateTime.now();
    SyncLink link;
    if (!linked || block == SyncBlock.ownerOff) {
      link = SyncLink.off;
    } else if (block == SyncBlock.paused) {
      link = SyncLink.paused;
    } else if (block != SyncBlock.none) {
      link = SyncLink.attention;
    } else if (_session) {
      link = SyncLink.syncing;
    } else if (_lanSeen != null && now.difference(_lanSeen!) < const Duration(minutes: 5)) {
      link = SyncLink.local;
    } else if (_relayOk != null && now.difference(_relayOk!) < const Duration(minutes: 5)) {
      link = SyncLink.internet;
    } else {
      link = SyncLink.offline;
    }
    status.value = status.value.copyWith(
      linked: linked,
      block: block,
      link: link,
      lastSync: last,
      admin: admin,
      needsSnapshot: needs,
      conflicts: conflicts,
    );
  }

  /// Series of this replica; after a restore, until the snapshot binds the
  /// new replica, the one it will take (contract 5.3).
  Future<String?> _series(SyncEngine e) async {
    final s = await e.series();
    if (s != null || e.replica == null) return s;
    final used = (await e.roster()).usedSeries;
    return seriesCandidates(e.replica!).firstWhere((x) => !used.contains(x));
  }

  /// Local entitlement, read at most once a minute (licence code untouched).
  Future<bool> _licenceIsActive() async {
    final at = _licenceCheckedAt;
    if (_licenceActive != null && at != null && DateTime.now().difference(at) < const Duration(minutes: 1)) {
      return _licenceActive!;
    }
    _licenceActive = await SyncLicence.active();
    _licenceCheckedAt = DateTime.now();
    return _licenceActive!;
  }

  /// Licence first (owner request): before turning sync on, showing a link
  /// or joining, a definite licence problem is reported at once, before the
  /// safety backup and the first sealing, instead of as a relay refusal
  /// later. A failed request (no network, server not reachable) does not
  /// block here: the relay checks the licence again on every session.
  Future<void> requireLicence() async {
    if (!await _licenceIsActive()) throw const SyncException(SyncIssues.licenceNotActivated);
    lastLicenceIssue = null;
    await _confirmLicenceIfStale();
    final issue = lastLicenceIssue;
    if (issue == null || issue == SyncIssues.offline || issue == SyncIssues.serverUnreachable) return;
    throw SyncException(issue);
  }

  /// A server confirmation of the licence or trial (contract 11): from a
  /// relay `hello` (8.2.1) or the app's own online check.
  Future<void> _stampLicence() => _put(_kLicenceOk, DateTime.now().toUtc().toIso8601String());

  Future<void> _confirmLicenceIfStale() async {
    final at = await _licenceConfirmedAt();
    final now = DateTime.now();
    // Re-confirm a day before the 7-day limit, so sync never stops on a
    // shop that opens the app daily.
    final future = at != null && at.toUtc().isAfter(now.toUtc().add(const Duration(minutes: 5)));
    if (at != null && !future && now.toUtc().difference(at.toUtc()) < SyncGate.maxConfirmationAge - const Duration(days: 1)) {
      return;
    }
    if (!await _licenceIsActive()) return;
    await _checkLicenceOnline();
  }

  /// Asks the server about the licence; remembers why it was not confirmed
  /// (diagnostics and the screens' messages). True when confirmed.
  Future<bool> _checkLicenceOnline() async {
    final r = await SyncLicence.check();
    lastLicenceIssue = switch (r) {
      LicenceCheck.confirmed => null,
      LicenceCheck.invalid => SyncIssues.licenceInvalid,
      LicenceCheck.legacyKey => SyncIssues.licenceLegacyKey,
      LicenceCheck.notConfigured => SyncIssues.cloudNotConfigured,
      LicenceCheck.notActivated => SyncIssues.licenceNotActivated,
      LicenceCheck.unreachable => SyncIssues.network(await _networkPresent()),
    };
    if (lastLicenceIssue != null) await _log('warn', lastLicenceIssue!);
    if (r == LicenceCheck.confirmed) await _stampLicence();
    return r == LicenceCheck.confirmed;
  }

  /// Read after a failure only, to tell "no network" from "server not
  /// reachable"; never a gate before a request.
  Future<bool> _networkPresent() async => (await _net.state()).connected;

  /// Why the licence was last not confirmed (a SyncIssues code), or null.
  String? lastLicenceIssue;

  /// Last classified relay failure (a SyncIssues or relay code), or null.
  String? lastRelayIssue;

  /// Status, server Date and time of the last relay requests.
  final RelayTrace relayTrace = RelayTrace();

  /// Redacted details of a connection problem for "copy details" and the
  /// diagnostics report: codes, HTTP statuses per relay route, network type,
  /// licence confirmation age and clock skew. No keys, ids, addresses or
  /// link text.
  Future<String> issueDetails(String code) async =>
      'code: ${_safeCode(code)}\n${await connectionSummary()}';

  static String _safeCode(String c) => RegExp(r'^[a-z0-9_]{1,48}$').hasMatch(c) ? c : 'other';

  Future<String> connectionSummary() async {
    final n = await _net.state();
    final f = RemoteSyncFlags.read();
    final confirmed = await _licenceConfirmedAt();
    final skew = relayTrace.clockSkew;
    final routes = [for (final e in relayTrace.lastByRoute.entries) '${e.key}=${_safeCode(e.value)}'];
    final net = !n.connected ? 'none' : (n.local ? 'wifi' : 'mobile');
    return 'network: $net${n.metered ? ', metered' : ''}${n.powerSave ? ', battery saver' : ''}'
        '${await mobileDataAllowed() ? ', mobile data allowed' : ''}\n'
        'flags received: ${AppOpsService.instance.hasConfigKey('sync_enabled') ? 'yes' : 'no${lastFlagsIssue == null ? '' : ' ($lastFlagsIssue)'}'}\n'
        'flags seen: sync_enabled=${f.syncEnabled} relay_enabled=${f.relayEnabled} min_protocol=${f.minProtocol ?? 'invalid'}\n'
        'bundled key scope sync.use: ${(AppCloudConfig.file?.syncScope ?? false) ? 'present' : 'absent'}, '
        'cloud client: ${CloudClients.isConfigured ? 'configured' : 'not configured'}\n'
        'relay: ${relayUnavailableReason() ?? 'available'}\n'
        'licence confirmed: ${confirmed == null ? 'never' : '${DateTime.now().difference(confirmed).inHours} h ago'}'
        '${lastLicenceIssue == null ? '' : ', last check: $lastLicenceIssue'}\n'
        'last relay issue: ${lastRelayIssue ?? '-'}\n'
        'last relay answers: ${routes.isEmpty ? '-' : routes.join(' ')}\n'
        'clock skew vs server: ${skew == null ? '-' : '${skew.inSeconds} s'}\n';
  }

  /// Why the server's sync flags are not known on this device, or null when
  /// they have been received (a fresh install before its first successful
  /// config fetch reads every flag as "off").
  String? lastFlagsIssue;
  DateTime? _flagsTriedAt;

  /// Fetches the config once more when the sync flags were never received,
  /// so "off" is never reported for flags that simply did not arrive yet.
  Future<void> ensureFlags({bool force = false}) async {
    final ops = AppOpsService.instance;
    if (ops.hasConfigKey('sync_enabled')) {
      lastFlagsIssue = null;
      return;
    }
    final last = _flagsTriedAt;
    if (!force && last != null && DateTime.now().difference(last) < const Duration(seconds: 30)) return;
    _flagsTriedAt = DateTime.now();
    await ops.syncRemoteConfig(force: true);
    if (ops.hasConfigKey('sync_enabled')) {
      lastFlagsIssue = null;
      return;
    }
    final err = ops.lastConfigError;
    lastFlagsIssue = err == null ? 'flags_missing' : SyncIssues.classify(err, networkPresent: await _networkPresent());
    await _log('warn', 'flags_$lastFlagsIssue');
  }

  /// The message code for a start block (screens).
  String blockIssue(SyncBlock b) => switch (b) {
    SyncBlock.serviceOff => lastFlagsIssue ?? SyncErrorCodes.syncDisabled,
    SyncBlock.updateRequired => SyncErrorCodes.protocolMismatch,
    SyncBlock.licenceNeeded => SyncIssues.licenceInvalid,
    SyncBlock.licenceNeedsInternet => lastLicenceIssue ?? SyncIssues.licenceStale,
    SyncBlock.ownerOff => 'owner_off',
    SyncBlock.paused => 'paused',
    SyncBlock.none => '',
  };

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final fg = state == AppLifecycleState.resumed;
    if (fg == _foreground) return;
    _foreground = fg;
    if (fg) {
      _markActive();
      unawaited(refresh().then((_) => _background(syncNow(quiet: true))));
    } else {
      unawaited(_stopRunning());
    }
  }

  /// Faster checks while the shop is busy (owner report: changes from the
  /// other device arrived late). For [activeWindow] after a local change,
  /// received data, a manual sync or opening the app, a session runs on
  /// every 15 s tick instead of every 2 minutes. Requests stay bounded: an
  /// idle shop costs what it did before.
  static const activeWindow = Duration(minutes: 10);
  DateTime? _activeUntil;
  void _markActive() => _activeUntil = DateTime.now().add(activeWindow);
  bool get _isActive => _activeUntil != null && DateTime.now().isBefore(_activeUntil!);

  Future<void> _startRunning() async {
    if (!_foreground) return;
    // Every 15 s while the app is open: local changes go out a few seconds
    // after they were made; otherwise a session every 2 minutes (every 10
    // with battery saver). Nothing runs in the background (no service).
    // Opening the app counts as activity: fresh data first.
    if (_timer == null) _markActive();
    var ticks = 0;
    _timer ??= Timer.periodic(const Duration(seconds: 15), (_) async {
      ticks++;
      final db = await _db();
      final dirty = ((await db.rawQuery('SELECT COUNT(*) AS n FROM sync_dirty')).first['n'] as num?)?.toInt() ?? 0;
      final saver = (await _net.state()).powerSave;
      if (dirty > 0 || (_isActive && !saver) || ticks % (saver ? 40 : 8) == 0) _background(syncNow(quiet: true));
    });
  }

  Future<void> _stopRunning() async {
    _timer?.cancel();
    _timer = null;
  }

  // Diagnostics (redacted report, SyncDiagnostics): where the PC was last
  // found and when each transport last worked.
  String? lastDiscovery;
  int lastDiscoveryNsd = 0;
  DateTime? lastDiscoveryAt;
  DateTime? get lastLanAt => _lanSeen;
  DateTime? get lastRelayAt => _relayOk;
  SyncNet get net => _net;

  Future<void> _log(String level, String code, {int? ms}) async {
    final s = _store;
    if (s == null) return;
    try {
      await s.db.insert('sync_log', {
        'at': DateTime.now().toUtc().toIso8601String(),
        'level': level,
        'code': code,
        if (ms != null) 'detail': 'ms=$ms',
      });
    } on DatabaseException {
      debugPrint('[sync] log failed');
    }
  }

  /// Recent log lines (codes only) for the sync log screen.
  Future<List<Map<String, Object?>>> recentLog() async {
    final db = await _db();
    return db.rawQuery('SELECT at, level, code, detail FROM sync_log ORDER BY id DESC LIMIT 100');
  }

  /// Counts for the diagnostics report (no content).
  Future<Map<String, int>> diagnosticCounts() async {
    final db = await _db();
    Future<int> n(String sql) async => ((await db.rawQuery(sql)).first.values.first as num?)?.toInt() ?? 0;
    return {
      'pending_marks': await n('SELECT COUNT(*) FROM sync_dirty'),
      'unsent_changes': await n('SELECT COUNT(*) FROM sync_ops WHERE batch_seq IS NULL'),
      'open_conflicts': await n("SELECT COUNT(*) FROM sync_conflicts WHERE resolved_at IS NULL AND conflict_id NOT LIKE 'roster%'"),
    };
  }

  // ============================================================ switches

  Future<void> pause() async {
    await _put(_kPaused, '1');
    await refresh();
  }

  Future<void> resume() async {
    await _put(_kPaused, null);
    await refresh();
    _background(syncNow());
  }

  /// A few seconds after local writes (contract 2.2).
  void localChange() {
    if (!isLinked) return;
    _markActive();
    _sealDebounce?.cancel();
    _sealDebounce = Timer(const Duration(seconds: 5), () => _background(syncNow(quiet: true)));
  }

  // ============================================================ founding

  Future<String> _safetyBackup() async {
    final path = await BackupService.createSafetyBackup();
    await _put(_kSafety, path);
    return path;
  }

  /// Turns sync on with this phone as the first device (contract 10.1).
  /// Makes the mandatory safety backup, brings document movements and
  /// stock facts in line with the contract, then seals every row once.
  Future<void> found({String? name}) async {
    await requireLicence();
    final db = await _db();
    if (await SyncDerived.paidMismatches(db) > 0) {
      throw SyncException('paid_mismatch', '${await SyncDerived.paidMismatches(db)}');
    }
    status.value = status.value.copyWith(firstSync: true, progress: 0, clearError: true);
    try {
      await _safetyBackup();
      // Android runs the id backfill at founding instead of at every start
      // (sync_schema.dart postOpen); bookkeeping only, no dirty marks.
      await db.transaction((t) async {
        await t.execute('UPDATE sync_context SET applying = 1 WHERE id = 1');
        await SyncSchema.backfill(t);
        await t.execute('UPDATE sync_context SET applying = 0 WHERE id = 1');
      });
      final e = await _open();
      await foundGroup(
        engine: e,
        store: _store!,
        sealer: _sealer!,
        name: name ?? await _deviceName(),
        platform: platform,
        progress: (d, t) {
          status.value = status.value.copyWith(progress: t == 0 ? 1 : d / t);
        },
      );
      await _put(_kEnabled, '1');
      await _put(_kUpload, '1');
    } finally {
      status.value = status.value.copyWith(firstSync: false, clearProgress: true);
    }
    await refresh();
    _background(syncNow());
  }

  /// The phone model ("Samsung Galaxy A16"), shown to the other devices.
  static Future<String> _deviceName() async {
    String h;
    try {
      h = await LicenseService.instance.getDeviceModel();
    } on Object {
      h = 'Android';
    }
    h = h.trim().isEmpty ? 'Android' : h.trim();
    return h.length > 40 ? h.substring(0, 40) : h;
  }

  /// What would stop sync if the owner turned it on now (screens).
  Future<SyncBlock> startBlock() async => SyncGate.current(
        ownerOn: true,
        paused: false,
        licenceActive: await _licenceIsActive(),
        licenceConfirmedAt: await _licenceConfirmedAt(),
      );

  /// Before linking: asks the server about the licence when sync's own
  /// confirmation is missing or old (needs the internet once).
  Future<SyncBlock> confirmLicenceForLinking() async {
    await ensureFlags();
    final b = await startBlock();
    if (b == SyncBlock.licenceNeedsInternet && await _checkLicenceOnline()) {
      return startBlock();
    }
    return b;
  }

  // ======================================================= network policy

  /// Owner setting: relay sync on mobile data. On by default (owner
  /// request, 1.7.0 beta 4): most shops have no Wi-Fi, and a phone that
  /// silently waits for Wi-Fi looks broken. Only an explicit "off" ('0')
  /// turns it off; phones that never changed it ('1' or unset) sync.
  Future<bool> mobileDataAllowed() async => await _get(_kMobileData) != '0';

  Future<void> setMobileDataAllowed(bool on) async {
    await _put(_kMobileData, on ? '1' : '0');
    await refresh();
  }

  /// Relay sessions: never on a metered network unless the owner allowed
  /// it, and with battery saver only when the owner pressed "Sync now".
  Future<bool> relayAllowedNow({required bool manual}) async => await relayPolicyIssue(manual: manual) == null;

  /// The owner's policies only (mobile data, battery saver). Whether the
  /// phone is online is never checked here: the request is made and its
  /// failure classified (SyncIssues).
  Future<String?> relayPolicyIssue({required bool manual}) async {
    final n = await _net.state();
    // Android reports "metered" when there is no network at all; that is
    // not the mobile-data case (the request will be classified instead).
    if (n.connected && n.metered && !await mobileDataAllowed()) return SyncIssues.mobileDataOff;
    if (n.powerSave && !manual) return SyncIssues.batterySaver;
    return null;
  }

  // ============================================================== relay

  /// Tests only: pretends the server confirmed the licence at this time.
  @visibleForTesting
  DateTime? debugLicenceConfirmedAt;

  Future<DateTime?> _licenceConfirmedAt() async =>
      debugLicenceConfirmedAt ?? DateTime.tryParse(await _get(_kLicenceOk) ?? '');

  /// Tests only: forces [relayAvailable].
  @visibleForTesting
  bool? debugRelayAvailable;

  bool get relayAvailable => relayUnavailableReason() == null;

  /// Why this build cannot use the relay now, or null: the server's
  /// switches as last received, the cloud client, and the `sync.use` scope
  /// of the bundled public key (assets/elmahdi-services.json).
  String? relayUnavailableReason() {
    final forced = debugRelayAvailable;
    if (forced != null) return forced ? null : SyncErrorCodes.relayDisabled;
    final f = RemoteSyncFlags.read();
    if (lastFlagsIssue != null && !f.syncEnabled) return lastFlagsIssue;
    if (!f.syncEnabled) return SyncErrorCodes.syncDisabled;
    if (!f.relayEnabled) return SyncErrorCodes.relayDisabled;
    if (!CloudClients.isConfigured) return SyncIssues.cloudNotConfigured;
    if (!(AppCloudConfig.file?.syncScope ?? false)) return SyncIssues.keyScopeMissing;
    return null;
  }

  Future<RelayHttpClient?> _relay(String group) async {
    if (!relayAvailable) return null;
    final installation = await LicenseService.instance.readInstallationKey();
    if (installation == null) return null;
    // The relay checks the licence with the licence service (Gateway.php,
    // Licensing::access) using X-Installation-Key AND X-Hardware-Fingerprint.
    // A licence bound to hardware (activated with the fingerprint, as this app
    // does) only matches with the same fingerprint; without the header the
    // relay answered 402 licence_required to licensed devices.
    final fingerprint = await _hardwareFingerprint();
    final base = Uri.parse(
      '${AppCloudConfig.apiBaseUrl}/api/v1/projects/${AppCloudConfig.activeProject}'
      '/envs/${AppCloudConfig.activeEnvironment}/apps/${AppCloudConfig.activeApp}/',
    );
    return RelayHttpClient(
      appBase: base,
      projectKey: AppCloudConfig.publicKey,
      identity: _engine!.identity,
      group: group,
      installationKey: installation,
      client: TracingClient(
        fingerprint == null ? _http() : HeaderClient(_http(), {'X-Hardware-Fingerprint': fingerprint}),
        relayTrace,
      ),
    );
  }

  /// Tests only: the hardware fingerprint the relay requests carry (CI
  /// runners have no OS device id).
  @visibleForTesting
  String? debugHardwareFingerprint;

  /// The same fingerprint the licence calls send (ActivationService).
  Future<String?> _hardwareFingerprint() async =>
      debugHardwareFingerprint ?? await ActivationService.deviceFingerprint();

  /// Founder/admin bookkeeping on the relay: group, admitted devices and
  /// unlinks made while offline (6.7: never blocked by licence freshness).
  Future<void> _relayHousekeeping(SyncEngine e, RelayHttpClient c) async {
    final roster = await e.roster();
    final me = roster[e.deviceId];
    if (me == null || !me.isAdmin) return;
    if (await _get(_kRelayGroup) != e.group) {
      try {
        await c.createGroup(platform);
      } on RelayError catch (err) {
        if (err.code != 'group_exists') rethrow;
      }
      await _put(_kRelayGroup, e.group);
    }
    final added = {...(jsonDecode(await _get(_kRelayDevices) ?? '[]') as List).cast<String>()};
    for (final d in roster.active) {
      if (d.id == e.deviceId || added.contains(d.id)) continue;
      try {
        await c.addDevice(d.signPublic, d.platform, admin: d.isAdmin);
        added.add(d.id);
      } on RelayError catch (err) {
        if (err.code == SyncErrorCodes.deviceRevoked) {
          added.add(d.id);
        } else if (err.code != SyncErrorCodes.deviceCap) {
          rethrow;
        }
      }
    }
    await _put(_kRelayDevices, jsonEncode(added.toList()));
    final pending = (jsonDecode(await _get(_kPendingRevoke) ?? '[]') as List).cast<String>();
    for (final target in pending.toList()) {
      await unlinkViaRelay(e, c, target);
      pending.remove(target);
      await _put(_kPendingRevoke, pending.isEmpty ? null : jsonEncode(pending));
    }
  }

  /// One sync now: with the PC over the shop Wi-Fi when it answers,
  /// otherwise over the relay (also run by the timer and after local
  /// writes). Errors are shown in plain words, nothing is lost.
  Future<void> syncNow({bool quiet = false}) async {
    final e = _engine;
    if (e == null || !e.isMember || _session) return;
    // Taken before the first await, so a timer and a tap cannot both start
    // a session.
    _session = true;
    try {
      if (!quiet) {
        _markActive();
        unawaited(AppOpsService.instance.syncRemoteConfig(force: true));
      }
      await _confirmLicenceIfStale();
      await refresh();
    } on Object {
      _session = false;
      rethrow;
    }
    if (status.value.block != SyncBlock.none) {
      _session = false;
      return;
    }
    final previousError = status.value.error;
    status.value = status.value.copyWith(link: SyncLink.syncing, clearError: true);
    final sessionClock = Stopwatch()..start();
    String? lanError;
    try {
      await _sealer!.sealDirty();
      var lanDone = false;
      try {
        lanDone = await _lanSessionWithPc(e);
      } on SyncException catch (err) {
        lanError = err.code;
      } on SocketException {
        lanError = SyncErrorCodes.transport;
      }
      final roster = await e.roster();
      final admin = roster[e.deviceId]?.isAdmin ?? false;
      final upload = await _get(_kUpload) == '1';
      // The PC forwards everything to the relay; the phone talks to the
      // relay itself only without the PC, or as an admin phone with a
      // snapshot to upload (contract 8.4).
      if (!lanDone || (admin && upload)) {
        final why = relayUnavailableReason() ?? await relayPolicyIssue(manual: !quiet);
        final c = why == null ? await _relay(e.group!) : null;
        if (c != null) {
          if (await e.needsSnapshot()) {
            status.value = status.value.copyWith(firstSync: true);
            await _safetyBackup();
          }
          await _relayHousekeeping(e, c);
          final result = await SyncSession(e, RelayChannel(c), uploadSnapshot: upload).run();
          if (result.snapshotUploaded) await _put(_kUpload, null);
          if (result.applied > 0 || result.snapshotImported) {
            dataRevision.value++;
            _markActive();
          }
          _relayOk = DateTime.now();
          // The relay re-checked this device's licence in hello (8.2.1).
          await _stampLicence();
          await _put(_kLastSync, DateTime.now().toIso8601String());
        } else if (!lanDone) {
          await e.seal();
          // The PC was not found on this network: say why the internet
          // path was not used (switches, scope, mobile data, battery saver,
          // licence not activated) rather than a generic error.
          // (Here the relay is not used: a reason above, or no installation
          // key so _relay() gave no client.)
          throw SyncException(why ?? SyncIssues.licenceNotActivated, lanError ?? '', true);
        }
      }
      if (lanDone) await _log('info', 'session_lan_ok', ms: sessionClock.elapsedMilliseconds);
      if (_relayOk != null && DateTime.now().difference(_relayOk!) < const Duration(seconds: 5)) {
        await _log('info', 'session_relay_ok', ms: sessionClock.elapsedMilliseconds);
      }
    } on Object catch (err) {
      final code = SyncIssues.classify(err, networkPresent: await _networkPresent());
      final repeated = quiet && previousError == code;
      lastRelayIssue = code;
      status.value = status.value.copyWith(error: code);
      final soft = (err is SyncException && err.retryable) || SyncIssues.isNetworkError(err);
      // Background syncs repeat every few seconds: log a code once.
      if (!repeated) await _log(soft ? 'warn' : 'error', code, ms: sessionClock.elapsedMilliseconds);
    } finally {
      _session = false;
      status.value = status.value.copyWith(firstSync: false);
      await refresh();
    }
  }

  /// One LAN session with the PC (contract 7): found by last address, the
  /// QR candidates, NSD or a bounded subnet probe; the PC must be a device
  /// of our roster (keys checked in the handshake). False when no PC
  /// answers on this network.
  Future<bool> _lanSessionWithPc(SyncEngine e) async {
    final n = await _net.state();
    if (!n.local) return false;
    final candidates = [
      for (final c in (jsonDecode(await _get(_kPcCandidates) ?? '[]') as List)) '$c',
    ];
    final host = await findPc(
      net: _net,
      lastKnown: await _get(_kPcAddress),
      qrCandidates: candidates,
      allowProbe: !n.powerSave,
      report: (source, nsd) {
        lastDiscovery = source;
        lastDiscoveryNsd = nsd;
        lastDiscoveryAt = DateTime.now();
      },
    );
    if (host == null) return false;
    final hp = parseHostPort(host)!;
    final roster = await e.roster();
    // Before the first snapshot the roster is empty: only the inviter
    // pinned by the QR may answer (contract 6.5, 10.3).
    final boot = <String, Uint8List>{};
    final bootRaw = await _get(StateKeys.bootstrap);
    if (bootRaw != null) {
      for (final b in asMap(Canonical.decodeString(bootRaw)).entries) {
        if (b.value is Uint8List) boot[b.key] = b.value as Uint8List;
      }
    }
    if (await e.needsSnapshot()) {
      status.value = status.value.copyWith(firstSync: true);
      await _safetyBackup();
    }
    final ch = await LanChannel.connect(
      host: hp.$1,
      port: hp.$2,
      me: e.identity,
      group: e.group!,
      serverKeyOf: (d) {
        final dev = roster[d];
        // The PC answering must be an active device of this group; during
        // the first snapshot the roster comes from the pinned inviter.
        if (dev != null) return dev.isRevoked ? null : dev.signPublic;
        return boot[d];
      },
      nowMs: () => DateTime.now().millisecondsSinceEpoch,
    );
    try {
      final r = await SyncSession(e, ch).run();
      if (r.applied > 0 || r.snapshotImported) {
        dataRevision.value++;
        _markActive();
      }
      if (r.verified == false) await _log('error', SyncErrorCodes.verifyFailed);
    } finally {
      await ch.close();
    }
    _lanSeen = DateTime.now();
    await _put(_kPcAddress, host);
    await _put(_kLastSync, DateTime.now().toIso8601String());
    return true;
  }

  // ============================================================ inviting

  /// Shows a new QR (2 minutes, single use, judged by this PC's clock).
  /// Founds the group first when this PC is not linked yet.
  Future<LinkInvite> startInvite() async {
    final e = _engine;
    if (e == null || !e.isMember) throw const SyncException('not_member');
    await requireLicence();
    cancelInvite();
    await ensureFlags();
    final now = DateTime.now().millisecondsSinceEpoch;
    // A phone runs no LAN server (contract 7.1): the PC links to this
    // phone's group through the relay only, with the pasted link text.
    final why = relayUnavailableReason() ?? await relayPolicyIssue(manual: true);
    if (why != null) throw SyncException(why);
    final c = await _relay(e.group!);
    if (c == null) throw const SyncException(SyncIssues.licenceNotActivated);
    const relay = true;
    const lan = <LanCandidate>[];
    final invite = PairingInvite.create(
      group: e.group!,
      inviter: e.identity,
      nowMs: now,
      lan: lan,
      relay: relay,
    );
    final inv = LinkInvite._(invite, await invite.qr.rendezvous(), invite.qr.encode());
    _invite = inv;
    inv._client = c;
    // The short code: the same link, sealed in a one-time relay slot that
    // only this code opens (docs/LINK_DELIVERY.md). Best effort: without it
    // the owner can still scan the PC's code or copy the link.
    try {
      final code = InviteDelivery.newCode();
      final slot = await InviteDelivery.fromCode(code);
      await c.pairPost(slot.slot, 'acc', await InviteDelivery.seal(inv.text, slot.identity.kxPublic));
      inv.shortCode = code;
    } on Object catch (err) {
      unawaited(_log('warn', 'short_code_${SyncIssues.classify(err, networkPresent: true)}'));
    }
    inv._poll = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (inv.state != InviteState.waiting) return;
      try {
        final req = await c.pairGet(inv.rendezvous, 'req');
        inv.problem = null;
        if (req != null) await _handleRequest(inv, req);
      } on Object catch (err) {
        // Retried on the next tick; the QR stays valid for 2 minutes. The
        // screen shows why the PC's request cannot arrive meanwhile.
        final code = SyncIssues.classify(err, networkPresent: await _networkPresent());
        if (inv.problem != code) {
          inv.problem = code;
          lastRelayIssue = code;
          inv._problemChanged();
          unawaited(_log('warn', code));
        }
      }
    });
    return inv;
  }

  /// The PC shows a code (ticket) and this phone scanned it: the link goes to
  /// the PC sealed for the key in that code. The PC then sends its request,
  /// which arrives on this invite as usual.
  Future<void> deliverToPc(LinkInvite inv, String ticketText) async {
    final c = inv._client;
    if (c == null || inv.state != InviteState.waiting || !identical(_invite, inv)) {
      throw const SyncException(SyncErrorCodes.qrExpired);
    }
    final target = InviteDelivery.parseTicket(ticketText, nowMs: DateTime.now().millisecondsSinceEpoch);
    try {
      await c.pairPost(target.slot, 'acc', await InviteDelivery.seal(inv.text, target.kxPublic));
    } on Object catch (err) {
      throw SyncException(SyncIssues.classify(err, networkPresent: await _networkPresent()));
    }
    inv.deliveredToPc = true;
    inv._problemChanged();
    unawaited(_log('info', 'link_delivered_to_pc'));
  }

  Future<void> _handleRequest(LinkInvite inv, Uint8List request) async {
    try {
      inv._pending = await inv.invite.handle(
        request,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      inv._set(InviteState.request);
    } on SyncException catch (e) {
      if (e.code == SyncErrorCodes.qrExpired || e.code == SyncErrorCodes.qrUsed) {
        inv._close();
        inv._set(InviteState.expired, e.code);
      }
      rethrow;
    }
  }

  void cancelInvite() {
    _invite?._close();
    _invite = null;
  }

  /// The owner saw the same 6 digits on both screens and approves.
  Future<void> approve(LinkInvite inv) async {
    final e = _engine!;
    final p = inv._pending;
    if (p == null || inv.state != InviteState.request || !identical(_invite, inv)) return;
    try {
      // Everything that can refuse comes before the device is admitted, so
      // a refused approval never leaves an admitted device behind:
      // a revoked identity never gets the current keys again (the engine's
      // admitDevice is a no-op for any known identity, revoked included),
      // the answer needs a relay client to be delivered, and accept()
      // enforces the approval deadline and single use.
      final known = (await e.roster())[p.request.deviceId];
      if (known != null && known.isRevoked) throw const SyncException(SyncErrorCodes.deviceRevoked);
      final c = await _relay(e.group!);
      if (c == null) throw const SyncException(SyncIssues.licenceNotActivated);
      final answer = await inv.invite.accept(
        p,
        e.keyring,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      await e.admitDevice(
        signPublic: p.request.signPublic,
        kxPublic: p.request.kxPublic,
        name: p.request.name,
        platform: p.request.platform,
      );
      final admitted = (await e.roster())[p.request.deviceId];
      if (admitted == null || admitted.isRevoked) throw const SyncException(SyncErrorCodes.pairingRejected);
      await e.seal();
      await _put(_kUpload, '1');
      await _relayHousekeeping(e, c);
      await c.pairPost(inv.rendezvous, 'acc', answer);
      inv._close();
      inv._set(InviteState.approved);
      _background(syncNow(quiet: true));
    } on Object catch (err) {
      inv._close();
      inv._set(InviteState.failed, SyncIssues.classify(err, networkPresent: await _networkPresent()));
    }
  }

  void reject(LinkInvite inv) {
    inv._close();
    inv._pending = null;
    inv._set(InviteState.rejected);
    if (identical(_invite, inv)) _invite = null;
  }

  // ============================================================= joining

  /// Starts joining the group shown by the PC's QR (or its pasted link
  /// text `WQS1…`). Over the shop Wi-Fi when the QR lists addresses that
  /// answer, otherwise through the relay slots (contract 6.5).
  Future<JoinAttempt> startJoin(String text) async {
    final qr = QrPayload.decode(text.trim().replaceAll(RegExp(r'\s'), ''));
    final now = DateTime.now().millisecondsSinceEpoch;
    // A photographed old QR is refused here already (contract 6.5).
    if (now ~/ 1000 > qr.expiresAtSec) throw const SyncException(SyncErrorCodes.qrExpired);
    final e = await _open();
    if (e.isMember) throw const SyncException('already_member');
    await requireLicence();
    final request = await PairingJoiner.buildRequest(
      qr,
      e.identity,
      name: await _deviceName(),
      platform: platform,
      nowMs: now,
    );
    final rv = await qr.rendezvous();
    final attempt = JoinAttempt._(qr);
    Future<Uint8List?> Function()? poll;
    if (qr.viaLan) {
      for (final c in qr.lan) {
        final hp = '${c.host}:${c.port}';
        if (parseHostPort(hp) == null) continue;
        try {
          await LanChannel.pairExchange(c.host, c.port, rv, request: request);
          await _put(_kPcCandidates, jsonEncode([for (final x in qr.lan) '${x.host}:${x.port}']));
          poll = () => LanChannel.pairExchange(c.host, c.port, rv);
          break;
        } on Object {
          continue; // next candidate, or the relay
        }
      }
    }
    if (poll == null) {
      if (!qr.viaRelay) {
        throw const SyncException(SyncErrorCodes.transport, 'pc_not_found', true);
      }
      final why = relayUnavailableReason() ?? await relayPolicyIssue(manual: true);
      if (why != null) throw SyncException(why);
      final c = await _relay(qr.group);
      if (c == null) throw const SyncException(SyncIssues.licenceNotActivated);
      await c.pairPost(rv, 'req', request);
      poll = () => c.pairGet(rv, 'acc');
    }
    attempt._set(JoinState.waiting);
    final started = DateTime.now();
    final get = poll;
    var busy = false;
    attempt._poll = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (attempt.state != JoinState.waiting || busy) return;
      if (DateTime.now().difference(started) > PairingInvite.approvalWindow) {
        attempt._poll?.cancel();
        attempt._set(JoinState.failed, SyncErrorCodes.qrExpired);
        return;
      }
      busy = true;
      try {
        final acc = await get();
        if (acc == null) return;
        attempt._poll?.cancel();
        try {
          final keys = await PairingJoiner.openAccept(qr, e.identity, acc);
          final inviterSign = asMap(Canonical.decode(acc))['i'] as Uint8List;
          attempt._keys = keys;
          attempt._inviterSign = inviterSign;
          attempt.code = await pairingCode(qr, e.identity.signPublic, inviterSign);
          attempt._set(JoinState.confirm);
        } on SyncException {
          rethrow;
        } on Object {
          // The answer arrived but could not be read: never stay waiting.
          attempt._set(JoinState.failed, SyncErrorCodes.pairingRejected);
        }
      } on SyncException catch (err) {
        attempt._poll?.cancel();
        attempt._set(JoinState.failed, err.code);
      } on Object {
        // Network hiccup: retried on the next tick.
      } finally {
        busy = false;
      }
    });
    return attempt;
  }

  /// The owner confirmed that the phone shows the same code. Data on this
  /// PC is backed up, then replaced by the group's (contract 10.2).
  Future<void> confirmJoin(JoinAttempt a) async {
    final e = _engine!;
    final keys = a._keys;
    final sign = a._inviterSign;
    if (keys == null || sign == null) return;
    // One confirmation only (a second tap while joining is ignored).
    if (a.state == JoinState.joining || a.state == JoinState.done) return;
    a._set(JoinState.joining);
    try {
      await _safetyBackup();
      await e.joinGroup(
        groupId: a.qr.group,
        keys: keys,
        inviterDevice: a.qr.inviterDevice,
        inviterSignPublic: sign,
        platform: platform,
      );
      final db = await _db();
      await db.delete('sync_dirty');
      await _put(_kEnabled, '1');
      await refresh();
      await syncNow();
      a._set(JoinState.done);
    } on SyncException catch (err) {
      a._set(JoinState.failed, err.code);
    } on Object catch (err) {
      // Not a sync error (storage, platform): never leave the owner on an
      // endless progress screen. Already linked: done, and the sync screen
      // shows what is left to do; otherwise a plain failure.
      debugPrint('[sync] join failed: ${err.runtimeType}');
      if (e.isMember) {
        await refresh();
        a._set(JoinState.done);
      } else {
        a._set(JoinState.failed, SyncErrorCodes.pairingRejected);
      }
    }
  }

  /// [mismatch]: the owner saw different numbers (own message telling
  /// them to unlink this phone on the PC if it was already admitted).
  void abandonJoin(JoinAttempt a, {bool mismatch = false}) {
    a._poll?.cancel();
    a._set(JoinState.failed, mismatch ? 'code_mismatch' : SyncErrorCodes.pairingRejected);
  }

  // ============================================================= devices

  Future<List<SyncDevice>> devices() async {
    final e = _engine;
    if (e == null || !e.isMember) return const [];
    final r = await e.roster();
    return [
      for (final d in r.devices.values)
        SyncDevice(
          id: d.id,
          name: d.name,
          platform: d.platform,
          admin: d.isAdmin,
          revoked: d.isRevoked,
          me: d.id == e.deviceId,
        ),
    ]..sort((a, b) => a.me ? -1 : (b.me ? 1 : a.name.compareTo(b.name)));
  }

  /// Unlinks another device (admin): revocation and a new group key
  /// (contract 6.7). Works offline; the relay is told when it is reachable.
  Future<void> unlink(String target) async {
    final e = _engine!;
    RelayHttpClient? c;
    try {
      c = await _relay(e.group!);
    } on SyncException {
      c = null;
    }
    if (c != null) {
      try {
        await unlinkViaRelay(e, c, target);
        await refresh();
        return;
      } on SyncException {
        // Offline or the relay refused: the revocation still stands here
        // and in the batch stream; the relay is told next time.
      }
    }
    await e.revokeDevice(target);
    await e.seal();
    final pending = (jsonDecode(await _get(_kPendingRevoke) ?? '[]') as List).cast<String>();
    if (!pending.contains(target)) pending.add(target);
    await _put(_kPendingRevoke, jsonEncode(pending));
    await refresh();
  }

  /// This phone leaves the group. Business data stays on this phone.
  Future<void> leave() async {
    final e = _engine;
    if (e == null) return;
    await _stopRunning();
    await idle();
    if (e.isMember) {
      try {
        await e.revokeDevice(e.deviceId);
        await e.seal();
        // A device that removes itself does not rotate (6.7); the relay
        // keeps a tombstone so this key is refused from now on.
        final c = await _relay(e.group!);
        if (c != null) await c.revokeDevice(e.deviceId);
      } on SyncException {
        await _log('warn', 'leave_offline');
      }
    }
    final db = await _db();
    await db.transaction((t) async {
      for (final table in const [
        'sync_state',
        'sync_dirty',
        'sync_rows',
        'sync_unique',
        'sync_ops',
        'sync_batches',
        'sync_peers',
        'sync_conflicts',
      ]) {
        await t.delete(table);
      }
    });
    final s = _secrets;
    if (s is SecureSyncSecrets) await s.forget();
    _engine = null;
    _store = null;
    _sealer = null;
    DatabaseHelper.documentSeries = null;
    await refresh();
  }

  // =========================================================== conflicts

  Future<List<Map<String, Object?>>> openConflicts() async {
    final db = await _db();
    return db.rawQuery(
      'SELECT conflict_id, tbl, row_id, kind, detail, created_at FROM sync_conflicts '
      "WHERE resolved_at IS NULL AND conflict_id NOT LIKE 'roster%' ORDER BY id DESC",
    );
  }

  /// "Keep current": the copy stays in the record, the item leaves the list.
  Future<void> keepCurrent(String conflictId) async {
    final db = await _db();
    await db.update(
      'sync_conflicts',
      {'resolved_at': DateTime.now().toUtc().toIso8601String()},
      where: 'conflict_id = ?',
      whereArgs: [conflictId],
    );
    await refresh();
  }

  /// "Re-apply the copy as a new edit": the losing revision's content is
  /// written as a local edit of the document, sealed and sent like any
  /// other edit (never auto-merged, contract 5.2).
  Future<void> reapplyCopy(String conflictId) async {
    final e = _engine!;
    final store = _store!;
    final rows = await store.db.rawQuery(
      'SELECT tbl, row_id, detail FROM sync_conflicts WHERE conflict_id = ?',
      [conflictId],
    );
    if (rows.isEmpty) return;
    final table = rows.first['tbl'] as String;
    final row = rows.first['row_id'] as String;
    final spec = waraqatakSchemaV1[table];
    final loser = asMap(Canonical.decodeString(rows.first['detail'] as String))['loser'];
    if (spec == null || spec.cls != SyncClass.ledger || loser is! Map<String, Object?>) return;
    final patch = Map<String, Object?>.of(loser);
    final fields = Map<String, Object?>.of(patch['f'] as Map<String, Object?>? ?? const {});
    final kids = <String, List<Map<String, Object?>>>{
      for (final c in (patch['c'] as Map<String, Object?>? ?? const {}).entries)
        c.key: [for (final r in c.value as List<Object?>) Map<String, Object?>.of(r as Map<String, Object?>)],
    };
    await e.locked(() => store.run((txn) async {
          await txn.materializeAggregate(spec, row, null, Aggregate(fields, kids));
          final id = await txn.codec.localOf(txn.t, table, row);
          if (id != null) {
            await txn.t.rawInsert(
              'INSERT OR REPLACE INTO sync_dirty (tbl, pk, op, sync_id, marked_at) VALUES (?, ?, ?, ?, ?)',
              [table, '$id', 'u', row, DateTime.now().toUtc().toIso8601String()],
            );
          }
        }));
    await keepCurrent(conflictId);
    await _sealer!.sealDirty();
    dataRevision.value++;
    localChange();
  }

  // ============================================================== restore

  /// Before a restore: pending marks become ops so nothing typed before
  /// the restore is lost (contract 2.6).
  Future<void> onBeforeRestore() async {
    if (!isLinked) return;
    try {
      await _sealer!.sealDirty();
    } on SyncException {
      await _log('warn', 'seal_before_restore_failed');
    }
  }

  /// After a restore committed: unsent changes are sealed under the old
  /// identity, a new replica (sync identity) is made and the next session
  /// imports the group's state (full resync).
  Future<void> onAfterRestore() async {
    final e = _engine;
    if (e == null || !e.isMember) return;
    await e.onBackupRestored();
    final db = await _db();
    // The restore rewrote every row: those marks are not changes.
    await db.delete('sync_dirty');
    await refresh();
    _background(syncNow(quiet: true));
  }

  /// Rolls back to the safety backup made before sync applied anything.
  /// This PC leaves the group first, so the group's data is not pulled
  /// back in over the restored copy.
  Future<void> rollbackToSafetyBackup() async {
    final path = await safetyBackupPath();
    if (path == null) throw const SyncException('no_safety_backup');
    final bytes = await File(path).readAsBytes();
    final key = await BackupService.getSafetyKey();
    final json = await BackupEncryptionService.decryptJson(encryptedBytes: bytes, password: key);
    await leave();
    await BackupService.restoreFromJsonMap(jsonDecode(json) as Map<String, dynamic>);
    dataRevision.value++;
  }
}
