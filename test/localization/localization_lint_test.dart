import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> arabic;

  setUpAll(() {
    // The main file and every `part` file it declares (Stage 3/4 strings
    // live in parts).
    const dir = 'lib/localization';
    final main = File('$dir/app_localizations.dart').readAsStringSync();
    final parts = [
      for (final m in RegExp(
        r"^part '([^']+)';",
        multiLine: true,
      ).allMatches(main))
        File('$dir/${m.group(1)}').readAsStringSync(),
    ];
    expect(parts, isNotEmpty);
    final src = [main, ...parts].join('\n');
    final re = RegExp(
      r'''_t\(\s*(?:'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)")''',
    );
    arabic = [
      for (final m in re.allMatches(src)) (m.group(1) ?? m.group(2) ?? ''),
    ];
  });

  test('finds the translations', () {
    expect(arabic.length, greaterThan(1000));
  });

  test('password is always called كلمة المرور', () {
    expect(arabic.where((s) => s.contains('كلمة سر')), isEmpty);
  });

  test('no stiff confirmation phrasing', () {
    expect(
      arabic.where((s) => s.contains('هل أنت متأكد') || s.contains('بالتأكيد')),
      isEmpty,
    );
  });

  test('tanween is written after the alif', () {
    expect(arabic.where((s) => s.contains('\u064B\u0627')), isEmpty);
  });

  test('digits are ASCII', () {
    final digits = RegExp('[\u0660-\u0669\u06F0-\u06F9]');
    expect(arabic.where(digits.hasMatch), isEmpty);
  });

  test('uses the ellipsis character, not three dots', () {
    expect(arabic.where((s) => s.contains('...')), isEmpty);
  });

  test('no stray Latin words in Arabic texts', () {
    const allowed = {
      'PDF',
      'CSV',
      'SKU',
      'Google',
      'Drive',
      'Play',
      'Cloud',
      'Tajawal',
      'SIL',
      'Open',
      'Font',
      'License',
      'XXXX',
      'Pro',
      'PIN',
      'EUR',
      'USD',
      'PNG',
      'JPG',
      'Waraqatak',
      'By',
      'Elmahdi',
      'Dev',
    };
    final bad = <String>[];
    for (final s in arabic) {
      final cleaned = s.replaceAll(
        RegExp(r'\$\{[^}]*\}|\$\{.*$|\$\w+|\\n|\\u[0-9a-fA-F]{4}'),
        '',
      );
      for (final m in RegExp(r'[A-Za-z]{2,}').allMatches(cleaned)) {
        if (!allowed.contains(m.group(0))) bad.add('${m.group(0)} in: $s');
      }
    }
    expect(bad, isEmpty);
  });

  // L10N-AR glossary (docs/GLOSSARY_AR.md): one term per concept.
  test('glossary: avoided Arabic terms do not come back', () {
    const avoided = {
      'صنف': 'منتج / بند',
      'أصناف': 'منتجات',
      'زبون': 'عميل',
      'سند قبض': 'إيصال دفع',
      'سندات قبض': 'إيصالات دفع',
      'سند صرف': 'سند مصروف',
      'مديونية': 'المستحق على العميل',
      'ميجابايت': 'ميغابايت',
      'وثائق': 'مستندات',
      'حاول مجدداً': 'حاول مرة أخرى',
      'يرجى': 'imperative verb',
      'يُرجى': 'imperative verb',
    };
    final bad = <String>[];
    for (final s in arabic) {
      for (final term in avoided.keys) {
        if (s.contains(term)) bad.add('$term -> ${avoided[term]} in: $s');
      }
    }
    expect(bad, isEmpty);
  });

  test('glossary: cancelled is written ملغى, not ملغي', () {
    expect(
      arabic.where((s) => RegExp(r'(^|\s)ملغي($|\s)').hasMatch(s)),
      isEmpty,
    );
  });

  test('glossary: Arabic texts quote with « », not straight quotes', () {
    expect(arabic.where((s) => s.contains('"') || s.contains(r"\'")), isEmpty);
  });

  test('glossary: no bare count before a singular noun', () {
    // «5 فاتورة» is wrong Arabic for 3..10; use _plural or «النص: 5».
    final re = RegExp(
      r'\$\{?_?\w*(\(\w+\))?\}? (فاتورة|منتج|عميل|وردية|قسط|شيك|سند|بند|حساب|مستند|سعر|صورة|حركة|يوم)(\s|$|[.،])',
    );
    // `_plural(other:)` forms (100+) correctly keep the singular noun.
    const pluralOtherForms = {r'$n بند', r'~$days يوم'};
    expect(
      arabic.where((s) => re.hasMatch(s) && !pluralOtherForms.contains(s)),
      isEmpty,
    );
  });
}
