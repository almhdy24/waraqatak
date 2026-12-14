import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:almhdy_analytics/almhdy_analytics.dart' hide SessionManager;
import '../../core/analytics/analytics_config.dart';
import '../../core/constants/app_constants.dart';
import '../access/session_manager.dart';
import '../app_diagnostics_service.dart';
import '../license_service.dart';
import 'error_sanitizer.dart';
import 'v2/product_analytics.dart';

/// Strictly allowlisted analytics events for Waraqatak.
enum AnalyticsEvent {
  appOpened('app_opened'),
  screenViewed('screen_viewed'),
  documentCreated('document_created'),
  documentCancelled('document_cancelled'),
  paymentRecorded('payment_recorded'),
  productSaved('product_saved'),
  contactSaved('contact_saved'),
  stocktakeFinalized('stocktake_finalized'),
  reportOpened('report_opened'),
  pdfShared('pdf_shared'),
  csvExported('csv_exported'),
  csvImported('csv_imported'),
  backupCreated('backup_created'),
  backupRestored('backup_restored'),
  paywallViewed('paywall_viewed'),
  activationStarted('activation_started'),
  activationResult('activation_result'),
  trialStarted('trial_started'),
  featureUsed('feature_used'),
  multiUserEnabled('multi_user_enabled'),
  migrationResult('migration_result'),
  errorCaught('error_caught'),
  errorReport('error_report');

  final String eventName;
  const AnalyticsEvent(this.eventName);
}

/// Abstract sink interface enabling decoupled testing and SDK isolation.
abstract class AnalyticsSink {
  Future<void> initialize({
    required String projectKey,
    String? appVersion,
    String? platform,
    String? platformVersion,
    String? deviceModel,
    String? country,
    String? region,
    String? storagePath,
    int? maxQueueSize,
    bool debug = false,
    bool autoFirstOpen = false,
  });

  void track(String event, {Map<String, dynamic>? properties});

  Future<void> optOut();

  Future<void> optIn();

  void dispose();
}

/// Default real sink wrapping AlmHdyAnalytics.
class AlmHdyAnalyticsSink implements AnalyticsSink {
  @override
  Future<void> initialize({
    required String projectKey,
    String? appVersion,
    String? platform,
    String? platformVersion,
    String? deviceModel,
    String? country,
    String? region,
    String? storagePath,
    int? maxQueueSize,
    bool debug = false,
    bool autoFirstOpen = false,
  }) async {
    await AlmHdyAnalytics.instance.initialize(
      projectKey: projectKey,
      appVersion: appVersion,
      platform: platform,
      platformVersion: platformVersion,
      deviceModel: deviceModel,
      country: country,
      region: region,
      storagePath: storagePath,
      maxQueueSize: maxQueueSize,
      debug: debug,
      autoFirstOpen: autoFirstOpen,
      // Legacy endpoint keeps main's (SDK 1.2.0) wire format exactly.
      envelopeExtras: false,
    );
  }

  @override
  void track(String event, {Map<String, dynamic>? properties}) {
    AlmHdyAnalytics.instance.track(event, properties: properties);
  }

  @override
  Future<void> optOut() async {
    await AlmHdyAnalytics.instance.optOut();
  }

  @override
  Future<void> optIn() async {
    await AlmHdyAnalytics.instance.optIn();
  }

  @override
  void dispose() {
    AlmHdyAnalytics.instance.dispose();
  }
}

/// Core Analytics Service providing allowlist validation, consent persistence,
/// offline safety, and fire-and-forget execution.
class AnalyticsService {
  static final AnalyticsService instance = AnalyticsService._internal();

  AnalyticsService._internal();

