import 'ledger.dart';
import 'ledger_service.dart';
import '../../models/currency.dart';
import '../../utils/format_utils.dart';
import '../../utils/money_utils.dart';

/// One account line of the derived-vs-journal comparison (minor units).
class JournalDiffRow {
  final Account account;
  final int derivedMinor;
  final int journalMinor;
  const JournalDiffRow(this.account, this.derivedMinor, this.journalMinor);
  int get diffMinor => journalMinor - derivedMinor;
}

/// Net-profit style totals under both sources (minor units).
class JournalDiffTotals {
  final int derivedNetProfitMinor;
  final int journalNetProfitMinor;
  const JournalDiffTotals(
    this.derivedNetProfitMinor,
    this.journalNetProfitMinor,
  );
  int get diffMinor => journalNetProfitMinor - derivedNetProfitMinor;
}

class JournalDiffReport {
  final String currencyCode;
  final int decimalDigits;
  final List<JournalDiffRow> rows;
  final JournalDiffTotals totals;
  final DateTime? from;
  final DateTime? to;

  const JournalDiffReport({
    required this.currencyCode,
    required this.decimalDigits,
    required this.rows,
    required this.totals,
    this.from,
    this.to,
  });

  /// Rows where the two sources disagree.
  List<JournalDiffRow> get differing =>
      rows.where((r) => r.diffMinor != 0).toList();

  /// True when switching reports to the journal changes no figure.
  bool get isIdentical => differing.isEmpty && totals.diffMinor == 0;

  /// Builds the comparison for the base currency over an optional period.
  /// Read-only: loads both ledgers, writes nothing.
  static Future<JournalDiffReport> build({DateTime? from, DateTime? to}) async {
    final derived = await LedgerService.load(forceDerived: true);
    final persisted = await LedgerService.load(forcePersisted: true);
    final code = derived.currencyCode;
    final digits = Currency.decimalDigitsForCode(code);
    final dTb = AccountingReports.trialBalance(
      derived.entries,
      from: from,
      to: to,
    );
    final jTb = AccountingReports.trialBalance(
      persisted.entries,
      from: from,
      to: to,
    );
    int minor(TrialBalance tb, Account a) => MoneyUtils.toMinorUnits(
      tb.rows
          .where((r) => r.account == a)
          .map((r) => r.balance)
          .fold(0.0, (s, v) => s + v),
      digits,
    );
    final rows = [
      for (final a in <Account>{
        ...Accounts.all,
        ...dTb.rows.map((r) => r.account),
        ...jTb.rows.map((r) => r.account),
      })
        JournalDiffRow(a, minor(dTb, a), minor(jTb, a)),
    ]..removeWhere((r) => r.derivedMinor == 0 && r.journalMinor == 0);
    final dIs = AccountingReports.incomeStatement(
      derived.entries,
      from: from,
      to: to,
    );
    final jIs = AccountingReports.incomeStatement(
      persisted.entries,
      from: from,
      to: to,
    );
    return JournalDiffReport(
      currencyCode: code,
      decimalDigits: digits,
      rows: rows,
      totals: JournalDiffTotals(
        MoneyUtils.toMinorUnits(dIs.netProfit, digits),
        MoneyUtils.toMinorUnits(jIs.netProfit, digits),
      ),
      from: from,
      to: to,
    );
  }

  /// Plain-text rendering (for sharing/export).
  String toText({required String Function(Account) accountName}) {
    String f(int m) => FormatUtils.formatMoney(
      MoneyUtils.fromMinorUnits(m, decimalDigits),
      decimals: decimalDigits,
    );
    final b = StringBuffer('Journal vs derived ledger ($currencyCode)\n');
    for (final r in rows) {
      b.writeln(
        '${r.account.code} ${accountName(r.account)}: '
        'derived=${f(r.derivedMinor)} journal=${f(r.journalMinor)} diff=${f(r.diffMinor)}',
      );
    }
    b.writeln(
      'Net profit: derived=${f(totals.derivedNetProfitMinor)} '
      'journal=${f(totals.journalNetProfitMinor)} diff=${f(totals.diffMinor)}',
    );
    return b.toString();
  }
}
