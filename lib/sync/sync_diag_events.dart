import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Start-up events for the redacted diagnostics report (migration copy
/// skipped for low space, migration took N ms, migration failed with code
/// X). Kept in SharedPreferences because they happen before the database
/// (and its `sync_log`) is open. Redacted by construction: a code from a
/// fixed alphabet and optional whole numbers, never text from user data.
abstract final class DiagEvents {
  static const String key = 'sync_diag_events';
  static const int max = 50;
  static final RegExp _code = RegExp(r'^[a-z0-9_]{1,40}$');

  /// The only number fields an event may carry.
  static const Set<String> numberKeys = {'ms', 'db_mib', 'free_mib'};

  /// Codes outside `[a-z0-9_]{1,40}` become `other`.
  static String safeCode(String code) => _code.hasMatch(code) ? code : 'other';

  static Future<void> record(String code, {Map<String, int> numbers = const {}}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = _read(prefs);
      list.add({
        'at': DateTime.now().toUtc().toIso8601String(),
        'code': safeCode(code),
        for (final e in numbers.entries)
          if (numberKeys.contains(e.key)) e.key: e.value,
      });
      while (list.length > max) {
        list.removeAt(0);
      }
      await prefs.setString(key, jsonEncode(list));
    } on Object {
      // Diagnostics never break start-up.
    }
  }

  static Future<List<Map<String, Object?>>> all() async {
    try {
      return _read(await SharedPreferences.getInstance());
    } on Object {
      return [];
    }
  }

  static List<Map<String, Object?>> _read(SharedPreferences prefs) {
    final raw = prefs.getString(key);
    if (raw == null) return [];
    try {
      return [
        for (final e in jsonDecode(raw) as List)
          if (e is Map) e.cast<String, Object?>(),
      ];
    } on FormatException {
      return [];
    }
  }
}
