import 'package:intl/intl.dart';

import 'date_format_utils.dart';
import 'number_input.dart';

class FormatUtils {
  static final NumberFormat _qtyFormat = NumberFormat('#,##0.####', 'en_US');

  /// Formats a [DateTime] into standard user-facing date 'dd/MM/yyyy' in Western digits.
  static String formatDate(DateTime? date, {String fallback = '—'}) {
    return AppDateUtils.formatDateDayMonthYear(date, fallback: fallback);
  }

  /// Formats a [DateTime] into standard user-facing datetime 'dd/MM/yyyy HH:mm' in Western digits.
  static String formatDateTime(DateTime? dateTime, {String fallback = '—'}) {
    return AppDateUtils.formatDateTimeDayMonthYear(
      dateTime,
      fallback: fallback,
    );
  }

  /// Formats a [DateTime] into standard timestamp with seconds 'dd/MM/yyyy HH:mm:ss' in Western digits.
  static String formatTimestamp(DateTime? dateTime, {String fallback = '—'}) {
    return AppDateUtils.formatTimestampDayMonthYear(
      dateTime,
      fallback: fallback,
    );
  }

  /// Formats a stock or movement quantity with up to 4 decimal places,
  /// omitting redundant trailing zeros.
  /// Preserves integer display (e.g. 2 -> "2").
  /// Preserves fractional values (e.g. 1.5 -> "1.5", 0.25 -> "0.25", 0.125 -> "0.125").
  /// Appends [unit] if provided and non-empty.
  static String formatQuantity(num? quantity, {String? unit}) {
    if (quantity == null) return '0';
    final q = quantity.toDouble();
    if (q.abs() < 1e-9) {
      const zeroStr = '0';
      return (unit != null && unit.trim().isNotEmpty)
          ? '$zeroStr ${unit.trim()}'
          : zeroStr;
    }
    final formatted = _qtyFormat.format(q);
    if (unit != null && unit.trim().isNotEmpty) {
      return '$formatted ${unit.trim()}';
    }
    return formatted;
  }

  /// Parses user-typed numbers. Accepts Arabic digits. ',' '،' are thousands separators; '.' and '٫' are decimal separators. Returns null if empty or invalid.
  static double? parseQuantity(String? text) {
    return NumberInput.parse(text);
  }

  /// Money with thousands separators and exactly [decimals] fraction digits
  /// (Western digits, same convention as [formatQuantity]). Non-finite -> '0'.
  static String formatMoney(num? amount, {int decimals = 2}) {
    final v = amount?.toDouble() ?? 0.0;
    if (!v.isFinite) return decimals > 0 ? '0.${'0' * decimals}' : '0';
    final pattern = decimals > 0 ? '#,##0.${'0' * decimals}' : '#,##0';
    return NumberFormat(pattern, 'en_US').format(v);
  }

  /// Plain decimal (ratio/velocity), no grouping.
  static String formatDecimal(num? value, {int decimals = 2}) {
    final v = value?.toDouble() ?? 0.0;
    if (!v.isFinite) return decimals > 0 ? '0.${'0' * decimals}' : '0';
    return NumberFormat(
      decimals > 0 ? '0.${'0' * decimals}' : '0',
      'en_US',
    ).format(v);
  }

  /// Percentage such as "12.5%"; [signed] prefixes '+' for positive values.
  static String formatPercent(
    num? value, {
    int decimals = 1,
    bool signed = false,
  }) {
    final v = value?.toDouble() ?? 0.0;
    final body = formatDecimal(v, decimals: decimals);
    return '${signed && v >= 0 ? '+' : ''}$body%';
  }

  /// Formats a tax rate cleanly, preserving decimal precision without showing
  /// trailing zeros (e.g. 15.0 -> "15%", 15.5 -> "15.5%", 5.25 -> "5.25%").
  static String formatTaxRate(double rate) {
    if (rate % 1 == 0) {
      return '${rate.toStringAsFixed(0)}%';
    }
    return '${NumberFormat('#,##0.##', 'en_US').format(rate)}%';
  }

  /// Sanitizes a file name component (without extension) for cross-platform file saving.
  static String safeFileName(String s, {int maxLen = 80}) =>
      formatUtilsSafeFileName(s, maxLen: maxLen);
}

/// Sanitizes a file name component (without extension) for cross-platform file saving.
String safeFileName(String s, {int maxLen = 80}) {
  var out = s
      .replaceAll(RegExp(r'[\\/:*?"<>|\u0000-\u001F]+'), '_')
      .replaceAll(RegExp(r'\s+'), '_')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^[_.]+|[_.]+$'), '');
  if (out.isEmpty) out = 'document';
  return out.length > maxLen ? out.substring(0, maxLen) : out;
}

// Alias for static member access
String formatUtilsSafeFileName(String s, {int maxLen = 80}) =>
    safeFileName(s, maxLen: maxLen);
