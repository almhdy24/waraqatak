import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// UX-1 X-05: money fields on the accounting screens use AmountField
/// (Arabic digits, live grouping), not a plain numeric TextField.
void main() {
  test('accounting screens have no plain decimal TextField', () {
    const files = [
      'cheques_screen',
      'budgets_screen',
      'employees_screen',
      'opening_balances_screen',
      'manual_journal_screen',
      'fixed_assets_screen',
      'bank_reconciliation_screen',
    ];
    for (final f in files) {
      final src = File('lib/screens/$f.dart').readAsStringSync();
      expect(
        src.contains('numberWithOptions(decimal: true') ||
            RegExp(r'numberWithOptions\(\s*decimal: true').hasMatch(src),
        isFalse,
        reason: f,
      );
      expect(src, contains('AmountField('), reason: f);
    }
  });
}
