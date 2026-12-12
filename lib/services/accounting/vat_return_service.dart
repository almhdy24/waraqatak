import '../../database/database_helper.dart';
import '../../localization/app_localizations.dart';
import '../../models/currency.dart';
import '../../utils/format_utils.dart';
import '../../utils/money_utils.dart';
import '../access/access_guard.dart';
import '../access/permission_registry.dart';
import 'ledger.dart';
import 'ledger_service.dart';

/// S3-10: VAT return of a period, in minor units of the book currency.
class VatReturn {
  final DateTime from;
  final DateTime to;
  final String currencyCode;
  final int decimalDigits;

  /// VAT charged on sales (2120 from invoices, net of their cancellations).
  final int outputTaxMinor;

  /// VAT paid on purchases (1150 from purchases, net of cancellations).
  final int inputTaxMinor;

  /// VAT given back on credit notes (reduces output tax).
  final int salesReturnTaxMinor;

  /// VAT given back on debit notes (reduces input tax).
  final int purchaseReturnTaxMinor;

  /// Other postings to 2120/1150 (manual entries, repairs...): payable
  /// effect (+ increases the amount due).
  final int otherAdjustmentsMinor;

  /// `returns_in_reports_enabled`: returns netted into the payable.
  final bool returnsNetted;

  const VatReturn({
    required this.from,
    required this.to,
    required this.currencyCode,
    required this.decimalDigits,
    required this.outputTaxMinor,
    required this.inputTaxMinor,
    required this.salesReturnTaxMinor,
    required this.purchaseReturnTaxMinor,
    required this.otherAdjustmentsMinor,
    required this.returnsNetted,
  });

  int get returnAdjustmentsMinor =>
      -salesReturnTaxMinor + purchaseReturnTaxMinor;

  /// Net VAT payable (negative = refundable) as reported.
  int get netPayableMinor =>
      outputTaxMinor -
      inputTaxMinor +
      otherAdjustmentsMinor +
      (returnsNetted ? returnAdjustmentsMinor : 0);

  /// Movement of (2120 credit balance - 1150 debit balance) in the books,
  /// returns always included. Equals [netPayableMinor] when returns are
  /// netted.
  int get bookNetChangeMinor =>
      outputTaxMinor -
      inputTaxMinor +
      otherAdjustmentsMinor +
      returnAdjustmentsMinor;
}

/// S3-10: VAT return view built from the reports' book (journal or derived
/// ledger, same as the other accounting reports) on accounts 2120 (output)
/// and 1150 (input). Classified by entry source; returns are shown as
/// adjustments and netted into the payable only when
/// `returns_in_reports_enabled` is ON (as the VAT report does).
class VatReturnService {
  VatReturnService._();

  static bool _inDays(DateTime d, DateTime from, DateTime to) {
    final start = DateTime(from.year, from.month, from.day);
    final end = DateTime(to.year, to.month, to.day + 1);
    return !d.isBefore(start) && d.isBefore(end);
  }

  /// Pure computation (tested).
  static VatReturn compute(
    List<JournalEntry> entries, {
    required DateTime from,
    required DateTime to,
    required String currencyCode,
    required bool returnsNetted,
  }) {
    final digits = Currency.decimalDigitsForCode(currencyCode);
    int m(double v) => MoneyUtils.toMinorUnits(v, digits);
    var output = 0, input = 0, sr = 0, pr = 0, other = 0;
    for (final e in entries) {
      if (!_inDays(e.date, from, to)) continue;
      for (final l in e.lines) {
        final isOut = l.account == Accounts.vatOutput;
        final isIn = l.account == Accounts.vatInput;
        if (!isOut && !isIn) continue;
        final out = isOut ? m(l.credit) - m(l.debit) : 0;
        final inp = isIn ? m(l.debit) - m(l.credit) : 0;
        switch (e.source) {
          case EntrySource.invoice:
            output += out;
            other -= inp;
          case EntrySource.purchase:
            input += inp;
            other += out;
          case EntrySource.salesReturn:
            sr -= out;
            other -= inp;
          case EntrySource.purchaseReturn:
            pr -= inp;
            other += out;
          default:
            other += out - inp;
        }
      }
    }
    return VatReturn(
      from: from,
      to: to,
      currencyCode: currencyCode,
      decimalDigits: digits,
      outputTaxMinor: output,
      inputTaxMinor: input,
      salesReturnTaxMinor: sr,
      purchaseReturnTaxMinor: pr,
      otherAdjustmentsMinor: other,
      returnsNetted: returnsNetted,
    );
  }

  /// Same gate as the tax report screen.
  static Future<VatReturn> load({
    required DateTime from,
    required DateTime to,
  }) async {
    AccessGuard.require(PermissionRegistry.reportsViewFinancials);
    final book = await LedgerService.load();
    return compute(
      book.entries,
      from: from,
      to: to,
      currencyCode: book.currencyCode,
      returnsNetted: await DatabaseHelper.instance.isReturnsInReportsEnabled(),
    );
  }

  /// Rows (label, amount) shared by the screen, CSV and PDF.
  /// S3-R3 (P1-2): same lines as raw numbers (dot decimal, no grouping)
  /// for CSV export.
  static List<(String, double)> rawRows(VatReturn r, AppLocalizations l10n) {
    double f(int minor) => MoneyUtils.fromMinorUnits(minor, r.decimalDigits);
    return [
      (l10n.vatOutputTax, f(r.outputTaxMinor)),
      (l10n.vatInputTax, f(r.inputTaxMinor)),
      (l10n.vatSalesReturnsTax, f(r.salesReturnTaxMinor)),
      (l10n.vatPurchaseReturnsTax, f(r.purchaseReturnTaxMinor)),
      (l10n.vatOtherAdjustments, f(r.otherAdjustmentsMinor)),
      (l10n.vatNetPayable, f(r.netPayableMinor)),
      (l10n.vatBookNetChange, f(r.bookNetChangeMinor)),
    ];
  }

  static List<(String, String)> rows(VatReturn r, AppLocalizations l10n) {
    String f(int minor) => FormatUtils.formatMoney(
      MoneyUtils.fromMinorUnits(minor, r.decimalDigits),
      decimals: r.decimalDigits,
    );
    return [
      (l10n.vatOutputTax, f(r.outputTaxMinor)),
      (l10n.vatInputTax, f(r.inputTaxMinor)),
      (l10n.vatSalesReturnsTax, f(r.salesReturnTaxMinor)),
      (l10n.vatPurchaseReturnsTax, f(r.purchaseReturnTaxMinor)),
      (l10n.vatOtherAdjustments, f(r.otherAdjustmentsMinor)),
      (l10n.vatNetPayable, f(r.netPayableMinor)),
      (l10n.vatBookNetChange, f(r.bookNetChangeMinor)),
    ];
  }
}
