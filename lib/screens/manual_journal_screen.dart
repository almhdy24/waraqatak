import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../services/accounting/chart_of_accounts_service.dart';
import '../services/accounting/ledger.dart';
import '../services/accounting/manual_journal_service.dart';
import '../utils/arabic_search_utils.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/money_utils.dart';
import '../utils/number_input.dart';
import '../widgets/app_empty_state.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/amount_field.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/app_date_picker.dart';
import '../widgets/app_confirm_dialog.dart';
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
    // UX-1 X-11: the shared confirm dialog (a reversal cannot be undone).
    final ok = await AppConfirmDialog.show(
      context,
      title: l10n.reverseEntry,
      message: l10n.reverseEntryConfirm,
      confirmLabel: l10n.reverseEntry,
      isDestructive: true,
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
              ? AppEmptyState(
                  icon: Icons.menu_book_outlined,
                  title: l10n.noManualEntries,
                  actionLabel: l10n.newManualEntry,
                  onAction: _new,
                )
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

  void _fillDifference(double dr, double cr) {
    final diff = (dr - cr).abs();
    if (diff == 0) return;
    // Debits exceed credits -> the missing amount is a credit, and back.
    final needCredit = dr > cr;
    var line = _lines.last;
    final other = needCredit ? line.debit : line.credit;
    if ((NumberInput.parse(other.text) ?? 0) != 0) {
      line = _LineCtl();
      _lines.add(line);
    }
    final target = needCredit ? line.credit : line.debit;
    final current = NumberInput.parse(target.text) ?? 0;
    target.text = NumberInput.formatForInput(current + diff, maxDecimals: 4);
    setState(() {});
  }

  Future<void> _pickAccount(_LineCtl line) async {
    final l10n = AppLocalizations.of(context);
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _AccountPickerSheet(
        accounts: _accounts,
        nameOf: l10n.accountName,
        hint: l10n.search,
      ),
    );
    if (picked != null && mounted) setState(() => line.account = picked);
  }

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
    // The service still validates; this only keeps Save off until it would
    // pass the balance rule.
    final balanced = dr > 0 && (dr - cr).abs() < 0.0005;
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
                  final d = await AppDatePicker.show(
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
                        // UX-1 AC-03: searchable account (code or name).
                        InkWell(
                          key: ValueKey('mj_account_${_lines.indexOf(l)}'),
                          onTap: () => _pickAccount(l),
                          child: InputDecorator(
                            decoration: InputDecoration(
                              labelText: l10n.accountColumn,
                              suffixIcon: const Icon(Icons.search),
                            ),
                            isEmpty: l.account == null,
                            child: Text(
                              l.account == null
                                  ? ''
                                  : '${l.account} ${l10n.accountName(l.account!)}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: AmountField(
                                controller: l.debit,
                                decoration: InputDecoration(
                                  labelText: l10n.debit,
                                ),
                                onChanged: (_) => setState(() {}),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: AmountField(
                                controller: l.credit,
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
                  balanced ? Icons.check_circle : Icons.error_outline,
                  color: balanced ? null : Theme.of(context).colorScheme.error,
                ),
              ),
              // UX-1 AC-03: the difference in words, and one tap to put it
              // on the last line.
              if (!balanced && (dr > 0 || cr > 0))
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.journalDifference(
                            FormatUtils.formatMoney((dr - cr).abs()),
                          ),
                          key: const ValueKey('mj_difference'),
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('mj_fill_difference'),
                        onPressed: () => _fillDifference(dr, cr),
                        child: Text(l10n.fillDifference),
                      ),
                    ],
                  ),
                ),
              FilledButton(
                key: const ValueKey('mj_save'),
                onPressed: _saving || !balanced ? null : _save,
                child: Text(l10n.save),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// UX-1 AC-03: account list filtered by code or name as you type.
class _AccountPickerSheet extends StatefulWidget {
  final List<ChartAccount> accounts;
  final String Function(String code) nameOf;
  final String hint;
  const _AccountPickerSheet({
    required this.accounts,
    required this.nameOf,
    required this.hint,
  });

  @override
  State<_AccountPickerSheet> createState() => _AccountPickerSheetState();
}

class _AccountPickerSheetState extends State<_AccountPickerSheet> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final q = ArabicSearchUtils.normalize(_q.trim());
    final rows = widget.accounts.where((a) {
      if (q.isEmpty) return true;
      return a.code.contains(q) ||
          ArabicSearchUtils.normalize(widget.nameOf(a.code)).contains(q);
    }).toList();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                key: const ValueKey('mj_account_search'),
                autofocus: true,
                decoration: InputDecoration(
                  hintText: widget.hint,
                  prefixIcon: const Icon(Icons.search),
                ),
                onChanged: (v) => setState(() => _q = v),
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: rows.length,
                itemBuilder: (context, i) {
                  final a = rows[i];
                  return ListTile(
                    key: ValueKey('mj_account_option_${a.code}'),
                    leading: Text(a.code),
                    title: Text(widget.nameOf(a.code)),
                    onTap: () => Navigator.pop(context, a.code),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
