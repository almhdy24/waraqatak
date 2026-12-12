import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:warqatek/widgets/app_metric_card.dart';

/// UX-1 X-02: money on KPI cards is never cut with an ellipsis.
void main() {
  Future<void> pumpPair(WidgetTester tester, String value, double scale) {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    return tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(360, 640),
            textScaler: TextScaler.linear(scale),
          ),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    for (var i = 0; i < 2; i++) ...[
                      if (i > 0) const SizedBox(width: 16),
                      Expanded(
                        child: AppMetricCard(
                          title: 'Sales',
                          value: value,
                          icon: Icons.trending_up,
                          compact: true,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void expectWhole(WidgetTester tester, String value) {
    expect(tester.takeException(), isNull);
    for (final e in find.text(value).evaluate()) {
      final p = e.renderObject! as RenderParagraph;
      expect(p.didExceedMaxLines, isFalse, reason: 'value cut: $value');
      expect(p.text.toPlainText(), value);
    }
    expect(find.text(value), findsNWidgets(2));
  }

  for (final scale in [1.0, 1.3, 1.6]) {
    testWidgets('12,345,678 ج.س is whole at 360 dp, scale $scale', (
      tester,
    ) async {
      await pumpPair(tester, '12,345,678 ج.س', scale);
      expectWhole(tester, '12,345,678 ج.س');
    });
  }

  testWidgets('a single long number is scaled, not split', (tester) async {
    await pumpPair(tester, '123,456,789,012', 1.6);
    expectWhole(tester, '123,456,789,012');
    expect(find.byType(FittedBox), findsWidgets);
  });

  testWidgets('a short value stays a plain one-line text', (tester) async {
    await pumpPair(tester, '500 ج.س', 1.0);
    expectWhole(tester, '500 ج.س');
    expect(
      find.descendant(
        of: find.byType(AppFittedValue),
        matching: find.byType(FittedBox),
      ),
      findsNothing,
    );
  });
}
