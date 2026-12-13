import 'package:shared_preferences/shared_preferences.dart';

import 'access/access_seeder.dart';
import 'access/session_manager.dart';

/// UX-1 X-07: show textbook accounting terms («ميزان المراجعة») or plain
/// ones («مراجعة الأرصدة»). Per user on this device. When never set, an
/// accountant sees the terms and everyone else the plain wording. Display
/// only: reports, numbers and PDF/exports are unchanged.
class AccountingTermsPref {
  AccountingTermsPref._();

  static String _key() =>
      'ux_show_accounting_terms.${SessionManager.instance.currentUser?.id ?? 0}';

  static bool get _defaultValue =>
      SessionManager.instance.currentUser?.roleId ==
      AccessSeeder.roleTemplateAccountant;

  static Future<bool> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_key()) ?? _defaultValue;
    } catch (_) {
      return _defaultValue;
    }
  }

  static Future<void> save(bool show) async {
    try {
      await (await SharedPreferences.getInstance()).setBool(_key(), show);
    } catch (_) {
      // A failed save only means the choice is not remembered.
    }
  }
}
