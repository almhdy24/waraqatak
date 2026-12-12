import 'package:shared_preferences/shared_preferences.dart';

import 'access/session_manager.dart';

/// UX-1: small per-user UI conveniences (remembered filters). Never
/// throws: a failure just means "nothing remembered".
class UiPrefs {
  UiPrefs._();

  static String _key(String name) {
    final userId = SessionManager.instance.currentUser?.id ?? 0;
    return 'ux_pref.$name.$userId';
  }

  static Future<String?> get(String name) async {
    try {
      return (await SharedPreferences.getInstance()).getString(_key(name));
    } catch (_) {
      return null;
    }
  }

  static Future<void> set(String name, String value) async {
    try {
      await (await SharedPreferences.getInstance()).setString(
        _key(name),
        value,
      );
    } catch (_) {}
  }
}
