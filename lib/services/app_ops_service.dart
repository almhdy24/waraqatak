import 'dart:async';
import 'dart:convert';

import 'package:elmahdi_cloud/elmahdi_cloud_app.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/app_constants.dart';
import '../database/database_helper.dart';
import '../models/app_notification.dart';
import '../utils/version_matcher.dart';
import 'cloud/feedback_replies.dart';
import 'app_diagnostics_service.dart';
import 'cloud/cloud_clients.dart';
import 'license_service.dart';

/// Local inbox storage used by [AppOpsService]. Production uses SQLite through
/// `DatabaseHelper`; tests inject an in-memory fake.
abstract class InboxStore {
  Future<List<AppNotification>> cached();
  Future<void> upsert(AppNotification notification);
  Future<void> delete(int serverId);
  Future<void> clearAll();
  Future<int> unreadCount();
}

class _DatabaseInboxStore implements InboxStore {
  const _DatabaseInboxStore();

  @override
  Future<List<AppNotification>> cached() =>
      DatabaseHelper.instance.getCachedNotifications();

  @override
  Future<void> upsert(AppNotification n) =>
      DatabaseHelper.instance.upsertCachedNotification(n);

  @override
  Future<void> delete(int serverId) =>
      DatabaseHelper.instance.deleteCachedNotification(serverId);

  @override
  Future<void> clearAll() =>
      DatabaseHelper.instance.deleteAllCachedNotifications(
        preserveCritical: false,
      );

  @override
  Future<int> unreadCount() =>
      DatabaseHelper.instance.getUnreadNotificationCount();
}

/// Service managing remote configuration and in-app announcements/notifications.
///
/// Backed by Elmahdi Cloud (`config` and `notices` routes), offline-first:
/// - Configuration and inbox are stored in local SQLite & SharedPreferences.
/// - Network errors, timeouts, or server unavailability NEVER block application flow.
/// - Read state is local only: the cloud has no read receipts.
class AppOpsService {
  AppOpsService._();
  static final AppOpsService instance = AppOpsService._();

  // Storage keys
  static const String _kRemoteConfig = 'ops_remote_config';
  static const String _kPendingReads = 'ops_pending_read_ids';
  static const String _kTombstones = 'ops_notification_tombstones';
  static const String _kNoticesMigrated = 'ops_cloud_notices_migrated';

  /// Flags read from the cloud config. Define them in the console under the
  /// app's config; anything else is ignored.
  static const Set<String> allowedConfigKeys = {
    'min_version',
    'maintenance',
    'maintenance_message',
    'announcements_poll_interval_hours',
    'support_whatsapp',
    'enable_diagnostics',
    // Device sync kill switches (contract 11). Missing = off.
    'sync_enabled',
    'sync_relay_enabled',
    'sync_min_protocol',
  };

  /// Bumped whenever the cached configuration changes, so sync can honour
  /// the remote kill switches without waiting for a restart.
  final ValueNotifier<int> configRevision = ValueNotifier<int>(0);

  /// Replaces the cached configuration. Tests only.
  @visibleForTesting
  void debugSetConfig(Map<String, dynamic> values) {
    _configCache = Map.of(values);
    configRevision.value++;
  }

  /// Cached copy of `status.update_required` (the server compares versions).
  static const String _kUpdateRequired = 'update_required';

  InboxStore _store = const _DatabaseInboxStore();

  /// Use [store] for the inbox cache. Tests only.
  @visibleForTesting
  set inboxStoreForTesting(InboxStore store) => _store = store;

  final ValueNotifier<int> unreadCount = ValueNotifier<int>(0);
  Map<String, dynamic> _configCache = {};
  bool _initialized = false;
  DateTime? _lastInboxSyncTime;
  DateTime? _lastConfigSyncTime;
  static const Duration requestTimeout = Duration(seconds: 10);
  static const Duration minInboxSyncInterval = Duration(minutes: 15);
  static const Duration minConfigSyncInterval = Duration(hours: 1);

