import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'analytics_service.dart';
import 'usage_events.dart';

/// Funnel milestones, sent at most once per install.
enum UsageMilestone {
  onboardingDone('ms_onboarding_done'),
  firstItem('ms_first_item'),
  firstCustomer('ms_first_customer'),
  firstInvoice('ms_first_invoice'),
  firstPayment('ms_first_payment'),
  firstReport('ms_first_report');

  final String wire;
  const UsageMilestone(this.wire);
}

/// Funnel milestones and session end, sent as plain event names through
/// [AnalyticsService] (and so through the Cloud SDK sink).
///
/// Consent is the only gate and it lives in [AnalyticsService]: with consent
/// off nothing is queued or sent, and [disable] forgets the milestones. There
/// are no timers here and no background work: the queue is flushed when the app
/// goes to the background.
class UsageAnalytics with WidgetsBindingObserver {
  UsageAnalytics._();
  static final UsageAnalytics instance = UsageAnalytics._();

  static const String kMilestones = 'usage_milestones';

  /// Background time after which coming back counts as a new session.
  static const Duration sessionGrace = Duration(minutes: 5);

  bool _enabled = false;
  bool _observing = false;
  DateTime? _pausedAt;
  Set<String> _sent = {};
  DateTime Function() _now = DateTime.now;

  bool get isEnabled => _enabled;

  /// Starts when the user has given consent. Idempotent.
  void enable() {
    if (_enabled) return;
    _enabled = true;
    _observe(true);
    unawaited(_load());
  }

  /// Consent withdrawn: stops and forgets the milestones.
  Future<void> disable() async {
    _enabled = false;
    _observe(false);
    _pausedAt = null;
    _sent = {};
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(kMilestones);
    } catch (_) {}
  }

  void _observe(bool on) {
    try {
      final binding = WidgetsBinding.instance;
      if (on && !_observing) {
        binding.addObserver(this);
        _observing = true;
      } else if (!on && _observing) {
        binding.removeObserver(this);
        _observing = false;
      }
    } catch (_) {
      // No widgets binding (plain unit test): lifecycle events are not observed.
      _observing = false;
    }
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _sent = {..._sent, ...(prefs.getStringList(kMilestones) ?? const [])};
    } catch (_) {}
  }

  /// Sends [m] once. Marked as sent only when the service accepted the name.
  void milestone(UsageMilestone m) {
    if (!_enabled || _sent.contains(m.wire)) return;
    if (!AnalyticsService.instance.trackUsage(m.wire)) return;
    _sent.add(m.wire);
    unawaited(_save());
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(kMilestones, _sent.toList());
    } catch (_) {}
  }

  /// Maps an app event (name and its allow-listed properties) to a milestone.
  /// Only the event name and the document type are read.
  void onEvent(String event, Map<String, dynamic>? props) {
    switch (event) {
      case 'product_saved':
        milestone(UsageMilestone.firstItem);
      case 'contact_saved':
        milestone(UsageMilestone.firstCustomer);
      case 'document_created':
        if (props?['type'] == 'invoice') {
          milestone(UsageMilestone.firstInvoice);
          if (props?['has_payment'] == true) {
            milestone(UsageMilestone.firstPayment);
          }
        }
      case 'payment_recorded':
        milestone(UsageMilestone.firstPayment);
      case 'report_opened':
        milestone(UsageMilestone.firstReport);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_enabled) return;
    try {
      if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.detached) {
        _pausedAt = _now();
        AnalyticsService.instance.trackUsage(UsageEvents.sessionEnd);
        unawaited(AnalyticsService.instance.flushNow());
      } else if (state == AppLifecycleState.resumed) {
        final at = _pausedAt;
        _pausedAt = null;
        if (at != null && _now().difference(at) > sessionGrace) {
          AnalyticsService.instance.trackUsage('app_opened');
        }
      }
    } catch (_) {}
  }

  @visibleForTesting
  void setClockForTesting(DateTime Function() now) => _now = now;

  @visibleForTesting
  Set<String> get sentMilestones => Set.unmodifiable(_sent);

  @visibleForTesting
  Future<void> resetForTesting() async {
    await disable();
    _now = DateTime.now;
  }
}
