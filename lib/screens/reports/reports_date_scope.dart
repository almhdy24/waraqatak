import 'package:flutter/material.dart';
import '../../models/date_range_filter.dart';
import '../../services/ui_prefs.dart';

/// Holds the active session date range filter shared across reports.
class ReportsDateNotifier extends ChangeNotifier {
  /// The app-wide range; only this one is remembered (UX-1 RP-03).
  static final ReportsDateNotifier instance = ReportsDateNotifier(null, true);

  /// Whether [update] saves the range for the current user.
  final bool persist;

  DateRangeFilter _range;

  ReportsDateNotifier([DateRangeFilter? initialRange, this.persist = false])
    : _range = initialRange ?? DateRangeFilter.thisMonth();

  DateRangeFilter get range => _range;

  void update(DateRangeFilter newRange) {
    if (_range != newRange) {
      _range = newRange;
      notifyListeners();
      if (persist) _save(newRange);
    }
  }

  // UX-1 RP-03: the last range is remembered per user. A preset is stored
  // by name and recomputed from today («this month» stays this month); a
  // custom range keeps its dates.
  static const _pref = 'reports_range';

  static String encode(DateRangeFilter r) => r.preset == DateRangePreset.custom
      ? 'custom|${r.from.toIso8601String()}|${r.to.toIso8601String()}'
      : r.preset.name;

  static DateRangeFilter? decode(String? v) {
    if (v == null || v.isEmpty) return null;
    final parts = v.split('|');
    if (parts.first == 'custom' && parts.length == 3) {
      final from = DateTime.tryParse(parts[1]);
      final to = DateTime.tryParse(parts[2]);
      return from == null || to == null
          ? null
          : DateRangeFilter.custom(from, to);
    }
    return switch (parts.first) {
      'today' => DateRangeFilter.today(),
      'yesterday' => DateRangeFilter.yesterday(),
      'thisWeek' => DateRangeFilter.thisWeek(),
      'thisMonth' => DateRangeFilter.thisMonth(),
      'lastMonth' => DateRangeFilter.lastMonth(),
      'previousMonth' => DateRangeFilter.previousMonth(),
      'thisYear' => DateRangeFilter.thisYear(),
      'last7Days' => DateRangeFilter.last7Days(),
      _ => null,
    };
  }

  void _save(DateRangeFilter r) => UiPrefs.set(_pref, encode(r));

  /// Loads the remembered range (call when Reports opens).
  Future<void> restore() async {
    final saved = decode(await UiPrefs.get(_pref));
    if (saved != null && saved != _range) {
      _range = saved;
      notifyListeners();
    }
  }

  void reset() {
    update(DateRangeFilter.thisMonth());
  }
}

/// An InheritedNotifier providing [ReportsDateNotifier] to child widgets.
class ReportsDateScope extends InheritedNotifier<ReportsDateNotifier> {
  const ReportsDateScope({
    super.key,
    required ReportsDateNotifier notifier,
    required super.child,
  }) : super(notifier: notifier);

  static ReportsDateNotifier? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<ReportsDateScope>()
        ?.notifier;
  }

  static DateRangeFilter of(BuildContext context) {
    return maybeOf(context)?.range ?? ReportsDateNotifier.instance.range;
  }

  static void update(BuildContext context, DateRangeFilter range) {
    final notifier = maybeOf(context) ?? ReportsDateNotifier.instance;
    notifier.update(range);
  }
}
