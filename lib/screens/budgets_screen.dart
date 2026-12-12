import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../localization/app_localizations.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/accounting/budget_service.dart';
import '../services/accounting/chart_of_accounts_service.dart';
import '../services/accounting/ledger.dart';
import '../services/csv_service.dart';
import '../services/pdf_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/money_utils.dart';
import '../utils/number_input.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

/// S3-13: yearly budget per revenue/expense account (annual amount spread
/// evenly over the months) and budget vs actual for a month range. Rules
/// and audit live in [BudgetService].
class BudgetsScreen extends StatefulWidget {
  const BudgetsScreen({super.key});

  @override
  State<BudgetsScreen> createState() => _BudgetsScreenState();
}

class _BudgetsScreenState extends State<BudgetsScreen> {
  int _year = DateTime.now().year;
  int _from = 1;
  int _to = DateTime.now().month;
  BudgetReport? _report;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await ChartOfAccountsService.load();
      final r = await BudgetService.report(
        _year,
        fromMonth: _from,
        toMonth: _to,
      );
      if (!mounted) return;
      setState(() {
        _report = r;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.getFriendlyErrorMessage(
          e,
          l10n: AppLocalizations.of(context),
        );
        _loading = false;
      });
    }
  }

  String _m(int minor) {
    final d = _report?.decimalDigits ?? 2;
    return FormatUtils.formatMoney(
      MoneyUtils.fromMinorUnits(minor, d),
      decimals: d,
    );
  }

  Future<void> _edit(String? code) async {
    final l10n = AppLocalizations.of(context);
    final accounts = Accounts.chartRows
        .where(
          (a) =>
              a.isActive &&
              (a.type == AccountType.revenue || a.type == AccountType.expense),
        )
        .toList();
    String? account = code;
    final amount = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(l10n.budgetSetAnnual),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: account,
                isExpanded: true,
                decoration: InputDecoration(labelText: l10n.accountColumn),
                items: [
                  for (final a in accounts)
                    DropdownMenuItem(
                      value: a.code,
                      child: Text(
                        '${a.code} ${l10n.accountName(a.code)}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (v) => set(() => account = v),
              ),
              TextField(
                controller: amount,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(labelText: l10n.budgetAnnual),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l10n.save),
            ),
          ],
        ),
      ),
    );
    final value = NumberInput.parse(amount.text);
    amount.dispose();
    if (ok != true || account == null || value == null || !mounted) return;
    try {
      final digits = await BudgetService.decimalDigits();
      final months = BudgetService.spread(
        MoneyUtils.toMinorUnits(value, digits),
      ).map((v) => MoneyUtils.fromMinorUnits(v, digits)).toList();
      await BudgetService.setMonthly(_year, account!, months);
    } catch (e) {
      if (mounted) {
        AppSnackBar.show(
          context,
          ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n),
          severity: AppSnackBarSeverity.error,
        );
      }
    }
    await _load();
  }

  Future<void> _csv(BudgetReport r) async {
    final l10n = AppLocalizations.of(context);
    try {
      final (headers, rows) = BudgetService.csvRows(r, l10n);
      await PdfService.shareCsv(
        bytes: CsvService.instance.exportReportToCsv(
          headers: headers,
          rows: rows,
        ),
        fileName:
            'budget_${r.year}_${DateFormat('yyyyMMdd').format(DateTime.now())}.csv',
      );
    } catch (_) {
      if (mounted) {
        AppSnackBar.show(
          context,
          l10n.operationFailed,
          severity: AppSnackBarSeverity.error,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final r = _report;
    final canEdit = AccessGuard.can(PermissionRegistry.budgetsManage);
    final scheme = Theme.of(context).colorScheme;
    return ScreenAccessGate(
      screenType: BudgetsScreen,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.budgetsTitle),
          actions: [
            if (r != null)
              IconButton(
                tooltip: l10n.exportCsvTable,
                icon: const Icon(Icons.table_chart_outlined),
                onPressed: () => _csv(r),
              ),
          ],
        ),
        floatingActionButton: canEdit
            ? FloatingActionButton.extended(
                onPressed: () => _edit(null),
                icon: const Icon(Icons.add),
                label: Text(l10n.budgetSetAnnual),
              )
            : null,
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null || r == null
              ? AppErrorState(message: _error ?? '', onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                  children: [
                    Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.chevron_left),
                          onPressed: () {
                            setState(() => _year--);
                            _load();
                          },
                        ),
                        Text('$_year'),
                        IconButton(
                          icon: const Icon(Icons.chevron_right),
                          onPressed: () {
                            setState(() => _year++);
                            _load();
                          },
                        ),
                        const Spacer(),
                        DropdownButton<int>(
                          value: _to,
                          items: [
                            for (var m = 1; m <= 12; m++)
                              DropdownMenuItem(
                                value: m,
                                child: Text(l10n.budgetThroughMonth('$m')),
                              ),
                          ],
                          onChanged: (v) {
                            if (v == null) return;
                            setState(() {
                              _to = v;
                              if (_from > v) _from = 1;
                            });
                            _load();
                          },
                        ),
                      ],
                    ),
                    ListTile(
                      title: Text(l10n.budgetProfit),
                      subtitle: Text(
                        '${l10n.budgetLabel} ${_m(r.budgetProfitMinor)} · '
                        '${l10n.actualLabel} ${_m(r.actualProfitMinor)}',
                      ),
                    ),
                    for (final x in r.rows)
                      ListTile(
                        dense: true,
                        onTap: canEdit ? () => _edit(x.accountCode) : null,
                        title: Text(
                          '${x.accountCode} ${l10n.accountName(x.accountCode)}',
                        ),
                        subtitle: Text(
                          '${l10n.budgetLabel} ${_m(x.budgetMinor)} · '
                          '${l10n.actualLabel} ${_m(x.actualMinor)}',
                        ),
                        trailing: Text(
                          _m(x.varianceMinor),
                          style: TextStyle(
                            color: x.favourable ? scheme.primary : scheme.error,
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
