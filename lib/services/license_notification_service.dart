import '../database/database_helper.dart';
import '../models/app_notification.dart';

/// Manages system and licensing in-app notifications in SQLite.
///
/// Features:
/// - Deterministic negative IDs to prevent collision with remote announcements.
/// - Language-free rows: the screen words them from the id (InboxPresenter).
/// - Deduplication and read/unread persistence across app launches.
/// - Cleanup of stale success messages when a license is revoked.
/// - Direct deep-link navigation (`app://license`).
/// - Zero secret leakage (never exposes key strings or tokens).
class LicenseNotificationService {
  LicenseNotificationService._();
  static final LicenseNotificationService instance =
      LicenseNotificationService._();

  static const int idTrialActive = -101;
  static const int idTrialExpiring = -102;
  static const int idTrialExpired = -103;
  static const int idLicenseActive = -104;
  static const int idLicenseExpiring = -105;
  static const int idLicenseExpired = -106;
  static const int idLicenseRevoked = -107;
  static const int idServerNotice = -108;

  /// Post or update trial started notification.
  Future<void> onTrialStarted({required int daysRemaining}) => _upsert(
    serverId: idTrialActive,
    param: 'days=$daysRemaining',
  );

  /// Post or update trial expiring notification.
  Future<void> onTrialExpiring({required int daysRemaining}) => _upsert(
    serverId: idTrialExpiring,
    param: 'days=$daysRemaining',
  );

  /// Post trial expired notification and clean up active trial messages.
  Future<void> onTrialExpired() async {
    await _delete(idTrialActive);
    await _delete(idTrialExpiring);
    await _upsert(serverId: idTrialExpired);
  }

  /// Post license activated successfully and clean up revocation / expired notices.
  Future<void> onLicenseActivated({
    DateTime? expiresAt,
    String? licenseType,
  }) async {
    await _delete(idTrialActive);
    await _delete(idTrialExpiring);
    await _delete(idTrialExpired);
    await _delete(idLicenseRevoked);
    await _delete(idLicenseExpired);

    final expiry = expiresAt?.toLocal().toString().split(' ').first;
    await _upsert(
      serverId: idLicenseActive,
      param: expiry == null ? null : 'exp=$expiry',
    );
  }

  /// Post license expiring soon notification.
  Future<void> onLicenseExpiring({required int daysRemaining}) => _upsert(
    serverId: idLicenseExpiring,
    param: 'days=$daysRemaining',
  );

  /// Post license expired notification.
  Future<void> onLicenseExpired() => _upsert(serverId: idLicenseExpired);

  /// Post license revoked notification and remove stale active success messages.
  Future<void> onLicenseRevoked({String? reason}) async {
    // Crucial security requirement: Never show stale success after revocation
    await _delete(idLicenseActive);
    await _delete(idLicenseExpiring);
    await _upsert(serverId: idLicenseRevoked);
  }

  /// Server verification connectivity notice (distinguishes temporary connectivity from revocation).
  Future<void> onServerVerificationUnavailable() =>
      _upsert(serverId: idServerNotice);

  /// Stores the alert without any text. The title and body are worded by the
  /// notifications screen in the app language from [serverId] and [param]
  /// (see `InboxPresenter`), so a phone set to English never stores English.
  Future<void> _upsert({required int serverId, String? param}) async {
    try {
      final notif = AppNotification(
        serverId: serverId,
        title: '',
        body: '',
        actionUrl: 'app://license',
        targetAudience: param == null
            ? AppNotification.licenseAlertPrefix
            : '${AppNotification.licenseAlertPrefix}$param',
        publishedAt: DateTime.now(),
        syncedAt: DateTime.now(),
      );
      await DatabaseHelper.instance.upsertCachedNotification(notif);
    } catch (_) {}
  }

  Future<void> _delete(int serverId) async {
    try {
      final db = await DatabaseHelper.instance.database;
      await db.delete(
        'cached_notifications',
        where: 'server_id = ?',
        whereArgs: [serverId],
      );
    } catch (_) {}
  }
}
