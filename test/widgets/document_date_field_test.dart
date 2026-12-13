import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/widgets/document_date_field.dart';

/// UX-1 I-02: invoice / purchase date on create.
void main() {
  test('timestampFor: today -> now; another day -> that day, same time', () {
    final now = DateTime(2026, 12, 12, 14, 30, 5);
    expect(
      DocumentDateField.timestampFor(DateTime(2026, 12, 12), now: now),
      now,
    );
    expect(
      DocumentDateField.timestampFor(DateTime(2026, 12, 11), now: now),
      DateTime(2026, 12, 11, 14, 30, 5),
    );
  });

  testWidgets('«أمس» selects yesterday', (tester) async {
    var day = DateTime.now();
    await tester.pumpWidget(
      LanguageProvider(
        langCode: 'ar',
        onChangeLanguage: (_) async {},
        child: MaterialApp(
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => DocumentDateField(
                date: day,
                onChanged: (d) => setState(() => day = d),
              ),
            ),
          ),
        ),
      ),
    );
    bool sel(String l) =>
        tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, l)).selected;
    expect(sel('اليوم'), isTrue);
    await tester.tap(find.text('أمس'));
    await tester.pump();
    final n = DateTime.now();
    expect(day, DateTime(n.year, n.month, n.day - 1));
    expect(sel('أمس'), isTrue);
    expect(sel('اليوم'), isFalse);
  });
}
