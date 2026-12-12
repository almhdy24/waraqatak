import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:warqatek/localization/app_localizations.dart';

/// UX-1 Phase 0.2: English system memos are stored unchanged (SQL matches
/// some of them) and translated at display time only.
void main() {
  final ar = AppLocalizations('ar');
  final en = AppLocalizations('en');
  String strip(String s) => s.replaceAll(RegExp('[\u2068\u2069]'), '');

  test('known system memos are shown in Arabic', () {
    expect(ar.systemMemo('Opening balances'), 'الأرصدة الافتتاحية');
    expect(
      strip(ar.systemMemo('Year-end closing 2025-12-31')),
      'إقفال السنة المالية 2025-12-31',
    );
    expect(
      strip(ar.systemMemo('Fixed asset #3: Laptop')),
      'أصل ثابت رقم 3: Laptop',
    );
    expect(
      strip(ar.systemMemo('Depreciation #3 Car one 2026-05')),
      'إهلاك أصل رقم 3 Car one عن 2026-05',
    );
    expect(
      strip(ar.systemMemo('Disposal of fixed asset #7 Desk')),
      'استبعاد أصل ثابت رقم 7 Desk',
    );
    expect(
      strip(ar.systemMemo('Deposit applied to INV-0004')),
      'خصم عربون على INV-0004',
    );
    expect(
      strip(ar.systemMemo('Reversal: cancelled invoice INV-0004')),
      'عكس بسبب إلغاء فاتورة INV-0004',
    );
    expect(
      strip(ar.systemMemo('Reversal of entry JE-12 (Cancelled INV-0004)')),
      'عكس القيد JE-12 (إلغاء INV-0004)',
    );
  });

  test('user text and English locale are untouched', () {
    expect(ar.systemMemo('إيجار المحل'), 'إيجار المحل');
    expect(
      ar.systemMemo('Opening balances for shop'),
      'Opening balances for shop',
    );
    expect(en.systemMemo('Opening balances'), 'Opening balances');
    expect(
      en.systemMemo('Year-end closing 2025-12-31'),
      'Year-end closing 2025-12-31',
    );
  });

  test('old employee voucher notes are translated, only on vouchers', () {
    expect(ar.documentNotes('expense_voucher', 'salary'), 'راتب');
    expect(
      ar.documentNotes('expense_voucher', 'advance 2026-11'),
      'سلفة 2026-11',
    );
    expect(en.documentNotes('expense_voucher', 'commission'), 'Commission');
    expect(ar.documentNotes('invoice', 'salary'), 'salary');
    expect(
      ar.documentNotes('expense_voucher', 'salary for Ali'),
      'salary for Ali',
    );
  });

  // If a writer changes its English template, the display mapping above
  // would silently stop matching: keep them in step.
  test('the mapped templates still exist in the writers', () {
    String src(String p) => File(p).readAsStringSync();
    expect(
      src('lib/services/accounting/opening_balance_service.dart'),
      contains("memo: 'Opening balances'"),
    );
    expect(
      src('lib/services/accounting/year_end_service.dart'),
      contains("'Year-end closing \${"),
    );
    final fa = src('lib/services/accounting/fixed_asset_service.dart');
    expect(fa, contains(r"'Fixed asset #$id: $n'"));
    expect(fa, contains(r"'Depreciation #$id ${asset['name']} $period'"));
    expect(
      fa,
      contains(r"'Disposal of fixed asset #$assetId ${asset['name']}'"),
    );
    final db = src('lib/database/database_helper.dart');
    expect(db, contains(r"'Deposit applied to ${inv.documentNumber}'"));
    expect(db, contains(r"'Reversal: cancelled $docType $docNum'"));
    expect(
      src('lib/services/accounting/posting_service.dart'),
      contains(
        r"'Reversal of entry ${e.entryNo} (Cancelled ${doc.documentNumber})'",
      ),
    );
  });
}
