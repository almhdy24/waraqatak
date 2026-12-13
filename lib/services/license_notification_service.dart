import 'dart:ui' as ui;

import '../database/database_helper.dart';
import '../models/app_notification.dart';

/// Manages system and licensing in-app notifications in SQLite.
///
/// Features:
/// - Deterministic negative IDs to prevent collision with remote announcements.
/// - Clear bilingual messages (Arabic primary with English contextual hints).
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

  bool get _isArabic {
    final locale = ui.PlatformDispatcher.instance.locale;
    return locale.languageCode.toLowerCase() == 'ar';
  }

  /// Post or update trial started notification.
  Future<void> onTrialStarted({required int daysRemaining}) async {
    final isAr = _isArabic;
    final title = isAr
        ? 'بدأت الفترة التجريبية المجانية'
        : 'Free Trial Started';
    final body = isAr
        ? 'مرحباً بك في ورقتك. يمكنك استخدام جميع ميزات Pro خلال الفترة التجريبية. الأيام المتبقية: $daysRemaining.'
        : 'Welcome to Waraqatak. You can use all Pro features during the free trial. Days left: $daysRemaining.';

    await _upsert(
      serverId: idTrialActive,
      title: title,
      body: body,
      category: 'announcement',
      actionUrl: 'app://license',
    );
  }

  /// Post or update trial expiring notification.
  Future<void> onTrialExpiring({required int daysRemaining}) async {
    final isAr = _isArabic;
    final title = isAr
        ? 'الفترة التجريبية توشك على الانتهاء'
        : 'Free Trial Ending Soon';
    final body = isAr
        ? 'الأيام المتبقية في الفترة التجريبية المجانية: $daysRemaining. أدخل مفتاح التفعيل لمواصلة استخدام ميزات Pro.'
        : 'Days left in your free trial: $daysRemaining. Enter an activation key to keep using Pro features.';

    await _upsert(
      serverId: idTrialExpiring,
      title: title,
      body: body,
      category: 'critical',
      actionUrl: 'app://license',
    );
  }

  /// Post trial expired notification and clean up active trial messages.
  Future<void> onTrialExpired() async {
    await _delete(idTrialActive);
    await _delete(idTrialExpiring);

    final isAr = _isArabic;
    final title = isAr
        ? 'انتهت الفترة التجريبية المجانية'
        : 'Free Trial Expired';
    final body = isAr
        ? 'انتهت الفترة التجريبية المجانية. مستنداتك وفواتيرك السابقة محفوظة ومتاحة. أدخل مفتاح التفعيل لمواصلة استخدام ميزات Pro.'
        : 'Your free trial has ended. Your invoices and documents are safe and available. Enter an activation key to keep using Pro features.';

    await _upsert(
      serverId: idTrialExpired,
      title: title,
      body: body,
      category: 'critical',
      actionUrl: 'app://license',
    );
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

    final isAr = _isArabic;
    final isPerpetual = expiresAt == null;
    final expStr = expiresAt?.toLocal().toString().split(' ').first;

    final title = isAr
        ? 'تم التفعيل بنجاح'
        : 'Activated Successfully';
    final body = isAr
        ? (isPerpetual
            ? 'تم تفعيل ورقتك على هذا الجهاز (تفعيل دائم). جميع ميزات Pro متاحة الآن.'
            : 'تم تفعيل ورقتك على هذا الجهاز حتى $expStr.')
        : (isPerpetual
            ? 'Waraqatak is activated on this device (perpetual). All Pro features are available.'
            : 'Waraqatak is activated on this device until $expStr.');

    await _upsert(
      serverId: idLicenseActive,
      title: title,
      body: body,
      category: 'announcement',
      actionUrl: 'app://license',
    );
  }

  /// Post license expiring soon notification.
  Future<void> onLicenseExpiring({required int daysRemaining}) async {
    final isAr = _isArabic;
    final title = isAr
        ? 'التفعيل يوشك على الانتهاء'
        : 'Activation Ending Soon';
    final body = isAr
        ? 'الأيام المتبقية على انتهاء التفعيل: $daysRemaining. أدخل مفتاح تفعيل جديد لمواصلة استخدام ميزات Pro.'
        : 'Days left before your activation ends: $daysRemaining. Enter a new activation key to keep using Pro features.';

    await _upsert(
      serverId: idLicenseExpiring,
      title: title,
      body: body,
      category: 'critical',
      actionUrl: 'app://license',
    );
  }

  /// Post license expired notification.
  Future<void> onLicenseExpired() async {
    final isAr = _isArabic;
    final title = isAr
        ? 'انتهى التفعيل'
        : 'Activation Expired';
    final body = isAr
        ? 'انتهى تفعيل ورقتك على هذا الجهاز. يمكنك عرض مستنداتك وطباعتها في أي وقت، ولإعادة تفعيل ميزات Pro أدخل مفتاح تفعيل جديد.'
        : 'Waraqatak activation on this device has ended. You can still view and print your documents; enter a new activation key to unlock Pro features again.';

    await _upsert(
      serverId: idLicenseExpired,
      title: title,
      body: body,
      category: 'critical',
      actionUrl: 'app://license',
    );
  }

  /// Post license revoked notification and remove stale active success messages.
  Future<void> onLicenseRevoked({String? reason}) async {
    // Crucial security requirement: Never show stale success after revocation
    await _delete(idLicenseActive);
    await _delete(idLicenseExpiring);

    final isAr = _isArabic;
    final title = isAr
        ? 'أُلغي التفعيل على هذا الجهاز'
        : 'Activation Revoked on This Device';
    final body = isAr
        ? 'ألغى خادم التفعيل ترخيص هذا الجهاز، أو نُقل المفتاح إلى جهاز آخر. افتح شاشة التفعيل للتحقق أو لإدخال مفتاح جديد.'
        : 'The server revoked this device license, or the key was moved to another device. Open the activation screen to check or enter a new key.';

    await _upsert(
      serverId: idLicenseRevoked,
      title: title,
      body: body,
      category: 'critical',
      actionUrl: 'app://license',
    );
  }

  /// Server verification connectivity notice (distinguishes temporary connectivity from revocation).
  Future<void> onServerVerificationUnavailable() async {
    final isAr = _isArabic;
    final title = isAr
        ? 'تعذّر التحقق من التفعيل الآن'
        : 'Could Not Verify Activation Now';
    final body = isAr
        ? 'تعذّر الاتصال بخادم التفعيل مؤقتاً. التطبيق يستمر في العمل بشكل طبيعي.'
        : 'Could not reach the activation server for now. The app keeps working normally.';

    await _upsert(
      serverId: idServerNotice,
      title: title,
      body: body,
      category: 'tips',
      actionUrl: 'app://license',
    );
  }

  Future<void> _upsert({
    required int serverId,
    required String title,
    required String body,
    required String category,
    required String actionUrl,
  }) async {
    try {
      final notif = AppNotification(
        serverId: serverId,
        title: title,
        body: body,
        category: category,
        actionUrl: actionUrl,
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