  static const String kDiagnosticsConsentKey = 'diagnosticsConsent';
  static const String _kLegacyConsentKey = 'analytics_enabled';
  static const String _kLegacyErrorReportingKey = 'error_reporting_enabled';
  static const String _kLegacyDiagnosticConsentKey =
      'ops_diagnostic_consent_granted';
  static const String _kFirstRunNoticeShownKey =
      'analytics_first_run_notice_shown';
  static const String _kPendingMigrationFromKey = 'analytics_pending_mig_from';
  static const String _kPendingMigrationToKey = 'analytics_pending_mig_to';
  static const String _kPendingMigrationOkKey = 'analytics_pending_mig_ok';

  AnalyticsSink _sink = AlmHdyAnalyticsSink();
  bool _isDiagnosticsConsentGranted = false;
  bool _isInitialized = false;
  String? _testProjectKey;
  String? _deviceModel;
  String? _country;
  String? _region;
  String? _platformVersion;

  bool get isDiagnosticsConsentGranted => _isDiagnosticsConsentGranted;
  bool get isUsageEnabled => _isDiagnosticsConsentGranted;
  bool get isErrorReportingEnabled => _isDiagnosticsConsentGranted;

  /// Backward-compatible alias for [isDiagnosticsConsentGranted].
  bool get isEnabled => _isDiagnosticsConsentGranted;
  bool get isInitialized => _isInitialized;

  /// Resolved hardware device model.
  String? get deviceModel => _deviceModel;

  /// Resolved geographic country code (e.g. SA, EG, SD).
  String? get country => _country;

  /// Resolved geographic region or subdivision.
  String? get region => _region;

  /// Resolved platform OS version.
  String? get platformVersion => _platformVersion;

  /// Creates an authenticated reporting client for querying the centralized AlmHdy Analytics & Reports API.
  AlmHdyReportsClient createReportsClient({
    String baseUrl = 'https://api.almhdy24.com',
    String? token,
    int projectId = 1,
  }) {
    return AlmHdyReportsClient(
      baseUrl: baseUrl,
      token: token,
      defaultProjectId: projectId,
    );
  }

  // --- Allowed property values sets ---
  static const Set<String> _allowedLanguages = {'ar', 'en'};
  static const Set<String> _allowedThemes = {'light', 'dark', 'system'};
  static const Set<String> _allowedDocTypes = {
    'invoice',
    'purchase',
    'quotation',
    'receipt',
    'expense',
    'custom',
  };
  static const Set<String> _allowedItemBuckets = {'1', '2-5', '6-20', '21+'};
  static const Set<String> _allowedPaymentMethods = {
    'cash',
    'bank',
    'mobile',
    'other',
  };
  static const Set<String> _allowedContactKinds = {'customer', 'supplier'};
  static const Set<String> _allowedReports = {
    'sales',
    'products',
    'inventory',
    'advanced_inventory',
    'purchases',
    'accounting',
    'statement',
    'tax',
    'payments',
  };
  static const Set<String> _allowedPdfKinds = {
    'document',
    'report',
    'statement',
  };
  static const Set<String> _allowedCsvKinds = {'products', 'other'};
  static const Set<String> _allowedBackupDests = {
    'local',
    'drive',
    'user_chosen',
  };
  static const Set<String> _allowedPaywallFeatures = {
    'multi_user',
    'cloud_backup',
    'advanced_reports',
    'bulk_pricing',
    'general',
  };
  static const Set<String> _allowedFeatureNames = {
    'multi_user',
    'cloud_backup',
    'advanced_reports',
    'bulk_pricing',
    'pdf_share',
    'csv_export',
    'stocktake',
    'general',
  };
  static const Set<String> _allowedActivationReasons = {
    'success',
    'network_error',
    'invalid_key',
    'expired',
    'device_limit',
    'revoked',
    'unknown',
  };
  static const Set<String> _allowedUserBuckets = {'1', '2-3', '4-10', '11+'};
  static const Set<String> _allowedErrorAreas = {
    'backup',
    'restore',
    'activation',
    'export',
    'sync',
    'migration',
  };
  static const Set<String> _allowedErrorKind = {
    'network',
    'io',
    'format',
    'crypto',
    'timeout',
    'state',
    'unknown',
  };
  static const Set<String> _allowedScreens = {
    'home',
    'invoices',
    'products',
    'customers',
    'suppliers',
    'reports',
    'settings',
    'sales_report',
    'product_report',
    'inventory_report',
    'advanced_inventory',
    'purchases_report',
    'accounting',
    'statement',
    'roles',
    'users',
    'audit_trail',
    'license',
    'backup',
    'database_diagnostic',
  };

