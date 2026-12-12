import 'dart:typed_data';

import '../../database/database_helper.dart';
import '../../localization/app_localizations.dart';
import '../../models/currency.dart';
import '../../utils/money_utils.dart';
import '../access/access_guard.dart';
import '../access/permission_registry.dart';
import '../csv_service.dart';
import 'chart_of_accounts_service.dart';
import 'ledger.dart';
import 'ledger_service.dart';
import 'vat_return_service.dart';

/// One CSV of the pack (headers + rows; numbers stay raw numbers).
class ExportTable {
  final String fileName;
  final List<String> headers;
  final List<List<Object?>> rows;
  const ExportTable(this.fileName, this.headers, this.rows);
}

/// S3-14: accountant export pack for a period: chart of accounts, journal
/// lines, trial balance, income statement, balance sheet, customer and
/// supplier balances, VAT return. Read-only, from the reports' book (the
/// same figures the screens show), amounts in the base currency with raw
/// numbers (no grouping) so spreadsheets/accounting software can import.
/// Needs `reports.view_financials` and `data.export_csv`; audited.
class AccountantExportService {
  AccountantExportService._();

  static String _d(DateTime d) => d.toIso8601String().substring(0, 10);

  /// Pure part (tested): tables from [entries].
  static List<ExportTable> buildTables(
    List<JournalEntry> entries, {
    required DateTime from,
    required DateTime to,
    required int decimalDigits,
    required AppLocalizations l10n,
    required List<ChartAccount> chart,
    required Map<int, String> contactNames,
    List<List<Object?>> customerRows = const [],
    List<List<Object?>> supplierRows = const [],
    List<(String, double)> vatRows = const [],
  }) {
    double r(double v) => MoneyUtils.fromMinorUnits(
      MoneyUtils.toMinorUnits(v, decimalDigits),
      decimalDigits,
    );
    final start = DateTime(from.year, from.month, from.day);
    final end = DateTime(to.year, to.month, to.day, 23, 59, 59, 999);
    bool inRange(DateTime d) => !d.isBefore(start) && !d.isAfter(end);
    final journal = <List<Object?>>[];
    var n = 0;
    for (final e in entries.where((e) => inRange(e.date))) {
      n++;
      for (final l in e.lines) {
        journal.add([
          n,
          _d(e.date),
          e.source.name,
          e.reference,
          l.account.code,
          l10n.accountName(l.account.code),
          r(l.debit),
          r(l.credit),
          l.contactId == null ? '' : (contactNames[l.contactId] ?? ''),
        ]);
      }
    }
    final tb = AccountingReports.trialBalance(entries, from: start, to: end);
    final is_ = AccountingReports.incomeStatement(
      entries,
      from: start,
      to: end,
    );
    final bs = AccountingReports.balanceSheet(entries, asOf: end);
    return [
      ExportTable(
        'chart_of_accounts.csv',
        [l10n.exportCodeHeader, l10n.accountColumn, l10n.type, l10n.active],
        [
          for (final a in chart)
            [a.code, l10n.accountName(a.code), a.type.name, a.isActive ? 1 : 0],
        ],
      ),
      ExportTable('journal.csv', [
        '#',
        l10n.date,
        l10n.type,
        l10n.exportReferenceHeader,
        l10n.exportCodeHeader,
        l10n.accountColumn,
        l10n.debit,
        l10n.credit,
        l10n.contact,
      ], journal),
      ExportTable(
        'trial_balance.csv',
        [l10n.exportCodeHeader, l10n.accountColumn, l10n.debit, l10n.credit],
        [
          for (final row in tb.rows)
            [
              row.account.code,
              l10n.accountName(row.account.code),
              r(row.debit),
              r(row.credit),
            ],
        ],
      ),
      ExportTable(
        'income_statement.csv',
        [l10n.item, l10n.amount],
        [
          [l10n.accountName('4100'), r(is_.salesRevenue)],
          [l10n.accountName('4900'), r(is_.otherIncome)],
          [l10n.accountName('5100'), r(is_.costOfSales)],
          [l10n.accountName('5200'), r(is_.inventoryAdjustments)],
          [l10n.accountName('6100'), r(is_.operatingExpenses)],
          [l10n.cfNetProfit, r(is_.netProfit)],
        ],
      ),
      ExportTable(
        'balance_sheet.csv',
        [l10n.exportCodeHeader, l10n.accountColumn, l10n.amount],
        [
          for (final m in [bs.assets, bs.liabilities, bs.equity])
            for (final e in m.entries)
              [e.key.code, l10n.accountName(e.key.code), r(e.value)],
          ['', l10n.cfNetProfit, r(bs.retainedEarnings)],
        ],
      ),
      ExportTable('customer_balances.csv', [
        l10n.contact,
        l10n.amount,
      ], customerRows),
      ExportTable('supplier_balances.csv', [
        l10n.contact,
        l10n.amount,
      ], supplierRows),
      ExportTable(
        'vat_return.csv',
        [l10n.item, l10n.amount],
        [
          for (final v in vatRows) [v.$1, v.$2],
        ],
      ),
    ];
  }

  /// Builds the pack (file name -> CSV bytes) and audits it.
  static Future<Map<String, Uint8List>> build({
    required DateTime from,
    required DateTime to,
    required AppLocalizations l10n,
  }) async {
    AccessGuard.require(PermissionRegistry.reportsViewFinancials);
    AccessGuard.require(PermissionRegistry.dataExportCsv);
    final helper = DatabaseHelper.instance;
    final db = await helper.database;
    await ChartOfAccountsService.load(executor: db);
    final book = await LedgerService.load();
    final digits = Currency.decimalDigitsForCode(book.currencyCode);
    final names = {
      for (final r in await db.query('contacts', columns: ['id', 'name']))
        (r['id'] as num).toInt(): r['name'] as String? ?? '',
    };
    List<List<Object?>> balances(List<Map<String, dynamic>> rows) => [
      for (final r in rows)
        if (((r['outstanding'] as num?) ?? 0).abs() > 0)
          [r['name'], (r['outstanding'] as num).toDouble()],
    ];
    final vat = await VatReturnService.load(from: from, to: to);
    final tables = buildTables(
      book.entries,
      from: from,
      to: to,
      decimalDigits: digits,
      l10n: l10n,
      chart: Accounts.chartRows,
      contactNames: names,
      customerRows: balances(
        await helper.getContactBalances(
          'customer',
          'invoice',
          currencyCode: book.currencyCode,
        ),
      ),
      supplierRows: balances(
        await helper.getContactBalances(
          'supplier',
          'purchase',
          currencyCode: book.currencyCode,
        ),
      ),
      vatRows: VatReturnService.rawRows(vat, l10n),
    );
    final out = <String, Uint8List>{
      for (final t in tables)
        t.fileName: CsvService.instance.exportReportToCsv(
          headers: t.headers,
          rows: t.rows,
        ),
    };
    await helper.logAuditEvent(
      'accountant_export',
      details:
          'from=${_d(from)} to=${_d(to)} files=${out.length} '
          'journal_lines=${tables[1].rows.length}',
    );
    return out;
  }
}
