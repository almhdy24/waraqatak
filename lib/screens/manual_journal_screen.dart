import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../services/accounting/chart_of_accounts_service.dart';
import '../services/accounting/ledger.dart';
import '../services/accounting/manual_journal_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/money_utils.dart';
import '../utils/number_input.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

/// S3-06: manual journal entries (post, list, reverse). Enforcement, period
/// lock, balance check and audit live in [ManualJournalService].
class ManualJournalScreen extends StatefulWidget {
  const ManualJournalScreen({super.key});

  @override
  State<ManualJournalScreen> createState() => _ManualJournalScreenState();
}

class _ManualJournalScreenState extends State<ManualJournalScreen> {
  List<ManualJournalRecord> _rows = const [];
  int _digits = 2;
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
      final rows = await ManualJournalService.list();
      final digits = await ManualJournalService.decimalDigits();
      if (!mounted) return;
      setState(() {
        _rows = rows;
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

  String _m(int minor) => FormatUtils.formatMoney(
    MoneyUtils.fromMinorUnits(minor, _digits),
    decimals: _digits,
  );

  Future<void> _reverse(ManualJournalRecord r) async {
    final l10n = AppLocalizations.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.reverseEntry),
        content: Text(l10n.reverseEntryConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.reverseEntry),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ManualJournalService.reverse(r.id);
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

  Future<void> _new() async {
    final posted = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const ManualEntryFormScreen()),
    );
    if (posted == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    return ScreenAccessGate(
      screenType: ManualJournalScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.manualJournal)),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _new,
          icon: const Icon(Icons.add),
          label: Text(l10n.newManualEntry),
        ),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : _rows.isEmpty
              ? Center(child: Text(l10n.noManualEntries))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                  children: [
                    for (final r in _rows)
                      Card(
                        elevation: 0,
                        child: ExpansionTile(
                          title: Text(l10n.systemMemo(r.memo)),
                          subtitle: Text(
                            [
                              FormatUtils.formatDate(r.date),
                              _m(r.totalMinor),
                              if (r.reversesId != null)
                                '${l10n.reversalOf} #${r.reversesId}',
                              if (r.reversedById != null) l10n.reversedLabel,
                            ].join(' · '),
                          ),
                          children: [
                            for (final l in r.lines)
                              ListTile(
                                dense: true,
                                title: Text(
                                  '${l.accountCode} ${l10n.accountName(l.accountCode)}',
                                ),
                                trailing: Text(
                                  l.debitMinor > 0
                                      ? '${l10n.debit} ${_m(l.debitMinor)}'
                                      : '${l10n.credit} ${_m(l.creditMinor)}',
                                  style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            if (r.reversesId == null && r.reversedById == null)
                              Align(
                                alignment: AlignmentDirectional.centerEnd,
                                child: TextButton.icon(
                                  icon: const Icon(Icons.undo),
                                  label: Text(l10n.reverseEntry),
                                  onPressed: () => _reverse(r),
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

class _LineCtl {
  String? account;
  final debit = TextEditingController();
  final credit = TextEditingController();
  void dispose() {
    debit.dispose();
    credit.dispose();
  }
}

/// Form of a new manual entry: date, memo, at least two lines.
class ManualEntryFormScreen extends StatefulWidget {
  const ManualEntryFormScreen({super.key});

  @override
  State<ManualEntryFormScreen> createState() => _ManualEntryFormScreenState();
}

class _ManualEntryFormScreenState extends State<ManualEntryFormScreen> {
  final _memo = TextEditingController();
  final _lines = [_LineCtl(), _LineCtl()];
  DateTime _date = DateTime.now();
  bool _saving = false;

  @override
  void dispose() {
    _memo.dispose();
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  List<ChartAccount> get _accounts => Accounts.chartRows
      .where(
        (a) =>
            a.isActive &&
            !ManualJournalService.controlAccounts.contains(a.code),
      )
      .toList();

  double _sum(TextEditingController Function(_LineCtl) f) =>
      _lines.fold(0.0, (s, l) => s + (NumberInput.parse(f(l).text) ?? 0));

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    setState(() => _saving = true);
    try {
      await ManualJournalService.post(
        date: _date,
        memo: _memo.text,
        lines: [
          for (final l in _lines)
            if (l.account != null)
              ManualLineInput(
                l.account!,
                debit: NumberInput.parse(l.debit.text) ?? 0,
                credit: NumberInput.parse(l.credit.text) ?? 0,
              ),
        ],
      );
      if (!mounted) return;
      AppSnackBar.show(
        context,
        l10n.operationSuccessful,
        severity: AppSnackBarSeverity.success,
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      AppSnackBar.show(
        context,
        ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n),
        severity: AppSnackBarSeverity.error,
      );
      setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final dr = _sum((l) => l.debit);
    final cr = _sum((l) => l.credit);
    return ScreenAccessGate(
      screenType: ManualEntryFormScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.newManualEntry)),
        body: ResponsiveCenter(
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.date),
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
              TextField(
                controller: _memo,
                decoration: InputDecoration(labelText: l10n.memoRequired),
              ),
              const SizedBox(height: 12),
              for (final l in _lines)
                Card(
                  elevation: 0,
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Column(
                      children: [
                        DropdownButtonFormField<String>(
                          initialValue: l.account,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: l10n.accountColumn,
                          ),
                          items: [
                            for (final a in _accounts)
                              DropdownMenuItem(
                                value: a.code,
                                child: Text(
                                  '${a.code} ${l10n.accountName(a.code)}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (v) => setState(() => l.account = v),
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: l.debit,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                decoration: InputDecoration(
                                  labelText: l10n.debit,
                                ),
                                onChanged: (_) => setState(() {}),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: l.credit,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                decoration: InputDecoration(
                                  labelText: l10n.credit,
                                ),
                                onChanged: (_) => setState(() {}),
                              ),
                            ),
                            if (_lines.length > 2)
                              IconButton(
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => setState(() {
                                  _lines.remove(l);
                                  l.dispose();
                                }),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  icon: const Icon(Icons.add),
                  label: Text(l10n.addLine),
                  onPressed: () => setState(() => _lines.add(_LineCtl())),
                ),
              ),
              ListTile(
                title: Text(l10n.total),
                subtitle: Text(
                  '${l10n.debit} ${FormatUtils.formatMoney(dr)} · '
                  '${l10n.credit} ${FormatUtils.formatMoney(cr)}',
                ),
                trailing: Icon(
                  (dr - cr).abs() < 0.0005 && dr > 0
                      ? Icons.check_circle
                      : Icons.error_outline,
                ),
              ),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(l10n.save),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