  static const Set<String> _forbiddenKeys = {
    'amount',
    'price',
    'cost',
    'total',
    'quantity',
    'qty',
    'product_name',
    'barcode',
    'category',
    'customer_name',
    'supplier_name',
    'name',
    'phone',
    'mobile',
    'doc_number',
    'invoice_number',
    'path',
    'file',
    'message',
    'stack',
    'stack_trace',
    'license',
    'license_key',
    'key',
    'user',
    'username',
    'password',
    'user_id',
    'actor',
    'details',
  };

  /// Discretizes item counts into safe privacy-preserving buckets.
  static String itemCountBucket(int count) {
    if (count <= 1) return '1';
    if (count <= 5) return '2-5';
    if (count <= 20) return '6-20';
    return '21+';
  }

  /// Discretizes user counts into safe privacy-preserving buckets.
  static String userCountBucket(int count) {
    if (count <= 1) return '1';
    if (count <= 3) return '2-3';
    if (count <= 10) return '4-10';
    return '11+';
  }

  /// Sets custom sink for unit/integration testing.
  @visibleForTesting
  void setSinkForTesting(AnalyticsSink sink) {
    _sink = sink;
  }

  /// Sets mock project key for testing.
  @visibleForTesting
  void setProjectKeyForTesting(String? key) {
    _testProjectKey = key;
  }

  static const int maxErrorsPerSession = 20;
  int _sessionErrorCount = 0;
  final Set<String> _seenErrorSignatures = <String>{};

  /// Resets internal state for unit tests.
  @visibleForTesting
  void resetForTesting() {
    _isDiagnosticsConsentGranted = false;
    _isInitialized = false;
    _testProjectKey = null;
    _sessionErrorCount = 0;
    _seenErrorSignatures.clear();
    _deviceModel = null;
    _country = null;
    _region = null;
    _platformVersion = null;
    AnalyticsConfig.reset();
    _sink = AlmHdyAnalyticsSink();
  }

  /// Migrates legacy consent settings (analytics_enabled, error_reporting_enabled,
  /// ops_diagnostic_consent_granted) to the unified `diagnosticsConsent` flag.
  /// The new flag is true ONLY if BOTH old flags were true.
  /// Legacy keys are removed after migration.
  static Future<void> migrateConsentIfNeeded(SharedPreferences prefs) async {
    if (prefs.containsKey(kDiagnosticsConsentKey)) {
      // Already migrated: cleanup any leftover legacy keys
      await prefs.remove(_kLegacyConsentKey);
      await prefs.remove(_kLegacyErrorReportingKey);
      await prefs.remove(_kLegacyDiagnosticConsentKey);
      return;
    }

    final hasLegacyUsage = prefs.containsKey(_kLegacyConsentKey);
    final hasLegacyError = prefs.containsKey(_kLegacyErrorReportingKey);
    final hasLegacyDiag = prefs.containsKey(_kLegacyDiagnosticConsentKey);

    if (hasLegacyUsage || hasLegacyError || hasLegacyDiag) {
      final legacyUsageVal = prefs.getBool(_kLegacyConsentKey);
      final legacyErrorVal = prefs.getBool(_kLegacyErrorReportingKey);
      final legacyDiagVal = prefs.getBool(_kLegacyDiagnosticConsentKey);

      final bool isUsageTrue = legacyUsageVal == true;
      final bool isErrorTrue =
          legacyErrorVal == true ||
          (legacyErrorVal == null && legacyDiagVal == true);

      final bool newConsent = isUsageTrue && isErrorTrue;
      await prefs.setBool(kDiagnosticsConsentKey, newConsent);

      await prefs.remove(_kLegacyConsentKey);
      await prefs.remove(_kLegacyErrorReportingKey);
      await prefs.remove(_kLegacyDiagnosticConsentKey);
    }
  }

