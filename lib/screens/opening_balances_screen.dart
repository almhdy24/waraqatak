import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../models/contact.dart';
import '../services/accounting/opening_balance_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/number_input.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

/// S3-08: opening-balances wizard (customers, suppliers, cash/bank/wallets,
/// pointer to opening stock). Rules, period lock, idempotency and audit
/// live in [OpeningBalanceService].
class OpeningBalancesScreen extends StatefulWidget {
  const OpeningBalancesScreen({super.key});

  @override
  State<OpeningBalancesScreen> createState() => _OpeningBalancesScreenState();
}

class _OpeningBalancesScreenState extends State<OpeningBalancesScreen> {
  OpeningBalanceState? _state;
  String? _error;
  bool _loading = true;
  bool _saving = false;
  DateTime _date = DateTime.now();
  final _ctl = <String, TextEditingController>{};

  TextEditingController _c(String key) =>
      _ctl.putIfAbsent(key, TextEditingController.new);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _ctl.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final s = await OpeningBalanceService.load();
      if (!mounted) return;
      setState(() {
        _state = s;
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

  double _v(String key) => NumberInput.parse(_ctl[key]?.text ?? '') ?? 0;

  Map<int, double> _contacts(String prefix) => {
    for (final k in _ctl.keys)
      if (k.startsWith(prefix) && _v(k) != 0)
        int.parse(k.substring(prefix.length)): _v(k),
  };

  Map<String, double> get _money => {
    for (final k in _ctl.keys)
      if (k.startsWith('m') && _v(k) != 0) k.substring(1): _v(k),
  };

  double get _equityEffect =>
      _contacts('c').values.fold(0.0, (s, v) => s + v) -
      _contacts('s').values.fold(0.0, (s, v) => s + v) +
      _money.values.fold(0.0, (s, v) => s + v);

  Future<void> _post() async {
    final l10n = AppLocalizations.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.openingBalancesTitle),
        content: Text(l10n.openingPostConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.postAction),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _saving = true);
    try {
      await OpeningBalanceService.post(
        date: _date,
        receivables: _contacts('c'),
        payables: _contacts('s'),
        money: _money,
      );
      if (!mounted) return;
      for (final c in _ctl.values) {
        c.clear();
      }
      AppSnackBar.show(
        context,
        l10n.operationSuccessful,
        severity: AppSnackBarSeverity.success,
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      AppSnackBar.show(
        context,
        ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n),
        severity: AppSnackBarSeverity.error,
      );
    }
    if (mounted) setState(() => _saving = false);
  }

  Widget _field(String key, String label, String? posted) {
    final l10n = AppLocalizations.of(context);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      subtitle: posted == null
          ? null
          : Text('${l10n.openingAlreadyPosted} ($posted)'),
      trailing: SizedBox(
        width: 140,
        child: TextField(
          controller: _c(key),
          enabled: posted == null,
          keyboardType: const TextInputType.numberWithOptions(
            decimal: true,
            signed: true,
          ),
          textAlign: TextAlign.end,
          onChanged: (_) => setState(() {}),
        ),
      ),
    );
  }

  Widget _section(String title, List<Widget> children) => Card(
    elevation: 0,
    child: ExpansionTile(
      title: Text(title),
      initiallyExpanded: children.length <= 5,
      childrenPadding: const EdgeInsets.symmetric(horizontal: 12),
      children: children,
    ),
  );

  List<Widget> _parties(List<Contact> list, String prefix) => [
    for (final c in list)
      if (c.id != null)
        _field('$prefix${c.id}', c.name, _state!.contactsWithOpening[c.id]),
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final s = _state;
    return ScreenAccessGate(
      screenType: OpeningBalancesScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.openingBalancesTitle)),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null || s == null
              ? AppErrorState(message: _error ?? '', onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    Text(l10n.openingBalancesIntro),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.openingDate),
                      subtitle: Text(FormatUtils.formatDate(_date)),
                      trailing: const Icon(Icons.calendar_today_outlined),
                      onTap: () async {
                        final d = await showDatePicker(
                          context: context,
                          initialDate: _date,
                          firstDate: DateTime(2000),
                          lastDate: DateTime(2100),
                        );
                        if (d != null) setState(() => _date = d);
                      },
                    ),
                    _section(
                      l10n.openingReceivables,
                      _parties(s.customers, 'c'),
                    ),
                    _section(l10n.openingPayables, _parties(s.suppliers, 's')),
                    _section(l10n.openingMoney, [
                      for (final a in s.moneyAccounts)
                        _field(
                          'm${a.code}',
                          '${a.code} ${l10n.accountName(a.code)}',
                          s.accountsWithOpening.containsKey(a.code)
                              ? '#${s.accountsWithOpening[a.code]}'
                              : null,
                        ),
                    ]),
                    Card(
                      elevation: 0,
                      child: ListTile(
                        leading: const Icon(Icons.inventory_2_outlined),
                        title: Text(l10n.openingInventory),
                        subtitle: Text(
                          l10n.openingInventoryPointer(
                            s.openingStockCount,
                            FormatUtils.formatMoney(
                              s.openingStockValue,
                              decimals: s.decimalDigits,
                            ),
                          ),
                        ),
                      ),
                    ),
                    ListTile(
                      title: Text(l10n.openingEquityTotal),
                      trailing: Text(
                        FormatUtils.formatMoney(
                          _equityEffect,
                          decimals: s.decimalDigits,
                        ),
                      ),
                    ),
                    FilledButton(
                      onPressed: _saving ? null : _post,
                      child: Text(l10n.postAction),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
