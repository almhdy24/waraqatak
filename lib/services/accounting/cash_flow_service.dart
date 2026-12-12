import '../../database/database_helper.dart';
import '../../localization/app_localizations.dart';
import '../../models/currency.dart';
import '../../utils/format_utils.dart';
import '../../utils/money_utils.dart';
import '../access/access_guard.dart';
import '../access/permission_registry.dart';
import 'ledger.dart';
import 'ledger_service.dart';

/// S3-11: lines of the statement of cash flows (direct method).
enum CashFlowLine {
  customers, // operating: 1130, 2130, revenue
  suppliers, // operating: 2110, 1140
  expenses, // operating: expense accounts
  taxes, // operating: 2120, 1150
  otherOperating, // operating: anything else
  investing, // other asset accounts (fixed assets...)
  financing, // equity (contributions, drawings) and other liabilities
  openingBalances, // 3100 (opening balances brought in)
}

class CashFlowStatement {
  final DateTime from;
  final DateTime to;
  final int decimalDigits;
  final Set<String> cashAccounts;
  final int openingCashMinor;
  final int closingCashMinor;
  final Map<CashFlowLine, int> linesMinor;

  /// Net profit of the period (indirect-lite reconciliation).
  final int netProfitMinor;

  const CashFlowStatement({
    required this.from,
    required this.to,
    required this.decimalDigits,
    required this.cashAccounts,
    required this.openingCashMinor,
    required this.closingCashMinor,
    required this.linesMinor,
    required this.netProfitMinor,
  });

  int line(CashFlowLine l) => linesMinor[l] ?? 0;

  int get operatingMinor =>
      line(CashFlowLine.customers) +
      line(CashFlowLine.suppliers) +
      line(CashFlowLine.expenses) +
      line(CashFlowLine.taxes) +
      line(CashFlowLine.otherOperating);
  int get investingMinor => line(CashFlowLine.investing);
  int get financingMinor =>
      line(CashFlowLine.financing) + line(CashFlowLine.openingBalances);
  int get netChangeMinor => operatingMinor + investingMinor + financingMinor;

  /// opening + net change = closing (exact, minor units).
  bool get isReconciled =>
      openingCashMinor + netChangeMinor == closingCashMinor;

  /// Indirect-lite: operating cash minus net profit (non-cash items and
  /// working-capital changes).
  int get operatingAdjustmentsMinor => operatingMinor - netProfitMinor;
}

/// S3-11: statement of cash flows from the reports' book. Cash = 1110,
/// 1120 and every account a payment method maps (or mapped) to. Each entry
/// touching cash is split over its non-cash lines (credit - debit of a
/// counterpart line = cash it brought in), so the lines sum exactly to the
/// cash movement; transfers between cash accounts net to zero. Entries
/// without a cash line (return credits, deposit applications, invoices on
/// credit, closings) are non-cash and never appear.
class CashFlowService {
  CashFlowService._();

  static const Set<String> _defaultCash = {'1110', '1120'};

  static CashFlowLine _classify(Account a) {
    switch (a.code) {
      case '1130':
      case '2130':
        return CashFlowLine.customers;
      case '2110':
      case '1140':
        return CashFlowLine.suppliers;
      case '2120':
      case '1150':
        return CashFlowLine.taxes;
      case '3100':
        return CashFlowLine.openingBalances;
    }
    return switch (a.type) {
      AccountType.revenue => CashFlowLine.customers,
      AccountType.expense => CashFlowLine.expenses,
      AccountType.equity => CashFlowLine.financing,
      AccountType.liability => CashFlowLine.financing,
      AccountType.asset => CashFlowLine.investing,
    };
  }

