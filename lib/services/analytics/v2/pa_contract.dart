/// Product analytics v2 wire contract (schema 1).
///
/// Mirrors the server registry (api-analytics `app/Config/ProductAnalytics.php`
/// and `EventContract.php`). Every value that leaves the device is checked
/// against these sets first; an event that would be rejected by the server is
/// never queued. Keep this file and the server registry in sync: a label that
/// exists only here is rejected per event by the server and silently lost.
library;

abstract final class PaContract {
  static const int schemaVersion = 1;
  static const int maxBatchEvents = 50;

  /// Server limit is 65,536 bytes; keep a margin for the envelope.
  static const int maxBatchBytes = 60000;

  static const String endpointPath = '/api/v1/analytics/v2/events';

  /// Event name -> allowed property keys ('?' suffix = optional).
  static const Map<String, List<String>> events = {
    'session_start': [],
    'session_end': ['duration_seconds'],
    'first_open': ['source?', 'medium?', 'campaign?'],
    'screen_view': [
      'screen',
      'previous_screen',
      'dwell_bucket',
      'quick_bounce',
    ],
    'onboarding_done': [],
    'first_item_created': [],
    'first_customer_created': [],
    'first_invoice_saved': [],
    'first_payment_saved': [],
    'first_report_viewed': [],
    'trial_started': [],
    'activation_succeeded': [],
    'feature_used': ['name'],
    'flow_started': ['flow', 'step', 'screen'],
    'flow_completed': ['flow', 'step', 'screen'],
    'flow_abandoned': ['flow', 'step', 'screen'],
    'search_no_result': ['screen'],
    'validation_error': ['field', 'screen'],
    'empty_state_seen': ['screen'],
    'error': ['code', 'screen?'],
    'back_and_forth': ['screen', 'previous_screen'],
  };

  static const Set<String> screens = {
    'onboarding',
    'home',
    'items',
    'item_editor',
    'customers',
    'customer_editor',
    'documents',
    'document_editor',
    'invoices',
    'invoice_editor',
    'payments',
    'payment_editor',
    'reports',
    'settings',
    'trial',
    'activation',
  };

  static const Set<String> featureNames = {
    'item_creation',
    'customer_creation',
    'document_creation',
    'invoice_creation',
    'payment_recording',
    'reports',
    'search',
    'pdf_export',
    'printing',
    'backup',
    'restore',
  };

  static const Set<String> flows = {
    'onboarding',
    'create_item',
    'create_customer',
    'create_document',
    'create_invoice',
    'save_payment',
    'view_report',
    'start_trial',
    'activate',
  };

  static const Set<String> steps = {
    'start',
    'details',
    'review',
    'save',
    'confirm',
    'done',
  };

  static const Set<String> fields = {
    'name',
    'description',
    'quantity',
    'unit',
    'price',
    'date',
    'customer',
    'item',
    'payment_method',
    'activation_code',
    'search',
  };

  static const Set<String> errorCodes = {
    'unknown',
    'network',
    'timeout',
    'storage',
    'permission',
    'invalid_input',
    'save_failed',
    'export_failed',
    'print_failed',
    'activation_failed',
  };

  static const Set<String> sources = {
    'unknown',
    'direct',
    'google_play',
    'google',
    'facebook',
    'instagram',
    'whatsapp',
    'youtube',
    'website',
    'partner',
    'referral',
  };

  static const Set<String> mediums = {
    'unknown',
    'organic',
    'paid',
    'social',
    'referral',
    'direct',
    'qr',
  };

  /// Campaign slugs configured on the server (`productanalytics.campaigns`).
  /// The client cannot read the server list, so only slugs listed here are
  /// sent; anything else becomes `unknown` (an unconfigured slug would get
  /// the whole first_open rejected).
  static const Set<String> campaigns = {'unknown'};

  /// Dwell bucket label -> lower bound in milliseconds (inclusive).
  static const List<(String, int)> dwellBuckets = [
    ('gte_300s', 300000),
    ('120_300s', 120000),
    ('60_120s', 60000),
    ('30_60s', 30000),
    ('15_30s', 15000),
    ('5_15s', 5000),
    ('2_5s', 2000),
    ('lt_2s', 0),
  ];

