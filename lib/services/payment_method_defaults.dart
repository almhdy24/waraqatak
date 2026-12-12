import 'package:shared_preferences/shared_preferences.dart';

import '../models/payment_method.dart';
import 'access/session_manager.dart';

/// UX-1 X-01: which payment method a money screen starts with.
///
/// Order: the method last used on this screen by this user (if still
/// enabled) → the method marked default in Payment methods → the first
/// enabled method. Since S3-03 each method books to its own account, so a
/// screen that silently started on 'cash' while the shop's default is a
/// bank wallet put money in the wrong account.
///
/// Only the initial selection changes; the user can still pick any enabled
/// method, and posting is untouched.
class PaymentMethodDefaults {
  PaymentMethodDefaults._();

  static const invoice = 'invoice';
  static const purchase = 'purchase';
  static const voucher = 'voucher';
  static const recordPayment = 'record_payment';
  static const quickSale = 'quick_sale';

  /// Pure choice (tested without preferences).
  static String? pick(List<PaymentMethod> enabled, {String? lastUsed}) {
    if (lastUsed != null && enabled.any((m) => m.key == lastUsed)) {
      return lastUsed;
    }
    for (final m in enabled) {
      if (m.isDefault) return m.key;
    }
    return enabled.isEmpty ? null : enabled.first.key;
  }

  static String _prefKey(String screen) {
    final userId = SessionManager.instance.currentUser?.id ?? 0;
    return 'ux_last_payment_method.$screen.$userId';
  }

  /// Last method used on [screen] by the current user, or null. Never
  /// throws (preferences are a convenience).
  static Future<String?> lastUsed(String screen) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_prefKey(screen));
    } catch (_) {
      return null;
    }
  }

  /// [pick] with the stored last-used method of [screen].
  static Future<String?> initialFor(
    String screen,
    List<PaymentMethod> enabled,
  ) async => pick(enabled, lastUsed: await lastUsed(screen));

  /// Remembers [method] for [screen] after a successful save.
  static Future<void> remember(String screen, String? method) async {
    if (method == null || method.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKey(screen), method);
    } catch (_) {}
  }
}
