import 'package:flutter/material.dart';
import '../localization/app_localizations.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/access/screen_access_policy.dart';
import '../services/business_alerts_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/number_input.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_design_tokens.dart';
import '../widgets/app_empty_state.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/app_status_colors.dart';
import '../widgets/responsive.dart';
import 'cash_shift_screen.dart';
import 'cheques_screen.dart';
import 'settings_screen.dart';
import 'customers_screen.dart';
import 'installments_screen.dart';
import 'period_closing_screen.dart';
import 'reports/aging_report_screen.dart';
import 'reports/low_stock_report_screen.dart';

/// S2-10: locally computed business alerts with counts; each opens the
/// screen holding the details. Toggles for `settings.manage` holders.
class BusinessAlertsScreen extends StatefulWidget {
  const BusinessAlertsScreen({super.key});

  @override
  State<BusinessAlertsScreen> createState() => _BusinessAlertsScreenState();
}

class _BusinessAlertsScreenState extends State<BusinessAlertsScreen> {
  List<BusinessAlert> _alerts = const [];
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
      final alerts = await BusinessAlertsService.instance.compute();
      if (!mounted) return;
      setState(() {
        _alerts = alerts;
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

  static IconData _icon(BusinessAlertType t) => switch (t) {
    BusinessAlertType.overdueReceivables => Icons.schedule_outlined,
    BusinessAlertType.lowStock => Icons.inventory_2_outlined,
    BusinessAlertType.creditLimitExceeded => Icons.credit_score_outlined,
    BusinessAlertType.shiftLeftOpen => Icons.point_of_sale_outlined,
    BusinessAlertType.booksNotClosed => Icons.lock_clock_outlined,
    BusinessAlertType.overdueInstallments => Icons.event_busy_outlined,
    BusinessAlertType.chequesDue => Icons.money_outlined,
    BusinessAlertType.backupOverdue => Icons.backup_outlined,
  };

  static Widget _target(BusinessAlertType t) => switch (t) {
    BusinessAlertType.overdueReceivables => const AgingReportScreen(),
    BusinessAlertType.lowStock => const LowStockReportScreen(),
    BusinessAlertType.creditLimitExceeded => const CustomersScreen(),
    BusinessAlertType.shiftLeftOpen => const CashShiftScreen(),
    BusinessAlertType.booksNotClosed => const PeriodClosingScreen(),
    BusinessAlertType.overdueInstallments => const InstallmentsScreen(),
    BusinessAlertType.chequesDue => const ChequesScreen(),
    BusinessAlertType.backupOverdue => const SettingsScreen(),
  };

  Future<void> _open(BusinessAlertType t) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => _target(t)),
    );
    if (mounted) _load();
  }

  Future<void> _settings() async {
    final l10n = AppLocalizations.of(context);
    final svc = BusinessAlertsService.instance;
    final enabled = <BusinessAlertType, bool>{
      for (final t in BusinessAlertType.values) t: await svc.isEnabled(t),
    };
    final daysCtrl = TextEditingController(text: '${await svc.overdueDays()}');
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(l10n.alertSettings),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final t in BusinessAlertType.values)
                  SwitchListTile(
                    value: enabled[t]!,
                    title: Text(l10n.alertTypeLabel(t.name)),
                    contentPadding: EdgeInsets.zero,
                    onChanged: (v) => setD(() => enabled[t] = v),
                  ),
                TextField(
                  controller: daysCtrl,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: l10n.alertOverdueDays),
                ),
              ],
            ),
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
    final days = NumberInput.parse(daysCtrl.text);
    daysCtrl.dispose();
    if (ok != true || !mounted) return;
    try {
      for (final e in enabled.entries) {
        await svc.setEnabled(e.key, e.value);
      }
      if (days != null && days >= 1 && days <= 3650) {
        await svc.setOverdueDays(days.round());
      }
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
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final warn = AppStatusColors.fg(context, AppStatus.warning);
    return ScreenAccessGate(
      screenType: BusinessAlertsScreen,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.businessAlerts),
          centerTitle: true,
          actions: [
            if (AccessGuard.can(PermissionRegistry.settingsManage))
              IconButton(
                icon: const Icon(Icons.tune),
                tooltip: l10n.alertSettings,
                onPressed: _settings,
              ),
          ],
        ),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : _alerts.isEmpty
              ? AppEmptyState(
                  icon: Icons.notifications_none_outlined,
                  title: l10n.noBusinessAlerts,
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.all(AppDesignTokens.space16),
                    children: [
                      for (final a in _alerts)
                        Card(
                          child: ListTile(
                            leading: Icon(_icon(a.type), color: warn),
                            title: Text(l10n.alertTypeLabel(a.type.name)),
                            subtitle: Text(
                              l10n.alertMessage(
                                a.type.name,
                                FormatUtils.formatQuantity(a.count),
                                FormatUtils.formatDate(a.date),
                              ),
                            ),
                            trailing: Text(
                              FormatUtils.formatQuantity(a.count),
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: warn,
                              ),
                            ),
                            // S2-R5: only link to screens the user may open.
                            onTap:
                                ScreenAccessPolicy.canAccess(
                                  _target(a.type).runtimeType,
                                )
                                ? () => _open(a.type)
                                : null,
                          ),
                        ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}
