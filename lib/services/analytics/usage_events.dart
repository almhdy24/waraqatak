/// The only event names the app can send to Elmahdi Cloud.
///
/// The cloud events route takes names only (`a-z`, digits, `_`, 2 to 40
/// characters, 25 per call) and refuses a whole batch when an app uses more than
/// **40 distinct names a day**. The list below is therefore fixed, has no
/// dynamic part and is capped by a test at 40. Nothing here carries an id, free
/// text, an amount or a customer or product name.
abstract final class UsageEvents {
  /// Sent when the app goes to the background for good (a session ends).
  static const String sessionEnd = 'session_end';

  /// Shell tabs that get their own `screen_<key>` name.
  static const Set<String> screens = {
    'home',
    'invoices',
    'customers',
    'products',
    'settings',
  };

  /// One-time funnel milestones, sent at most once per install.
  static const Set<String> milestones = {
    'ms_onboarding_done',
    'ms_first_item',
    'ms_first_customer',
    'ms_first_invoice',
    'ms_first_payment',
    'ms_first_report',
  };

  /// Names of the app events (see `AnalyticsEvent` and `AnalyticsService.wireName`).
  static const Set<String> app = {
    'first_open',
    'app_opened',
    'document_created_invoice',
    'document_created_purchase',
    'document_created_quotation',
    'document_created_receipt',
    'document_created_expense',
    'document_created_custom',
    'document_cancelled',
    'payment_recorded',
    'product_saved',
    'contact_saved',
    'stocktake_finalized',
    'report_opened',
    'pdf_shared',
    'csv_exported',
    'csv_imported',
    'backup_created',
    'backup_restored',
    'paywall_viewed',
    'activation_started',
    'activation_result_ok',
    'activation_result_failed',
    'trial_started',
    'multi_user_enabled',
    'migration_result',
    'error_caught',
  };

  static final Set<String> all = {
    ...app,
    sessionEnd,
    ...milestones,
    for (final s in screens) 'screen_$s',
  };

  /// The daily limit of distinct names per app on the cloud side.
  static const int cloudDailyLimit = 40;

  static bool isAllowed(String name) => all.contains(name);
}
