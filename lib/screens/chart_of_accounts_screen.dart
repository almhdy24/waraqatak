import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../services/accounting/chart_of_accounts_service.dart';
import '../services/accounting/ledger.dart';
import '../utils/error_utils.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

/// S3-02: chart of accounts management. System accounts are listed
/// read-only; user accounts (`is_system = 0`) can be added, renamed,
/// deactivated, or deleted while unused. Every change is enforced and
/// audited in [ChartOfAccountsService] (`accounts.manage`).
class ChartOfAccountsScreen extends StatefulWidget {
  const ChartOfAccountsScreen({super.key});

  @override
  State<ChartOfAccountsScreen> createState() => _ChartOfAccountsScreenState();
}

class _ChartOfAccountsScreenState extends State<ChartOfAccountsScreen> {
  List<ChartAccount> _rows = const [];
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
      final rows = await ChartOfAccountsService.load();
      if (!mounted) return;
      setState(() {
        _rows = rows;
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

  String _typeName(AccountType t, AppLocalizations l10n) => switch (t) {
    AccountType.asset => l10n.assetsSection,
    AccountType.liability => l10n.liabilitiesSection,
    AccountType.equity => l10n.equitySection,
    AccountType.revenue => l10n.revenueSection,
    AccountType.expense => l10n.expensesSection,
  };

  Future<void> _run(Future<void> Function() action) async {
    final l10n = AppLocalizations.of(context);
    try {
      await action();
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

  Future<void> _add() async {
    final l10n = AppLocalizations.of(context);
    final code = TextEditingController();
    final ar = TextEditingController();
    final en = TextEditingController();
    final parent = TextEditingController();
    var type = AccountType.expense;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(l10n.addAccount),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<AccountType>(
                  initialValue: type,
                  decoration: InputDecoration(labelText: l10n.accountTypeLabel),
                  items: [
                    for (final t in AccountType.values)
                      DropdownMenuItem(
                        value: t,
                        child: Text(_typeName(t, l10n)),
                      ),
                  ],
                  onChanged: (v) => setD(() => type = v ?? type),
                ),
                TextField(
                  controller: code,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: l10n.accountCode,
                    helperText: () {
                      final (lo, hi) = ChartOfAccountsService.codeRange(type);
                      return '$lo - $hi';
                    }(),
                  ),
                ),
                TextField(
                  controller: ar,
                  decoration: InputDecoration(labelText: l10n.accountNameAr),
                ),
                TextField(
                  controller: en,
                  decoration: InputDecoration(labelText: l10n.accountNameEn),
                ),
                TextField(
                  controller: parent,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: l10n.parentAccountCode,
                  ),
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
    final v = (code.text, ar.text, en.text, parent.text);
    for (final c in [code, ar, en, parent]) {
      c.dispose();
    }
    if (ok != true || !mounted) return;
    await _run(
      () => ChartOfAccountsService.addAccount(
        code: v.$1,
        nameAr: v.$2,
        nameEn: v.$3,
        type: type,
        parent: v.$4,
      ),
    );
  }

  Future<void> _edit(ChartAccount a) async {
    final l10n = AppLocalizations.of(context);
    final ar = TextEditingController(text: a.nameAr);
    final en = TextEditingController(text: a.nameEn);
    var active = a.isActive;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text('${l10n.editAccount} ${a.code}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: ar,
                  decoration: InputDecoration(labelText: l10n.accountNameAr),
                ),
                TextField(
                  controller: en,
                  decoration: InputDecoration(labelText: l10n.accountNameEn),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.accountActiveLabel),
                  value: active,
                  onChanged: (v) => setD(() => active = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'delete'),
              child: Text(
                l10n.delete,
                style: TextStyle(color: Theme.of(ctx).colorScheme.error),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'save'),
              child: Text(l10n.save),
            ),
          ],
        ),
      ),
    );
    final names = (ar.text, en.text);
    ar.dispose();
    en.dispose();
    if (!mounted || result == null) return;
    if (result == 'delete') {
      await _run(() => ChartOfAccountsService.deleteAccount(a.code));
      return;
    }
    await _run(() async {
      if (names.$1.trim() != a.nameAr || names.$2.trim() != a.nameEn) {
        await ChartOfAccountsService.renameAccount(
          a.code,
          nameAr: names.$1,
          nameEn: names.$2,
        );
      }
      if (active != a.isActive) {
        await ChartOfAccountsService.setAccountActive(a.code, active: active);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    return ScreenAccessGate(
      screenType: ChartOfAccountsScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.manageAccounts), centerTitle: true),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _loading ? null : _add,
          icon: const Icon(Icons.add),
          label: Text(l10n.addAccount),
        ),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 88),
                  children: [
                    for (final a in _rows)
                      ListTile(
                        leading: Text(
                          a.code,
                          style: TextStyle(
                            color: scheme.primary,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        title: Text(
                          a.isSystem
                              ? l10n.accountName(a.code)
                              : a.name(l10n.isArabic),
                          style: a.isActive
                              ? null
                              : TextStyle(color: scheme.outline),
                        ),
                        subtitle: Text(
                          [
                            _typeName(a.type, l10n),
                            if (a.isSystem) l10n.systemAccountBadge,
                            if (!a.isActive) l10n.inactive,
                          ].join(' · '),
                        ),
                        trailing: a.isSystem
                            ? const Icon(Icons.lock_outline, size: 18)
                            : const Icon(Icons.edit_outlined, size: 18),
                        onTap: a.isSystem ? null : () => _edit(a),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
