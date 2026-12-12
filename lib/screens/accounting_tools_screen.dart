import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_icons.dart';
import '../widgets/responsive.dart';
import 'bank_reconciliation_screen.dart';
import 'budgets_screen.dart';
import 'chart_of_accounts_screen.dart';
import 'fixed_assets_screen.dart';
import 'manual_journal_screen.dart';
import 'opening_balances_screen.dart';
import 'payment_methods_screen.dart';
import 'period_closing_screen.dart';
import 'reports/accountant_export_screen.dart';
import 'reports/cash_flow_screen.dart';
import 'reports/vat_return_screen.dart';
import 'year_end_closing_screen.dart';
import 'employees_screen.dart';

class _Tool {
  final IconData icon;
  final String title;
  final String permission;
  final Widget Function() screen;
  const _Tool(this.icon, this.title, this.permission, this.screen);
}

/// S3-15 (F-21): one place for the accounting tools, grouped by when they
/// are used (setup, daily work, period end, reports). Each entry shows only
/// with its permission; every screen keeps its own gate and service checks.
class AccountingToolsScreen extends StatelessWidget {
  const AccountingToolsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final groups = <(String, List<_Tool>)>[
      (
        l10n.toolsGroupSetup,
        [
          _Tool(
            Icons.account_tree_outlined,
            l10n.chartOfAccounts,
            PermissionRegistry.accountsManage,
            () => const ChartOfAccountsScreen(),
          ),
          _Tool(
            Icons.payments_outlined,
            l10n.paymentMethods,
            PermissionRegistry.paymentMethodsManage,
            () => const PaymentMethodsScreen(),
          ),
          _Tool(
            Icons.start,
            l10n.openingBalancesTitle,
            PermissionRegistry.accountsOpeningBalances,
            () => const OpeningBalancesScreen(),
          ),
        ],
      ),
      (
        l10n.toolsGroupDaily,
        [
          _Tool(
            Icons.edit_document,
            l10n.manualJournal,
            PermissionRegistry.journalManual,
            () => const ManualJournalScreen(),
          ),
          _Tool(
            Icons.fact_check_outlined,
            l10n.bankReconciliation,
            PermissionRegistry.accountsReconcile,
            () => const BankReconciliationScreen(),
          ),
          _Tool(
            Icons.business_center_outlined,
            l10n.fixedAssetsTitle,
            PermissionRegistry.assetsManage,
            () => const FixedAssetsScreen(),
          ),
          _Tool(
            Icons.badge_outlined,
            l10n.employeesTitle,
            PermissionRegistry.employeesManage,
            () => const EmployeesScreen(),
          ),
        ],
      ),
      (
        l10n.toolsGroupPeriodEnd,
        [
          _Tool(
            Icons.lock_clock_outlined,
            l10n.periodLockSection,
            PermissionRegistry.accountingPeriodLock,
            () => const PeriodClosingScreen(),
          ),
          _Tool(
            Icons.event_available_outlined,
            l10n.yearEndClosingTitle,
            PermissionRegistry.accountingYearEnd,
            () => const YearEndClosingScreen(),
          ),
          _Tool(
            Icons.savings_outlined,
            l10n.budgetsTitle,
            PermissionRegistry.reportsViewFinancials,
            () => const BudgetsScreen(),
          ),
        ],
      ),
      (
        l10n.toolsGroupReports,
        [
          _Tool(
            Icons.account_balance_outlined,
            l10n.vatReturnTitle,
            PermissionRegistry.reportsViewFinancials,
            () => const VatReturnScreen(),
          ),
          _Tool(
            Icons.waterfall_chart_outlined,
            l10n.cashFlowTitle,
            PermissionRegistry.reportsViewFinancials,
            () => const CashFlowScreen(),
          ),
          _Tool(
            Icons.folder_zip_outlined,
            l10n.accountantExportTitle,
            PermissionRegistry.reportsViewFinancials,
            () => const AccountantExportScreen(),
          ),
        ],
      ),
    ];
    return ScreenAccessGate(
      screenType: AccountingToolsScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.accountingToolsTitle)),
        body: ResponsiveCenter(
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              for (final g in groups)
                if (g.$2.any((t) => AccessGuard.can(t.permission))) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
                    child: Text(
                      g.$1,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                  Card(
                    elevation: 0,
                    child: Column(
                      children: [
                        for (final t in g.$2)
                          if (AccessGuard.can(t.permission))
                            ListTile(
                              leading: Icon(t.icon),
                              title: Text(t.title),
                              trailing: Icon(AppIcons.chevronForward(context)),
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(builder: (_) => t.screen()),
                              ),
                            ),
                      ],
                    ),
                  ),
                ],
            ],
          ),
        ),
      ),
    );
  }
}
