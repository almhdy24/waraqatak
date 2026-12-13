import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:warqatek/models/date_range_filter.dart';
import 'package:warqatek/screens/reports/reports_date_scope.dart';

/// UX-1 RP-03: the report period survives an app restart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('presets are stored by name, custom ranges by date', () {
    final week = DateRangeFilter.last7Days();
    expect(ReportsDateNotifier.encode(week), 'last7Days');
    expect(ReportsDateNotifier.decode('last7Days'), week);
    final custom = DateRangeFilter.custom(
      DateTime(2026, 1, 5),
      DateTime(2026, 2, 7),
    );
    expect(
      ReportsDateNotifier.decode(ReportsDateNotifier.encode(custom)),
      custom,
    );
    expect(ReportsDateNotifier.decode('garbage'), isNull);
    expect(ReportsDateNotifier.decode(null), isNull);
  });

  test('update is remembered and restored by a new notifier', () async {
    SharedPreferences.setMockInitialValues({});
    final a = ReportsDateNotifier(null, true);
    a.update(DateRangeFilter.thisYear());
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final b = ReportsDateNotifier();
    expect(b.range, DateRangeFilter.thisMonth());
    await b.restore();
    expect(b.range, DateRangeFilter.thisYear());
  });
}