  static String dwellBucket(int millis) {
    for (final (label, lower) in dwellBuckets) {
      if (millis >= lower) return label;
    }
    return 'lt_2s';
  }

  static final RegExp _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    caseSensitive: false,
  );
  static final RegExp _ts = RegExp(
    r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?Z$',
  );
  static final RegExp _appVersion = RegExp(r'^\d{1,4}(?:\.\d{1,4}){1,3}$');
  static final RegExp _build = RegExp(r'^\d{1,10}$');
  static final RegExp _locale = RegExp(
    r'^[a-z]{2,3}(?:-[A-Z][a-z]{3})?(?:-[A-Z]{2}|-\d{3})?$',
  );
  static final RegExp _osVersion = RegExp(r'^\d{1,3}(?:\.\d{1,3}){0,3}$');

  static const Set<String> _envelopeKeys = {
    'event',
    'event_id',
    'ts',
    'session_id',
    'install_id',
    'app_version',
    'build',
    'locale',
    'device_class',
    'os',
    'os_version',
    'properties',
  };

  static bool isUuid(Object? v) => v is String && _uuid.hasMatch(v);
  static bool isAppVersion(Object? v) => v is String && _appVersion.hasMatch(v);
  static bool isBuild(Object? v) => v is String && _build.hasMatch(v);
  static bool isLocale(Object? v) => v is String && _locale.hasMatch(v);
  static bool isOsVersion(Object? v) => v is String && _osVersion.hasMatch(v);

  /// Same rules as the server's `EventContract::event` (minus the clock
  /// window, which the server now clamps and flags instead of rejecting).
  static bool isValidEvent(Map<String, Object?> e) {
    final name = e['event'];
    if (name is! String || !events.containsKey(name)) return false;
    if (!e.keys.every(_envelopeKeys.contains)) return false;
    if (!isUuid(e['event_id']) ||
        !isUuid(e['session_id']) ||
        !isUuid(e['install_id'])) {
      return false;
    }
    final ts = e['ts'];
    if (ts is! String || !_ts.hasMatch(ts)) return false;
    if (!isAppVersion(e['app_version']) || !isBuild(e['build'])) return false;
    if (!isLocale(e['locale'])) return false;
    if (e['device_class'] != 'phone' && e['device_class'] != 'tablet') {
      return false;
    }
    if (e['os'] != 'android' && e['os'] != 'ios') return false;
    if (!isOsVersion(e['os_version'])) return false;
    final props = e['properties'] ?? const <String, Object?>{};
    if (props is! Map) return false;
    return isValidProperties(name, props.cast<String, Object?>());
  }

  static bool isValidProperties(String event, Map<String, Object?> props) {
    final spec = events[event];
    if (spec == null) return false;
    final allowed = {for (final k in spec) k.replaceAll('?', '')};
    if (!props.keys.every(allowed.contains)) return false;
    for (final key in spec) {
      final name = key.replaceAll('?', '');
      if (!props.containsKey(name)) {
        if (key.endsWith('?')) continue;
        return false;
      }
      final v = props[name];
      final ok = switch (name) {
        'duration_seconds' => v is int && v >= 0 && v <= 86400,
        'dwell_bucket' => v is String && dwellBuckets.any((b) => b.$1 == v),
        'quick_bounce' => v is bool && v == (props['dwell_bucket'] == 'lt_2s'),
        'previous_screen' =>
          (v == null && event == 'screen_view') || screens.contains(v),
        'screen' => screens.contains(v),
        'name' => featureNames.contains(v),
        'flow' => flows.contains(v),
        'step' => steps.contains(v),
        'field' => fields.contains(v),
        'code' => errorCodes.contains(v),
        'source' => sources.contains(v),
        'medium' => mediums.contains(v),
        'campaign' => campaigns.contains(v),
        _ => false,
      };
      if (!ok) return false;
    }
    return true;
  }
}
