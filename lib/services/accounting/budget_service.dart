import 'package:sqflite/sqflite.dart';

import '../../database/database_helper.dart';
import '../../localization/app_localizations.dart';
import '../../models/currency.dart';
import '../../utils/format_utils.dart';
import '../../utils/money_utils.dart';
import '../access/access_context.dart';
import '../access/access_guard.dart';
import '../access/audit_service.dart';
import '../access/permission_registry.dart';
import 'chart_of_accounts_service.dart';
import 'ledger.dart';
import 'ledger_service.dart';

/// S3-13: budget errors (localized via ErrorUtils).
class BudgetException implements Exception {
  static const String invalidYear = 'invalid_year';
  static const String invalidAmount = 'invalid_amount';
  static const String invalidAccount = 'invalid_account';
  static const String invalidMonth = 'invalid_month';

  final String code;
  const BudgetException(this.code);

  @override
  String toString() => 'BudgetException($code)';
}

/// One account row of a budget-vs-actual comparison (minor units, on the
/// account's natural side: revenue = credit, expense = debit).
class BudgetVarianceRow {
  final String accountCode;
  final AccountType type;
  final int budgetMinor;
  final int actualMinor;
  const BudgetVarianceRow(
    this.accountCode,
    this.type,
    this.budgetMinor,
    this.actualMinor,
  );

  /// Actual minus budget.
  int get varianceMinor => actualMinor - budgetMinor;

  /// True when the variance is good for profit (more revenue / less cost).
  bool get favourable =>
      type == AccountType.revenue ? varianceMinor >= 0 : varianceMinor <= 0;

  /// Actual as a percentage of budget (null without a budget).
  double? get percentOfBudget =>
      budgetMinor == 0 ? null : actualMinor * 100 / budgetMinor;
}

class BudgetReport {
  final int year;
  final int fromMonth;
  final int toMonth;
  final int decimalDigits;
  final List<BudgetVarianceRow> rows;
  const BudgetReport({
    required this.year,
    required this.fromMonth,
    required this.toMonth,
    required this.decimalDigits,
    required this.rows,
  });

  int _sum(AccountType t, int Function(BudgetVarianceRow) f) =>
      rows.where((r) => r.type == t).fold(0, (s, r) => s + f(r));

  int get budgetProfitMinor =>
      _sum(AccountType.revenue, (r) => r.budgetMinor) -
      _sum(AccountType.expense, (r) => r.budgetMinor);
  int get actualProfitMinor =>
      _sum(AccountType.revenue, (r) => r.actualMinor) -
      _sum(AccountType.expense, (r) => r.actualMinor);
}

/// S3-13: yearly budgets per revenue/expense account and month, compared
/// with actuals from the reports' book (year-end closing entries left out,
/// like the income statement). Budgets are planning data: editable (every
/// change audited), never posted to the journal. `budgets.manage` to edit,
/// `reports.view_financials` to compare.
class BudgetService {
  BudgetService._();

  static Future<int> _digits(DatabaseExecutor db) async {
    final b = await db.query('businesses', limit: 1);
    final code = b.isEmpty ? 'SDG' : (b.first['currency_code'] as String?);
    return Currency.decimalDigitsForCode(code ?? 'SDG');
  }

  static Future<int> decimalDigits() async =>
      _digits(await DatabaseHelper.instance.database);

  /// Evenly spreads [annualMinor] over 12 months (remainder in the last
  /// months, exact sum). Pure.
  static List<int> spread(int annualMinor) => [
    for (var i = 0; i < 12; i++)
      (annualMinor * (i + 1)) ~/ 12 - (annualMinor * i) ~/ 12,
  ];

  static void _checkYear(int year) {
    if (year < 2000 || year > 2100) {
      throw const BudgetException(BudgetException.invalidYear);
    }
  }

  /// Budget amounts of [year]: account -> 12 monthly amounts (minor units).
  static Future<Map<String, List<int>>> load(int year) async {
    AccessGuard.require(PermissionRegistry.reportsViewFinancials);
    _checkYear(year);
    final db = await DatabaseHelper.instance.database;
    final out = <String, List<int>>{};
    for (final r in await db.query(
      'budget_lines',
      where: 'year = ?',
      whereArgs: [year],
    )) {
      final m = (r['month'] as num).toInt();
      out.putIfAbsent(r['account_code'] as String, () => List.filled(12, 0))[m -
          1] = (r['amount_minor'] as num)
          .toInt();
    }
    return out;
  }

