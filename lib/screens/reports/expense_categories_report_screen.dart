import 'package:flutter/material.dart';
import '../../database/database_helper.dart';
import '../../localization/app_localizations.dart';
import '../../models/date_range_filter.dart';
import '../../services/access/access_guard.dart';
import '../../services/access/permission_registry.dart';
import '../../utils/error_utils.dart';
import '../../utils/format_utils.dart';
import '../../widgets/access/screen_access_gate.dart';
import '../../widgets/app_empty_state.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_loading_view.dart';
import '../../widgets/app_snackbar.dart';
import '../../widgets/responsive.dart';
import 'report_date_filter.dart';
import 'reports_date_scope.dart';

/// S2-05: totals of standalone expense vouchers per expense category, with
/// adding categories for holders of `expenses.manage_categories`.
class ExpenseCategoriesReportScreen extends StatefulWidget {
  const ExpenseCategoriesReportScreen({super.key});

  @override
  State<ExpenseCategoriesReportScreen> createState() =>
      _ExpenseCategoriesReportScreenState();
}

class _ExpenseCategoriesReportScreenState
    extends State<ExpenseCategoriesReportScreen> {
  DateRangeFilter _range = ReportsDateNotifier.instance.range;
  List<Map<String, Object?>> _rows = const [];
  String? _error;
  bool _loading = true;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await DatabaseHelper.instance.getExpenseTotalsByCategory(
        from: _range.from,
        to: _range.to,
      );
      if (!mounted || seq != _seq) return;
      setState(() {
        _rows = rows;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _error = ErrorUtils.getFriendlyErrorMessage(
          e,
          l10n: AppLocalizations.of(context),
        );
        _loading = false;
      });
    }
  }

  Future<void> _addCategory() async {
    final l10n = AppLocalizations.of(context);
    final ar = TextEditingController();
    final en = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.addExpenseCategory),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ar,
              decoration: InputDecoration(labelText: l10n.nameArabic),
            ),
            TextField(
              controller: en,
              decoration: InputDecoration(labelText: l10n.nameEnglish),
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
    );
    final nameAr = ar.text;
    final nameEn = en.text;
    ar.dispose();
    en.dispose();
    if (ok != true || !mounted) return;
    try {
      await DatabaseHelper.instance.insertExpenseCategory(
        nameAr: nameAr,
        nameEn: nameEn,
      );
      if (!mounted) return;
      AppSnackBar.show(
        context,
        l10n.operationSuccessful,
        severity: AppSnackBarSeverity.success,
      );
    } catch (e) {
      if (!mounted) return;
      AppSnackBar.show(
        context,
        ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n),
        severity: AppSnackBarSeverity.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final grand = _rows.fold<double>(
      0,
      (s, r) => s + ((r['total'] as num?)?.toDouble() ?? 0),
    );
    return ScreenAccessGate(
      screenType: ExpenseCategoriesReportScreen,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.expenseCategoriesReport),
          centerTitle: true,
          actions: [
            if (AccessGuard.can(PermissionRegistry.expensesManageCategories))
              IconButton(
                icon: const Icon(Icons.add),
                tooltip: l10n.addExpenseCategory,
                onPressed: _addCategory,
              ),
          ],
        ),
        body: ResponsiveCenter(
          child: Column(
            children: [
              ReportDateFilter(
                range: _range,
                onChanged: (r) {
                  setState(() => _range = r);
                  ReportsDateScope.update(context, r);
                  _load();
                },
              ),
              if (_loading)
                const Expanded(child: AppLoadingView())
              else if (_error != null)
                Expanded(
                  child: AppErrorState(message: _error!, onRetry: _load),
                )
              else if (_rows.isEmpty)
                Expanded(
                  child: AppEmptyState(
                    icon: Icons.category_outlined,
                    title: l10n.noReportData,
                    description: l10n.noDataForPeriod,
                  ),
                )
              else
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    children: [
                      for (final r in _rows)
                        ListTile(
                          leading: const Icon(Icons.category_outlined),
                          title: Text(
                            r['category_id'] == null
                                ? l10n.uncategorized
                                : ((l10n.isArabic ? r['name_ar'] : r['name_en'])
                                          as String? ??
                                      ''),
                          ),
                          subtitle: Text(
                            l10n.expenseVouchersCount(
                              FormatUtils.formatQuantity(r['count'] as num?),
                            ),
                          ),
                          trailing: Text(
                            FormatUtils.formatMoney(r['total'] as num?),
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      const Divider(),
                      ListTile(
                        title: Text(
                          l10n.total,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        trailing: Text(
                          FormatUtils.formatMoney(grand),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
