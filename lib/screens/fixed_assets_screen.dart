import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../services/accounting/chart_of_accounts_service.dart';
import '../services/accounting/fixed_asset_service.dart';
import '../services/accounting/ledger.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/money_utils.dart';
import '../utils/number_input.dart';
import '../widgets/app_empty_state.dart';
import '../widgets/app_date_picker.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/amount_field.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';
import '../sync/sync_service.dart';
import '../widgets/sync_widgets.dart';

/// S3-12: fixed-asset register (register, monthly depreciation, dispose,
/// void). Rules, period lock, posting and audit live in
/// [FixedAssetService].
class FixedAssetsScreen extends StatefulWidget {
  const FixedAssetsScreen({super.key});

  @override
  State<FixedAssetsScreen> createState() => _FixedAssetsScreenState();
}

class _FixedAssetsScreenState extends State<FixedAssetsScreen> {
  /// Linked non-admin devices may only read this (sync contract 5.6).
  bool get _readOnly => !SyncService.instance.canWriteAdminOnly;

  List<FixedAsset>? _assets;
  int _digits = 2;
  String? _error;
  bool _loading = true;
  bool _busy = false;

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
      final list = await FixedAssetService.list();
      final digits = await FixedAssetService.decimalDigits();
      if (!mounted) return;
      setState(() {
        _assets = list;
        _digits = digits;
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

  String _money(int minor) => FormatUtils.formatMoney(
    MoneyUtils.fromMinorUnits(minor, _digits),
    decimals: _digits,
  );

  Future<void> _run(Future<String?> Function() action) async {
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      final msg = await action();
      if (mounted) {
        AppSnackBar.show(
          context,
          msg ?? l10n.operationSuccessful,
          severity: AppSnackBarSeverity.success,
        );
      }
      await _load();
    } catch (e) {
      if (mounted) {
        AppSnackBar.show(
          context,
          ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n),
          severity: AppSnackBarSeverity.error,
        );
      }
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<DateTime?> _pickDate(DateTime initial) => AppDatePicker.show(
    context: context,
    initialDate: initial,
    firstDate: DateTime(2000),
    lastDate: DateTime(2100),
  );

  Future<void> _depreciate() async {
    final l10n = AppLocalizations.of(context);
    final now = DateTime.now();
    final d = await _pickDate(DateTime(now.year, now.month, 0));
    if (d == null || !mounted) return;
    await _run(() async {
      final r = await FixedAssetService.depreciate(through: d);
      return l10n.depreciationPosted(r.entries, _money(r.totalMinor));
    });
  }

  Future<void> _register() async {
    final input = await showDialog<_AssetInput>(
      context: context,
      builder: (_) => const _AssetDialog(),
    );
    if (input == null || !mounted) return;
    await _run(() async {
      await FixedAssetService.register(
        name: input.name,
        acquisitionDate: input.date,
        cost: input.cost,
        salvage: input.salvage,
        usefulLifeMonths: input.life,
        fundingAccount: input.account,
        notes: input.notes,
      );
      return null;
    });
  }

  Future<void> _dispose(FixedAsset a) async {
    final input = await showDialog<_DisposalInput>(
      context: context,
      builder: (_) => const _DisposalDialog(),
    );
    if (input == null || !mounted) return;
    await _run(() async {
      await FixedAssetService.dispose(
        a.id,
        date: input.date,
        proceeds: input.proceeds,
        proceedsAccount: input.account,
      );
      return null;
    });
  }

  Future<void> _void(FixedAsset a) async {
    final l10n = AppLocalizations.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.voidAsset),
        content: Text(l10n.voidAssetConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.confirm),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run(() async {
      await FixedAssetService.voidAsset(a.id);
      return null;
    });
  }

  Widget _tile(FixedAsset a) {
    final l10n = AppLocalizations.of(context);
    return Card(
      elevation: 0,
      child: ListTile(
        title: Text(a.name),
        subtitle: Text(
          [
            '${l10n.acquisitionDate}: ${FormatUtils.formatDate(a.acquisitionDate)}',
            '${l10n.assetCost}: ${_money(a.costMinor)}',
            '${l10n.accumulatedDepreciation}: ${_money(a.accumulatedMinor)}',
            '${l10n.bookValue}: ${_money(a.bookValueMinor)}',
            l10n.assetMonthsProgress(a.monthsDepreciated, a.usefulLifeMonths),
            '${l10n.status}: ${l10n.assetStatusLabel(a.status)}',
          ].join('\n'),
        ),
        isThreeLine: true,
        trailing: !a.isActive || _busy || _readOnly
            ? null
            : PopupMenuButton<String>(
                onSelected: (v) => v == 'dispose' ? _dispose(a) : _void(a),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'dispose',
                    child: Text(l10n.disposeAsset),
                  ),
                  if (a.monthsDepreciated == 0)
                    PopupMenuItem(value: 'void', child: Text(l10n.voidAsset)),
                ],
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final assets = _assets;
    return ScreenAccessGate(
      screenType: FixedAssetsScreen,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.fixedAssetsTitle),
          actions: [
            IconButton(
              tooltip: l10n.runDepreciation,
              icon: const Icon(Icons.trending_down),
              onPressed: _readOnly || _busy || _loading ? null : _depreciate,
            ),
          ],
        ),
        floatingActionButton: _readOnly
            ? null
            : FloatingActionButton.extended(
          onPressed: _busy || _loading ? null : _register,
          icon: const Icon(Icons.add),
          label: Text(l10n.newFixedAsset),
        ),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null || assets == null
              ? AppErrorState(message: _error ?? '', onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                  children: [
                    if (_readOnly) const SyncReadOnlyBanner(),
                    Text(l10n.fixedAssetsIntro),
                    const SizedBox(height: 8),
                    if (assets.isEmpty)
                      AppEmptyState(
                        icon: Icons.domain_outlined,
                        title: l10n.noFixedAssets,
                        actionLabel: l10n.newFixedAsset,
                        onAction: _readOnly || _busy || _loading ? null : _register,
                      ),
                    for (final a in assets) _tile(a),
                  ],
                ),
        ),
      ),
    );
  }
}