  /// Replaces the monthly amounts of [accountCode] in [year] (12 values,
  /// base currency). All zero = removes the account from the budget.
  static Future<void> setMonthly(
    int year,
    String accountCode,
    List<double> amounts,
  ) async {
    AccessGuard.require(PermissionRegistry.budgetsManage);
    _checkYear(year);
    if (amounts.length != 12) {
      throw const BudgetException(BudgetException.invalidMonth);
    }
    final db = await DatabaseHelper.instance.database;
    await ChartOfAccountsService.load(executor: db);
    await db.transaction((txn) async {
      final digits = await _digits(txn);
      final minor = [
        for (final a in amounts)
          if (!MoneyUtils.isValidAmount(a) || a < 0)
            throw const BudgetException(BudgetException.invalidAmount)
          else
            MoneyUtils.toMinorUnits(a, digits),
      ];
      final acc = await txn.query(
        'accounts',
        where: 'code = ?',
        whereArgs: [accountCode],
        limit: 1,
      );
      final a = acc.isEmpty ? null : ChartAccount.fromRow(acc.first);
      if (a == null ||
          (a.type != AccountType.revenue && a.type != AccountType.expense)) {
        throw const BudgetException(BudgetException.invalidAccount);
      }
      final before = await txn.query(
        'budget_lines',
        where: 'year = ? AND account_code = ?',
        whereArgs: [year, accountCode],
      );
      final oldTotal = before.fold<int>(
        0,
        (s, r) => s + (r['amount_minor'] as num).toInt(),
      );
      await txn.delete(
        'budget_lines',
        where: 'year = ? AND account_code = ?',
        whereArgs: [year, accountCode],
      );
      for (var m = 0; m < 12; m++) {
        if (minor[m] == 0) continue;
        await txn.insert('budget_lines', {
          'year': year,
          'account_code': accountCode,
          'month': m + 1,
          'amount_minor': minor[m],
          'updated_at': DateTime.now().toIso8601String(),
          'updated_by': AccessContext.currentUserId,
        });
      }
      await AuditService.instance.logEvent(
        txn,
        'budget_changed',
        entityType: 'budget',
        entityId: year,
        details:
            'year=$year account=$accountCode old_total_minor=$oldTotal '
            'new_total_minor=${minor.fold(0, (s, v) => s + v)} '
            'months=${minor.join('/')}',
      );
    });
  }

  /// Pure comparison (tested): actual per account for months
  /// [fromMonth]..[toMonth] of [year] from [entries].
  static BudgetReport compare(
    List<JournalEntry> entries,
    Map<String, List<int>> budget, {
    required int year,
    int fromMonth = 1,
    int toMonth = 12,
    required int decimalDigits,
  }) {
    int m(double v) => MoneyUtils.toMinorUnits(v, decimalDigits);
    final start = DateTime(year, fromMonth, 1);
    final end = DateTime(year, toMonth + 1, 1);
    final actual = <String, int>{};
    final types = <String, AccountType>{};
    for (final e in entries) {
      if (e.source == EntrySource.yearEndClosing) continue;
      if (e.date.isBefore(start) || !e.date.isBefore(end)) continue;
      for (final l in e.lines) {
        final t = l.account.type;
        if (t != AccountType.revenue && t != AccountType.expense) continue;
        final v = t == AccountType.revenue
            ? m(l.credit) - m(l.debit)
            : m(l.debit) - m(l.credit);
        actual[l.account.code] = (actual[l.account.code] ?? 0) + v;
        types[l.account.code] = t;
      }
    }
    final codes = {...actual.keys, ...budget.keys}.toList()..sort();
    return BudgetReport(
      year: year,
      fromMonth: fromMonth,
      toMonth: toMonth,
      decimalDigits: decimalDigits,
      rows: [
        for (final c in codes)
          BudgetVarianceRow(
            c,
            types[c] ?? Accounts.tryByCode(c)?.type ?? Accounts.typeOfCode(c),
            (budget[c] ?? const [])
                .asMap()
                .entries
                .where((e) => e.key + 1 >= fromMonth && e.key + 1 <= toMonth)
                .fold(0, (s, e) => s + e.value),
            actual[c] ?? 0,
          ),
      ],
    );
  }

  static Future<BudgetReport> report(
    int year, {
    int fromMonth = 1,
    int toMonth = 12,
  }) async {
    AccessGuard.require(PermissionRegistry.reportsViewFinancials);
    if (fromMonth < 1 || toMonth > 12 || fromMonth > toMonth) {
      throw const BudgetException(BudgetException.invalidMonth);
    }
    final budget = await load(year);
    final book = await LedgerService.load();
    return compare(
      book.entries,
      budget,
      year: year,
      fromMonth: fromMonth,
      toMonth: toMonth,
      decimalDigits: Currency.decimalDigitsForCode(book.currencyCode),
    );
  }

  /// CSV rows (header + one per account) via FormatUtils.
  static (List<String>, List<List<String>>) csvRows(
    BudgetReport r,
    AppLocalizations l10n,
  ) {
    String f(int minor) => FormatUtils.formatMoney(
      MoneyUtils.fromMinorUnits(minor, r.decimalDigits),
      decimals: r.decimalDigits,
    );
    return (
      [
        l10n.accountColumn,
        l10n.budgetLabel,
        l10n.actualLabel,
        l10n.varianceLabel,
      ],
      [
        for (final x in r.rows)
          [
            '${x.accountCode} ${l10n.accountName(x.accountCode)}',
            f(x.budgetMinor),
            f(x.actualMinor),
            f(x.varianceMinor),
          ],
      ],
    );
  }
}