  /// Initializes analytics in a safe, unawaited, non-blocking manner.
  Future<void> initialize({
    String? storagePath,
    int? maxQueueSize,
    bool forceEnable = false,
    String? deviceModel,
    String? country,
    String? region,
    String? platformVersion,
  }) async {
    try {
      // 1. Load persisted consent and perform legacy migration
      final prefs = await SharedPreferences.getInstance();
      await migrateConsentIfNeeded(prefs);

      _isDiagnosticsConsentGranted =
          forceEnable || (prefs.getBool(kDiagnosticsConsentKey) ?? false);

      if (!_isDiagnosticsConsentGranted) {
        _isInitialized = false;
        await _sink.optOut();
        await ProductAnalytics.instance.disable();
        return;
      }

      // Product analytics v2 has its own ingest key; independent of the
      // legacy key below but behind the same consent.
      unawaited(ProductAnalytics.instance.enable());

      // 2. Read project key from AnalyticsConfig (or testing override)
      final key = _testProjectKey ?? AnalyticsConfig.projectKey;

      // If empty, analytics is disabled (no network, no tracking)
      if (key.isEmpty) {
        _isInitialized = false;
        return;
      }

      // 3. Resolve technical device metadata
      _deviceModel = deviceModel;
      if (_deviceModel == null) {
        try {
          _deviceModel = await LicenseService.instance.getDeviceModel();
        } catch (_) {}
      }

      // Geographic country and region are only recorded if explicitly provided
      // from a verified location source. Locale format (locale.countryCode) is
      // not a physical device location and must never be presented as verified geo.
      // When null, the server authoritatively resolves network GeoIP / CF headers.
      _country = country;
      _region = region;
      _platformVersion = platformVersion;
      if (_platformVersion == null) {
        try {
          _platformVersion = Platform.operatingSystemVersion;
        } catch (_) {}
      }

      // 4. Initialize sink (SDK auto-resolves mobile storagePath if null)
      await _sink.initialize(
        projectKey: key,
        appVersion: AppConstants.appVersion,
        platform: Platform.operatingSystem,
        platformVersion: _platformVersion,
        deviceModel: _deviceModel,
        country: _country,
        region: _region,
        storagePath: storagePath,
        maxQueueSize: maxQueueSize ?? AnalyticsConfig.defaultMaxQueueSize,
        debug: kDebugMode,
        // Legacy stream never sends first_open: it would carry the raw Play
        // install referrer and fire once for every existing install on update.
        // Product analytics v2 owns first_open (mapped labels only).
        autoFirstOpen: false,
      );

      _isInitialized = true;
      await _sink.optIn();

      // 5. Check and dispatch pending migration event if any exists
      await _dispatchPendingMigrationIfAny(prefs);
    } catch (_) {
      // Silent error boundary: failure must never impact app startup
      _isInitialized = false;
    }
  }

  /// Sets user consent for both usage statistics and error reports.
  Future<void> setConsent(bool enabled) async {
    try {
      _isDiagnosticsConsentGranted = enabled;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(kDiagnosticsConsentKey, enabled);

      if (!enabled) {
        await prefs.remove(_kPendingMigrationFromKey);
        await prefs.remove(_kPendingMigrationToKey);
        await prefs.remove(_kPendingMigrationOkKey);
        await _sink.optOut();
        await ProductAnalytics.instance.disable();
      } else {
        if (!_isInitialized) {
          await initialize();
        } else {
          await _sink.optIn();
          // Legacy stayed initialized through the opt-out; v2 was stopped,
          // so restart it now instead of on the next app start.
          unawaited(ProductAnalytics.instance.enable());
        }
      }
      await AppDiagnosticsService.instance.onConsentChanged(enabled);
    } catch (_) {
      // Silent error boundary
    }
  }