class _AssetInput {
  final String name;
  final DateTime date;
  final double cost;
  final double salvage;
  final int life;
  final String account;
  final String? notes;
  const _AssetInput(
    this.name,
    this.date,
    this.cost,
    this.salvage,
    this.life,
    this.account,
    this.notes,
  );
}

class _AssetDialog extends StatefulWidget {
  const _AssetDialog();

  @override
  State<_AssetDialog> createState() => _AssetDialogState();
}

class _AssetDialogState extends State<_AssetDialog> {
  final _name = TextEditingController();
  final _cost = TextEditingController();
  final _salvage = TextEditingController();
  final _life = TextEditingController();
  final _notes = TextEditingController();
  DateTime _date = DateTime.now();
  String? _account;

  @override
  void dispose() {
    for (final c in [_name, _cost, _salvage, _life, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final accounts = FixedAssetService.fundingAccounts();
    return AlertDialog(
      title: Text(l10n.newFixedAsset),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              decoration: InputDecoration(labelText: l10n.assetName),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.acquisitionDate),
              subtitle: Text(FormatUtils.formatDate(_date)),
              trailing: const Icon(Icons.calendar_today_outlined),
              onTap: () async {
                final d = await AppDatePicker.show(
                  context: context,
                  initialDate: _date,
                  firstDate: DateTime(2000),
                  lastDate: DateTime(2100),
                );
                if (d != null) setState(() => _date = d);
              },
            ),
            AmountField(
              controller: _cost,
              decoration: InputDecoration(labelText: l10n.assetCost),
            ),
            AmountField(
              controller: _salvage,
              decoration: InputDecoration(labelText: l10n.salvageValue),
            ),
            TextField(
              controller: _life,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: l10n.usefulLifeMonths),
            ),
            DropdownButtonFormField<String>(
              initialValue: _account,
              isExpanded: true,
              decoration: InputDecoration(labelText: l10n.fundingAccount),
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
              onChanged: (v) => setState(() => _account = v),
            ),
            TextField(
              controller: _notes,
              decoration: InputDecoration(labelText: l10n.notes),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _account == null
              ? null
              : () => Navigator.pop(
                  context,
                  _AssetInput(
                    _name.text,
                    _date,
                    NumberInput.parse(_cost.text) ?? 0,
                    NumberInput.parse(_salvage.text) ?? 0,
                    (NumberInput.parse(_life.text) ?? 0).toInt(),
                    _account!,
                    _notes.text,
                  ),
                ),
          child: Text(l10n.save),
        ),
      ],
    );
  }
}

class _DisposalInput {
  final DateTime date;
  final double proceeds;
  final String? account;
  const _DisposalInput(this.date, this.proceeds, this.account);
}

class _DisposalDialog extends StatefulWidget {
  const _DisposalDialog();

  @override
  State<_DisposalDialog> createState() => _DisposalDialogState();
}

class _DisposalDialogState extends State<_DisposalDialog> {
  final _proceeds = TextEditingController();
  DateTime _date = DateTime.now();
  String? _account = Accounts.cash.code;

  @override
  void dispose() {
    _proceeds.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final accounts = FixedAssetService.proceedsAccounts();
    if (!accounts.any((a) => a.code == _account)) _account = null;
    return AlertDialog(
      title: Text(l10n.disposeAsset),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l10n.disposeAssetConfirm),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.disposalDate),
              subtitle: Text(FormatUtils.formatDate(_date)),
              trailing: const Icon(Icons.calendar_today_outlined),
              onTap: () async {
                final d = await AppDatePicker.show(
                  context: context,
                  initialDate: _date,
                  firstDate: DateTime(2000),
                  lastDate: DateTime(2100),
                );
                if (d != null) setState(() => _date = d);
              },
            ),
            AmountField(
              controller: _proceeds,
              decoration: InputDecoration(labelText: l10n.disposalProceeds),
            ),
            DropdownButtonFormField<String>(
              initialValue: _account,
              isExpanded: true,
              decoration: InputDecoration(labelText: l10n.proceedsAccount),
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
              onChanged: (v) => setState(() => _account = v),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            _DisposalInput(
              _date,
              NumberInput.parse(_proceeds.text) ?? 0,
              _account,
            ),
          ),
          child: Text(l10n.confirm),
        ),
      ],
    );
  }
}