  /// Initialize service, load cached config and unread counter.
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kRemoteConfig);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          _configCache = decoded;
        }
      }
    } catch (_) {}

    await refreshUnreadCount();

    // Trigger initial background sync
    unawaited(syncAll());
  }

  /// Refreshes the unread count from the local SQLite database.
  Future<void> refreshUnreadCount() async {
    try {
      final count = await _store.unreadCount();
      unreadCount.value = count;
    } catch (_) {}
  }

  // ============================================================
  // REMOTE CONFIGURATION
  // ============================================================

  /// Retrieve a string setting from the local cached configuration.
  String? getString(String key, {String? defaultValue}) {
    final val = _configCache[key];
    if (val != null) return val.toString();
    return defaultValue;
  }

  /// Retrieve an integer setting from the local cached configuration.
  int? getInt(String key, {int? defaultValue}) {
    final val = _configCache[key];
    if (val is num) return val.toInt();
    if (val is String) return int.tryParse(val) ?? defaultValue;
    return defaultValue;
  }

  /// Retrieve a boolean setting from the local cached configuration.
  bool getBool(String key, {bool defaultValue = false}) {
    final val = _configCache[key];
    if (val is bool) return val;
    if (val is String) {
      final lower = val.toLowerCase().trim();
      if (lower == 'true' || lower == '1') return true;
      if (lower == 'false' || lower == '0') return false;
    }
    if (val is num) return val != 0;
    return defaultValue;
  }

  /// Synchronize remote public settings from API backend.
  /// Set [force] to true to bypass client-side sync throttling.
  /// Whether the cached config holds [key] (a flag the server has sent at
  /// least once, as opposed to "never received").
  bool hasConfigKey(String key) => _configCache.containsKey(key);

  /// The error of the last config fetch, or null when it succeeded (sync
  /// uses it to tell "flags not received" from "switched off").
  Object? lastConfigError;

  Future<void> syncRemoteConfig({bool force = false}) async {
    if (!force && _lastConfigSyncTime != null) {
      if (DateTime.now().difference(_lastConfigSyncTime!) <
          minConfigSyncInterval) {
        return;
      }
    }
    _lastConfigSyncTime = DateTime.now();

    final app = CloudClients.app;
    if (app == null) return;
    try {
      final result = await app.config().timeout(requestTimeout);
      final filtered = <String, dynamic>{};
      for (final entry in result.values.entries) {
        if (allowedConfigKeys.contains(entry.key)) {
          filtered[entry.key] = entry.value;
        }
      }
      // The status block is computed by the server for this app version.
      filtered['maintenance'] = result.status.maintenance;
      if (result.status.maintenanceMessage.isNotEmpty) {
        filtered['maintenance_message'] = result.status.maintenanceMessage;
      }
      if (result.status.minVersion.isNotEmpty) {
        filtered['min_version'] = result.status.minVersion;
      }
      filtered[_kUpdateRequired] = result.status.updateRequired;
      final changed = jsonEncode(filtered) != jsonEncode(_configCache);
      _configCache = filtered;
      if (changed) configRevision.value++;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kRemoteConfig, jsonEncode(filtered));
      lastConfigError = null;
    } catch (e) {
      // Offline fallback: keep existing cache silently
      lastConfigError = e;
    }
  }

  // ============================================================
  // ANNOUNCEMENTS & IN-APP INBOX
  // ============================================================

  /// Returns cached notifications from the local database.
  Future<List<AppNotification>> getNotifications() async {
    try {
      final all = await DatabaseHelper.instance.getCachedNotifications();
      return all.where((n) => !n.isExpired).toList();
    } catch (_) {
      return [];
    }
  }

  /// Marks an announcement as read locally and queues the read receipt for sync.
  Future<void> markAsRead(int serverId) async {
    try {
      final now = DateTime.now();
      await DatabaseHelper.instance.markNotificationAsRead(serverId, now);
      await refreshUnreadCount();
    } catch (_) {}
  }

  /// Synchronize the in-app inbox from the cloud `notices` route.
  /// Set [force] to true to bypass client-side sync throttling (e.g. pull-to-refresh).
  ///
  /// The route returns every active notice, oldest first, 30 per call. A full
  /// listing replaces the local cache's server-owned rows, so a withdrawn
  /// notice disappears from the device.
  Future<void> syncInbox({bool force = false}) async {
    if (!force && _lastInboxSyncTime != null) {
      if (DateTime.now().difference(_lastInboxSyncTime!) <
          minInboxSyncInterval) {
        return;
      }
    }
    _lastInboxSyncTime = DateTime.now();

    final app = CloudClients.app;
    if (app == null) return;
    try {
      final notices = <CloudNotice>[];
      var after = 0;
      var complete = false;
      for (var page = 0; page < 5; page++) {
        final batch = await app.notices(after: after).timeout(requestTimeout);
        notices.addAll(batch);
        if (batch.length < noticePageSize) {
          complete = true;
          break;
        }
        after = batch.last.id;
      }

      final prefs = await SharedPreferences.getInstance();
      if (complete && !(prefs.getBool(_kNoticesMigrated) ?? false)) {
        // Cached rows from the retired server use another id space and could
        // hide new notices. Clear them once; the tombstone list goes with them.
        await _store.clearAll();
        await prefs.remove(_kTombstones);
        await prefs.remove(_kPendingReads);
        await prefs.setBool(_kNoticesMigrated, true);
      }

      final tombstones = await getTombstones();
      final cached = await _store.cached();
      final cachedIds = cached.map((n) => n.serverId).toSet();
      final now = DateTime.now();
      for (final n in notices) {
        if (tombstones.contains(n.id) || cachedIds.contains(n.id)) continue;
        await _store.upsert(noticeToNotification(n, now));
      }

      if (complete) {
        final activeIds = notices.map((n) => n.id).toSet();
        await reconcileTombstones(activeIds.toList());
        // Only ids the server owns (positive). Local rows, such as the licence
        // alerts and the replies to the user's feedback, are never withdrawn here.
        for (final id in cachedIds.difference(activeIds)) {
          if (id > 0) await _store.delete(id);
        }
      }
      await refreshUnreadCount();
    } catch (_) {
      // Offline fallback: keep existing cache
    }
    await syncFeedbackReplies();
  }

  /// Stores the support replies to the user's own feedback as inbox rows.
  /// Silent on every failure: the list keeps showing what is cached.
  Future<void> syncFeedbackReplies({
    @visibleForTesting String? installationKey,
  }) async {
    try {
      final result = await FeedbackReplies.fetch(installationKey: installationKey);
      if (result.status != FeedbackRepliesStatus.ok) return;
      final tombstones = await getTombstones();
      for (final reply in result.replies) {
        if (tombstones.contains(reply.serverId)) continue;
        await _store.upsert(reply);
      }
      await refreshUnreadCount();
    } catch (_) {}
  }

  /// Notices the route returns per call.
  static const int noticePageSize = 30;

  /// Maps a cloud notice to the local inbox row. The cloud notice has no
  /// link, audience or dismissible flag, so notices are plain announcements
  /// that can be dismissed.
  @visibleForTesting
  static AppNotification noticeToNotification(CloudNotice n, DateTime now) =>
      AppNotification(
        serverId: n.id,
        title: n.title,
        body: n.body,
        publishedAt: now,
        expiresAt: n.expires,
        syncedAt: now,
      );

  /// Synchronize remote configuration, announcements, license status, trial, and consented diagnostics.
  Future<void> syncAll({bool force = false}) async {
    await Future.wait([
      syncRemoteConfig(force: force),
      syncInbox(force: force),
      LicenseService.instance.verifyLicenseOnline(),
      LicenseService.instance.syncTrialWithServer(force: force),
      AppDiagnosticsService.instance.syncDiagnostics(force: force),
    ]);
  }

  // ── Tombstones & Deletion ──────────────────────────────────────────────────

  /// Returns the set of server IDs of deleted notifications blocked from re-insertion.
  Future<Set<int>> getTombstones() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_kTombstones) ?? [];
      return list.map(int.tryParse).whereType<int>().toSet();
    } catch (_) {
      return {};
    }
  }

  /// Adds a notification server ID to the deletion tombstone set.
  Future<void> addTombstone(int serverId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final current = (prefs.getStringList(_kTombstones) ?? []).toSet();
      current.add(serverId.toString());
      await prefs.setStringList(_kTombstones, current.toList());
    } catch (_) {}
  }

  /// Removes a notification server ID from the tombstone set (used by undo / restore).
  Future<void> removeTombstone(int serverId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final current = (prefs.getStringList(_kTombstones) ?? []).toSet();
      current.remove(serverId.toString());
      await prefs.setStringList(_kTombstones, current.toList());
    } catch (_) {}
  }

  /// Prunes tombstone entries that are no longer active on the server.
  Future<void> reconcileTombstones(List<int> activeIds) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final current = (prefs.getStringList(_kTombstones) ?? [])
          .map(int.tryParse)
          .whereType<int>()
          .toSet();
      final activeSet = activeIds.toSet();
      final retained = current.intersection(activeSet);
      await prefs.setStringList(
        _kTombstones,
        retained.map((id) => id.toString()).toList(),
      );
    } catch (_) {}
  }

  /// Deletes a single cached notification, recording a tombstone.
  Future<void> deleteNotification(int serverId) async {
    try {
      await addTombstone(serverId);
      await DatabaseHelper.instance.deleteCachedNotification(serverId);
      await refreshUnreadCount();
    } catch (_) {}
  }

  /// Restores a deleted notification (undo action).
  Future<void> restoreNotification(AppNotification notif) async {
    try {
      await removeTombstone(notif.serverId);
      await DatabaseHelper.instance.upsertCachedNotification(notif);
      await refreshUnreadCount();
    } catch (_) {}
  }

  /// Bulk deletes dismissible notifications, recording tombstones for each.
  Future<void> deleteAllNotifications(List<AppNotification> notifications) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final current = (prefs.getStringList(_kTombstones) ?? []).toSet();

      for (final n in notifications) {
        if (n.isDismissible) {
          current.add(n.serverId.toString());
        }
      }
      await prefs.setStringList(_kTombstones, current.toList());
      await DatabaseHelper.instance.deleteAllCachedNotifications(preserveCritical: true);
      await refreshUnreadCount();
    } catch (_) {}
  }

  /// Whether the running version may be used. The server answer cached from
  /// the last config sync wins; otherwise the cached `min_version` is compared
  /// locally. True when nothing is known.
  bool isVersionSupported() {
    if (_configCache[_kUpdateRequired] == true) return false;
    final minVer = _configCache['min_version'];
    if (minVer is! String || minVer.trim().isEmpty) return true;
    return VersionMatcher.matches(
      appVersion: AppConstants.appVersion,
      appBuild: AppConstants.appBuild,
      minVersion: minVer.trim(),
    );
  }
}