  /// Backward-compatible alias for [setConsent].
  Future<void> setUsageEnabled(bool enabled) => setConsent(enabled);

  /// Backward-compatible alias for [setConsent].
  Future<void> setErrorReportingEnabled(bool enabled) => setConsent(enabled);

  /// Backward-compatible alias for [setConsent].
  Future<void> setEnabled(bool enabled) => setConsent(enabled);

  /// Checks if the one-time first-run privacy notice was already shown.
  Future<bool> isFirstRunNoticeShown() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_kFirstRunNoticeShownKey) ?? false;
    } catch (_) {
      return true;
    }
  }

  /// Persists that the one-time first-run privacy notice has been shown.
  Future<void> markFirstRunNoticeShown() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kFirstRunNoticeShownKey, true);
    } catch (_) {}
  }

  /// Records database migration result to SharedPreferences for dispatch on next init.
  /// (Called from startup without touching database or in-flight transactions).
  static Future<void> recordMigrationResult({
    required int fromVersion,
    required int toVersion,
    required bool ok,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kPendingMigrationFromKey, fromVersion);
      await prefs.setInt(_kPendingMigrationToKey, toVersion);
      await prefs.setBool(_kPendingMigrationOkKey, ok);
    } catch (_) {}
  }

  Future<void> _dispatchPendingMigrationIfAny(SharedPreferences prefs) async {
    try {
      if (!prefs.containsKey(_kPendingMigrationFromKey)) return;

      final from = prefs.getInt(_kPendingMigrationFromKey);
      final to = prefs.getInt(_kPendingMigrationToKey);
      final ok = prefs.getBool(_kPendingMigrationOkKey) ?? true;

      await prefs.remove(_kPendingMigrationFromKey);
      await prefs.remove(_kPendingMigrationToKey);
      await prefs.remove(_kPendingMigrationOkKey);

      if (from != null && to != null) {
        track(AnalyticsEvent.migrationResult, {
          'from_version': from,
          'to_version': to,
          'ok': ok,
        });
      }
    } catch (_) {}
  }

  /// Tracks an allowlisted event with strict validation.
  /// Fire-and-forget; never awaited by callers.
  void track(AnalyticsEvent event, [Map<String, dynamic>? properties]) {
    // v2 follows the legacy multi-user rule: nothing while the session is locked.
    if (_isDiagnosticsConsentGranted && !SessionManager.instance.isLocked) {
      PaLegacyBridge.forward(event.eventName, properties);
    }
    if (!_isDiagnosticsConsentGranted || !_isInitialized) return;

    // Drop all events if multi-user session is currently locked
    if (SessionManager.instance.isLocked) return;

    try {
      final sanitized = _validateAndSanitize(event, properties);
      _sink.track(event.eventName, properties: sanitized);
    } catch (e) {
      if (kDebugMode) {
        // Re-throw in debug/tests to catch invalid event construction early
        rethrow;
      }
      // Silently swallowed in production
    }
  }

  /// Records an observed application error/crash with deep sanitization.
  /// Deduplicates repeated errors, caps session reports at 20, and never throws.
  void recordError(dynamic error, [StackTrace? stackTrace, String? context]) {
    if (_isDiagnosticsConsentGranted && !SessionManager.instance.isLocked) {
      ProductAnalytics.instance.error('unknown');
    }
    if (!_isDiagnosticsConsentGranted || !_isInitialized) return;

    // Drop all error reports if multi-user session is currently locked
    if (SessionManager.instance.isLocked) return;

    // Cap error events per session to avoid battery/bandwidth drain
    if (_sessionErrorCount >= maxErrorsPerSession) return;

    try {
      final exType = ErrorSanitizer.sanitizeExceptionType(
        error.runtimeType.toString(),
      );
      final msg = ErrorSanitizer.sanitizeMessage(error.toString());
      final stack = ErrorSanitizer.sanitizeStackTrace(stackTrace?.toString());

      // Deduplicate identical repeated errors in the same session
      final firstFrame = _extractFirstFrame(stack);
      final signature = '$exType::$msg::$firstFrame';
      if (_seenErrorSignatures.contains(signature)) {
        return;
      }
      _seenErrorSignatures.add(signature);
      _sessionErrorCount++;

      final props = <String, dynamic>{
        'error_type': exType,
        'sanitized_message': msg,
        'app_version': AppConstants.appVersion,
        'platform': Platform.operatingSystem,
        'os_version': ErrorSanitizer.sanitizeOsVersion(
          Platform.operatingSystemVersion,
        ),
        'sanitized_stack': stack,
      };

      if (_deviceModel != null && _deviceModel!.isNotEmpty) {
        props['device_model'] = _deviceModel;
      }

      if (context != null && context.isNotEmpty) {
        props['context'] = ErrorSanitizer.sanitizeExceptionType(context);
      }

      _sink.track(AnalyticsEvent.errorReport.eventName, properties: props);
    } catch (_) {
      // Error reporter must never throw or disrupt application execution
    }
  }

  static String _extractFirstFrame(String stack) {
    if (stack.isEmpty) return '';
    final lines = stack.split('\n');
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.startsWith('#0') || trimmed.startsWith('#1')) {
        return trimmed;
      }
    }
    return lines.first;
  }

  Map<String, dynamic>? _validateAndSanitize(
    AnalyticsEvent event,
    Map<String, dynamic>? props,
  ) {
    if (props == null || props.isEmpty) {
      if (_hasRequiredProperties(event)) {
        throw ArgumentError('Event ${event.eventName} requires properties.');
      }
      return null;
    }

    final sanitized = <String, dynamic>{};

    for (final entry in props.entries) {
      final key = entry.key.trim().toLowerCase();
      final val = entry.value;

      if (_forbiddenKeys.contains(key)) {
        throw ArgumentError(
          'Forbidden property key "$key" in ${event.eventName}.',
        );
      }

      _validateKeyAndValue(event, key, val);
      sanitized[key] = val;
    }

    return sanitized;
  }

  bool _hasRequiredProperties(AnalyticsEvent event) {
    switch (event) {
      case AnalyticsEvent.appOpened:
      case AnalyticsEvent.screenViewed:
      case AnalyticsEvent.documentCreated:
      case AnalyticsEvent.documentCancelled:
      case AnalyticsEvent.paymentRecorded:
      case AnalyticsEvent.productSaved:
      case AnalyticsEvent.contactSaved:
      case AnalyticsEvent.reportOpened:
      case AnalyticsEvent.pdfShared:
      case AnalyticsEvent.csvExported:
      case AnalyticsEvent.csvImported:
      case AnalyticsEvent.backupCreated:
      case AnalyticsEvent.backupRestored:
      case AnalyticsEvent.paywallViewed:
      case AnalyticsEvent.featureUsed:
      case AnalyticsEvent.activationResult:
      case AnalyticsEvent.multiUserEnabled:
      case AnalyticsEvent.migrationResult:
      case AnalyticsEvent.errorCaught:
      case AnalyticsEvent.errorReport:
        return true;
      case AnalyticsEvent.stocktakeFinalized:
      case AnalyticsEvent.activationStarted:
      case AnalyticsEvent.trialStarted:
        return false;
    }
  }

  void _validateKeyAndValue(AnalyticsEvent event, String key, dynamic val) {
    switch (event) {
      case AnalyticsEvent.appOpened:
        if (key == 'language' && _allowedLanguages.contains(val)) return;
        if (key == 'theme' && _allowedThemes.contains(val)) return;
        if (key == 'multi_user' && val is bool) return;
        break;

      case AnalyticsEvent.screenViewed:
        if (key == 'screen' && _allowedScreens.contains(val)) return;
        break;

      case AnalyticsEvent.documentCreated:
        if (key == 'type' && _allowedDocTypes.contains(val)) return;
        if (key == 'has_payment' && val is bool) return;
        if (key == 'item_count_bucket' && _allowedItemBuckets.contains(val)) {
          return;
        }
        break;

      case AnalyticsEvent.documentCancelled:
        if (key == 'type' && _allowedDocTypes.contains(val)) return;
        break;

      case AnalyticsEvent.paymentRecorded:
        if (key == 'method_category' && _allowedPaymentMethods.contains(val)) {
          return;
        }
        break;

      case AnalyticsEvent.productSaved:
        if (key == 'is_new' && val is bool) return;
        break;

      case AnalyticsEvent.contactSaved:
        if (key == 'kind' && _allowedContactKinds.contains(val)) return;
        if (key == 'is_new' && val is bool) return;
        break;

      case AnalyticsEvent.stocktakeFinalized:
        throw ArgumentError('stocktake_finalized accepts no properties.');

      case AnalyticsEvent.reportOpened:
        if (key == 'report' && _allowedReports.contains(val)) return;
        break;

      case AnalyticsEvent.pdfShared:
        if (key == 'kind' && _allowedPdfKinds.contains(val)) return;
        break;

      case AnalyticsEvent.csvExported:
        if (key == 'kind' && _allowedCsvKinds.contains(val)) return;
        break;

      case AnalyticsEvent.csvImported:
        if (key == 'kind' && _allowedCsvKinds.contains(val)) return;
        if (key == 'ok' && val is bool) return;
        break;

      case AnalyticsEvent.backupCreated:
        if (key == 'destination' && _allowedBackupDests.contains(val)) return;
        if (key == 'encrypted' && val is bool) return;
        break;

      case AnalyticsEvent.backupRestored:
        if (key == 'ok' && val is bool) return;
        break;

      case AnalyticsEvent.paywallViewed:
        if (key == 'feature' && _allowedPaywallFeatures.contains(val)) return;
        break;

      case AnalyticsEvent.featureUsed:
        // Feature NAMES only (allowlisted) — never amounts, customers or products.
        if (key == 'feature' && _allowedFeatureNames.contains(val)) return;
        break;

      case AnalyticsEvent.trialStarted:
        throw ArgumentError('trial_started accepts no properties.');

      case AnalyticsEvent.activationStarted:
        throw ArgumentError('activation_started accepts no properties.');

      case AnalyticsEvent.activationResult:
        if (key == 'ok' && val is bool) return;
        if (key == 'reason' && _allowedActivationReasons.contains(val)) return;
        break;

      case AnalyticsEvent.multiUserEnabled:
        if (key == 'user_count_bucket' && _allowedUserBuckets.contains(val)) {
          return;
        }
        break;

      case AnalyticsEvent.migrationResult:
        if (key == 'from_version' && val is int) return;
        if (key == 'to_version' && val is int) return;
        if (key == 'ok' && val is bool) return;
        break;

      case AnalyticsEvent.errorCaught:
        if (key == 'area' && _allowedErrorAreas.contains(val)) return;
        if (key == 'kind' && _allowedErrorKind.contains(val)) return;
        break;

      case AnalyticsEvent.errorReport:
        if (key == 'error_type' && val is String) return;
        if (key == 'sanitized_message' && val is String) return;
        if (key == 'sanitized_stack' && val is String) return;
        if (key == 'platform' && val is String) return;
        if (key == 'os_version' && val is String) return;
        if (key == 'app_version' && val is String) return;
        if (key == 'device_model' && val is String) return;
        if (key == 'context' && val is String) return;
        break;
    }

    throw ArgumentError(
      'Invalid property "$key: $val" for event "${event.eventName}".',
    );
  }
}