  /// Pure computation (tested). [from]/[to] are inclusive days.
  static CashFlowStatement compute(
    List<JournalEntry> entries, {
    required DateTime from,
    required DateTime to,
    required String currencyCode,
    Set<String> cashAccounts = _defaultCash,
  }) {
    final digits = Currency.decimalDigitsForCode(currencyCode);
    int m(double v) => MoneyUtils.toMinorUnits(v, digits);
    final start = DateTime(from.year, from.month, from.day);
    final end = DateTime(to.year, to.month, to.day + 1);
    var opening = 0, closing = 0;
    final lines = <CashFlowLine, int>{};
    for (final e in entries) {
      final before = e.date.isBefore(start);
      final inRange = !before && e.date.isBefore(end);
      if (!before && !inRange) continue;
      // Non-cash entries (credit sales, return credits, deposit
      // applications, stock, closings) never appear.
      if (!e.lines.any((l) => cashAccounts.contains(l.account.code))) {
        continue;
      }
      var cash = 0;
      for (final l in e.lines) {
        if (cashAccounts.contains(l.account.code)) {
          cash += m(l.debit) - m(l.credit);
        }
      }
      if (before) {
        opening += cash;
        closing += cash;
        continue;
      }
      closing += cash;
      if (cash == 0 &&
          e.lines.every((l) => cashAccounts.contains(l.account.code))) {
        continue; // transfer between cash accounts
      }
      // S3-12: an entry touching a non-cash asset (fixed-asset purchase or
      // disposal incl. its gain/loss and accumulated depreciation) is
      // investing as a whole.
      if (e.lines.any(
        (l) =>
            !cashAccounts.contains(l.account.code) &&
            _classify(l.account) == CashFlowLine.investing,
      )) {
        lines[CashFlowLine.investing] =
            (lines[CashFlowLine.investing] ?? 0) + cash;
        continue;
      }
      var split = 0;
      for (final l in e.lines) {
        if (cashAccounts.contains(l.account.code)) continue;
        final v = m(l.credit) - m(l.debit);
        if (v == 0) continue;
        final k = _classify(l.account);
        lines[k] = (lines[k] ?? 0) + v;
        split += v;
      }
      // Rounding of mixed-precision lines: keep the statement exact.
      if (split != cash) {
        lines[CashFlowLine.otherOperating] =
            (lines[CashFlowLine.otherOperating] ?? 0) + (cash - split);
      }
    }
    final is_ = AccountingReports.incomeStatement(
      entries,
      from: start,
      to: end.subtract(const Duration(microseconds: 1)),
    );
    return CashFlowStatement(
      from: start,
      to: DateTime(to.year, to.month, to.day),
      decimalDigits: digits,
      cashAccounts: cashAccounts,
      openingCashMinor: opening,
      closingCashMinor: closing,
      linesMinor: lines,
      netProfitMinor: m(is_.netProfit),
    );
  }

  /// Cash accounts: 1110, 1120 and payment-method accounts (current and
  /// historical mappings).
  static Future<Set<String>> cashAccounts() async {
    final db = await DatabaseHelper.instance.database;
    final out = {..._defaultCash};
    Future<bool> has(String t) async => (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
      [t],
    )).isNotEmpty;
    if (await has('payment_method_account_history')) {
      for (final r in await db.rawQuery(
        'SELECT DISTINCT account_code FROM payment_method_account_history',
      )) {
        out.add(r['account_code'] as String);
      }
    }
    final cols = await db.rawQuery('PRAGMA table_info(payment_methods)');
    if (cols.any((c) => c['name'] == 'account_code')) {
      for (final r in await db.rawQuery(
        'SELECT DISTINCT account_code FROM payment_methods '
        'WHERE account_code IS NOT NULL',
      )) {
        out.add(r['account_code'] as String);
      }
    }
    return out;
  }

  static Future<CashFlowStatement> load({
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
      cashAccounts: await cashAccounts(),
    );
  }

  static String lineLabel(CashFlowLine l, AppLocalizations l10n) => switch (l) {
    CashFlowLine.customers => l10n.cfCustomers,
    CashFlowLine.suppliers => l10n.cfSuppliers,
    CashFlowLine.expenses => l10n.cfExpenses,
    CashFlowLine.taxes => l10n.cfTaxes,
    CashFlowLine.otherOperating => l10n.cfOtherOperating,
    CashFlowLine.investing => l10n.cfInvesting,
    CashFlowLine.financing => l10n.cfFinancing,
    CashFlowLine.openingBalances => l10n.cfOpeningBalances,
  };

  /// Rows (label, amount) shared by the screen and the CSV.
  static List<(String, String)> rows(
    CashFlowStatement s,
    AppLocalizations l10n,
  ) {
    String f(int minor) => FormatUtils.formatMoney(
      MoneyUtils.fromMinorUnits(minor, s.decimalDigits),
      decimals: s.decimalDigits,
    );
    return [
      (l10n.cfOpeningCash, f(s.openingCashMinor)),
      for (final l in [
        CashFlowLine.customers,
        CashFlowLine.suppliers,
        CashFlowLine.expenses,
        CashFlowLine.taxes,
        CashFlowLine.otherOperating,
      ])
        (lineLabel(l, l10n), f(s.line(l))),
      (l10n.cfOperatingTotal, f(s.operatingMinor)),
      (lineLabel(CashFlowLine.investing, l10n), f(s.investingMinor)),
      (
        lineLabel(CashFlowLine.financing, l10n),
        f(s.line(CashFlowLine.financing)),
      ),
      (
        lineLabel(CashFlowLine.openingBalances, l10n),
        f(s.line(CashFlowLine.openingBalances)),
      ),
      (l10n.cfFinancingTotal, f(s.financingMinor)),
      (l10n.cfNetChange, f(s.netChangeMinor)),
      (l10n.cfClosingCash, f(s.closingCashMinor)),
      (l10n.cfNetProfit, f(s.netProfitMinor)),
      (l10n.cfOperatingAdjustments, f(s.operatingAdjustmentsMinor)),
    ];
  }
}
