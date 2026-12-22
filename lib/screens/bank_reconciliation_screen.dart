import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../services/accounting/bank_reconciliation_service.dart';
import '../services/accounting/chart_of_accounts_service.dart';
import '../services/accounting/ledger.dart';
import '../services/csv_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/money_utils.dart';
import '../utils/number_input.dart';
import '../widgets/app_date_picker.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/amount_field.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';
import '../sync/sync_service.dart';
import '../widgets/sync_widgets.dart';

/// S3-04: reconciliations of one cash/bank/wallet account against its
/// statements. Enforcement and audit live in [BankReconciliationService].
class BankReconciliationScreen extends StatefulWidget {
  const BankReconciliationScreen({super.key});

  @override
  State<BankReconciliationScreen> createState() =>
      _BankReconciliationScreenState();
}

class _BankReconciliationScreenState extends State<BankReconciliationScreen> {
  /// Linked non-admin devices may only read this (sync contract 5.6).
  bool get _readOnly => !SyncService.instance.canWriteAdminOnly;

  List<ChartAccount> _accounts = const [];
  String? _account;
  List<ReconciliationSession> _sessions = const [];
  bool _loading = true;
  String? _error;
  int _digits = 2;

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
      final accounts = BankReconciliationService.eligibleAccounts();
      final account =
          _account ?? (accounts.isEmpty ? null : accounts.first.code);
      final sessions = account == null
          ? const <ReconciliationSession>[]
          : await BankReconciliationService.sessions(account);
      final digits = await BankReconciliationService.decimalDigits();
      if (!mounted) return;
      setState(() {
        _digits = digits;
        _accounts = accounts;
        _account = account;
        _sessions = sessions;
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

  Future<void> _new() async {
    final l10n = AppLocalizations.of(context);
    final account = _account;
    if (account == null) return;
    final first = _sessions.every((s) => s.isOpen);
    final balance = TextEditingController();
    final opening = TextEditingController();
    var date = DateTime.now();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(l10n.newReconciliation),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.statementDate),
                  subtitle: Text(FormatUtils.formatDate(date)),
                  trailing: const Icon(Icons.calendar_today_outlined),
                  onTap: () async {
                    final d = await AppDatePicker.show(
                      context: ctx,
                      initialDate: date,
                      firstDate: DateTime(2000),
                      lastDate: DateTime(2100),
                    );
                    if (d != null) setD(() => date = d);
                  },
                ),
                if (first)
                  AmountField(
                    controller: opening,
                    allowNegative: true,
                    decoration: InputDecoration(
                      labelText: l10n.statementOpeningBalance,
                    ),
                  ),
                AmountField(
                  controller: balance,
                  allowNegative: true,
                  decoration: InputDecoration(
                    labelText: l10n.statementClosingBalance,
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
    if (ok != true || !mounted) return;
    final st = NumberInput.parse(balance.text);
    if (st == null) {
      AppSnackBar.show(
        context,
        l10n.reconciliationErrorMessage(ReconciliationException.invalidAmount),
        severity: AppSnackBarSeverity.error,
      );
      return;
    }
    try {
      final id = await BankReconciliationService.startSession(
        accountCode: account,
        statementDate: date,
        statementBalance: st,
        openingBalance: NumberInput.parse(opening.text) ?? 0,
      );
      if (!mounted) return;
      await _openSession(id);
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

  Future<void> _openSession(int id) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ReconciliationSessionScreen(id: id)),
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final isAr = Localizations.localeOf(context).languageCode == 'ar';
    return ScreenAccessGate(
      screenType: BankReconciliationScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.bankReconciliation)),
        floatingActionButton: _account == null || _readOnly
            ? null
            : FloatingActionButton.extended(
                onPressed: _new,
                icon: const Icon(Icons.add),
                label: Text(l10n.newReconciliation),
              ),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    if (_readOnly) const SyncReadOnlyBanner(),
                    DropdownButtonFormField<String>(
                      initialValue: _account,
                      decoration: InputDecoration(
                        labelText: l10n.accountColumn,
                      ),
                      items: [
                        for (final a in _accounts)
                          DropdownMenuItem(
                            value: a.code,
                            child: Text('${a.code} ${a.name(isAr)}'),
                          ),
                      ],
                      onChanged: (v) {
                        _account = v;
                        _load();
                      },
                    ),
                    const SizedBox(height: 12),
                    if (_sessions.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          l10n.noReconciliations,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    for (final s in _sessions)
                      Card(
                        elevation: 0,
                        child: ListTile(
                          leading: Icon(
                            s.isOpen
                                ? Icons.pending_actions_outlined
                                : Icons.verified_outlined,
                          ),
                          title: Text(FormatUtils.formatDate(s.statementDate)),
                          subtitle: Text(
                            s.isOpen
                                ? l10n.reconciliationOpen
                                : l10n.reconciliationFinalized,
                          ),
                          trailing: Text(
                            FormatUtils.formatMoney(
                              MoneyUtils.fromMinorUnits(
                                s.statementMinor,
                                _digits,
                              ),
                              decimals: _digits,
                            ),
                          ),
                          onTap: () => _openSession(s.id),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// One reconciliation: statement lines, book transactions to tick,
/// figures, finalize / reopen.
class ReconciliationSessionScreen extends StatefulWidget {
  final int id;
  const ReconciliationSessionScreen({super.key, required this.id});

  @override
  State<ReconciliationSessionScreen> createState() =>
      _ReconciliationSessionScreenState();
}

class _ReconciliationSessionScreenState
    extends State<ReconciliationSessionScreen> {
  /// Linked non-admin devices may only read this (sync contract 5.6).
  bool get _readOnly => !SyncService.instance.canWriteAdminOnly;

  ReconciliationView? _view;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final v = await BankReconciliationService.load(widget.id);
      if (!mounted) return;
      setState(() {
        _view = v;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _error = ErrorUtils.getFriendlyErrorMessage(
          e,
          l10n: AppLocalizations.of(context),
        ),
      );
    }
  }

  Future<void> _run(
    Future<void> Function() action, {
    bool toast = false,
  }) async {
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      await action();
      if (mounted && toast) {
        AppSnackBar.show(
          context,
          l10n.operationSuccessful,
          severity: AppSnackBarSeverity.success,
        );
      }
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
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _addLine() async {
    final l10n = AppLocalizations.of(context);
    final amount = TextEditingController();
    final ref = TextEditingController();
    var date = _view?.session.statementDate ?? DateTime.now();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(l10n.addStatementLine),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.date),
                subtitle: Text(FormatUtils.formatDate(date)),
                onTap: () async {
                  final d = await AppDatePicker.show(
                    context: ctx,
                    initialDate: date,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (d != null) setD(() => date = d);
                },
              ),
              AmountField(
                controller: amount,
                allowNegative: true,
                decoration: InputDecoration(labelText: l10n.amount),
              ),
              TextField(
                controller: ref,
                decoration: InputDecoration(labelText: l10n.paymentReference),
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
    if (ok != true || !mounted) return;
    final v = NumberInput.parse(amount.text);
    await _run(() async {
      if (v == null) {
        throw const ReconciliationException(
          ReconciliationException.invalidAmount,
        );
      }
      await BankReconciliationService.addStatementLine(
        widget.id,
        date: date,
        amount: v,
        reference: ref.text,
      );
    });
  }

  /// UX-1 AC-04: delete at once, offer Undo (re-adds the same line; the
  /// session is still open, and statement lines are not ledger rows).
  Future<void> _deleteLine(StatementLine line, ReconciliationView v) async {
    final l10n = AppLocalizations.of(context);
    var deleted = false;
    await _run(() async {
      await BankReconciliationService.deleteStatementLine(widget.id, line.id);
      deleted = true;
    });
    if (!deleted || !mounted) return;
    AppSnackBar.showUndo(
      context,
      l10n.statementLineDeleted,
      actionLabel: l10n.undo,
      onUndo: () => _run(
        () => BankReconciliationService.addStatementLine(
          widget.id,
          date: line.date,
          amount: v.money(line.amountMinor),
          reference: line.reference,
        ),
      ),
    );
  }

  Future<void> _importCsv() async {
    final l10n = AppLocalizations.of(context);
    final file = await FilePicker.pickFile(type: FileType.any);
    if (file == null || !mounted) return;
    await _run(() async {
      final text = CsvService.decodeCsvBytes(await file.readAsBytes());
      final (imported, skipped) =
          await BankReconciliationService.importStatementCsv(widget.id, text);
      if (mounted) {
        AppSnackBar.show(
          context,
          l10n.statementImported(imported, skipped),
          severity: AppSnackBarSeverity.success,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final v = _view;
    return ScreenAccessGate(
      screenType: ReconciliationSessionScreen,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.bankReconciliation),
          actions: [
            if (v != null && v.session.isOpen && !_readOnly) ...[
              IconButton(
                tooltip: l10n.importStatementCsv,
                icon: const Icon(Icons.upload_file_outlined),
                onPressed: _busy ? null : _importCsv,
              ),
              IconButton(
                tooltip: l10n.addStatementLine,
                icon: const Icon(Icons.playlist_add),
                onPressed: _busy ? null : _addLine,
              ),
            ],
          ],
        ),
        body: ResponsiveCenter(
          maxWidth: 1200,
          child: _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : v == null
              ? const AppLoadingView()
              : _body(context, l10n, scheme, v),
        ),
      ),
    );
  }

  Widget _body(
    BuildContext context,
    AppLocalizations l10n,
    ColorScheme scheme,
    ReconciliationView v,
  ) {
    final digits = v.decimalDigits;
    String m(int minor) =>
        FormatUtils.formatMoney(v.money(minor), decimals: digits);
    Widget row(String label, int minor, {bool bold = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Text(
            m(minor),
            style: TextStyle(
              fontWeight: bold ? FontWeight.bold : FontWeight.normal,
              color: bold && minor != 0 ? scheme.error : null,
            ),
          ),
        ],
      ),
    );
    final changed = v.changedKeys;
    final open = v.session.isOpen;
    final summary = Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${v.session.accountCode} · '
              '${l10n.statementDate}: '
              '${FormatUtils.formatDate(v.session.statementDate)} · '
              '${open ? l10n.reconciliationOpen : l10n.reconciliationFinalized}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const Divider(),
            row(l10n.statementOpeningBalance, v.session.openingMinor),
            row(l10n.statementClosingBalance, v.session.statementMinor),
            row(l10n.clearedBalance, v.clearedMinor),
            row(l10n.reconciliationDifference, v.differenceMinor, bold: true),
            row(l10n.bookBalance, v.bookMinor),
            row(l10n.bookVsStatementDifference, v.bookVsStatementMinor),
            row(l10n.statementLinesTotal, v.statementLinesTotalMinor),
          ],
        ),
      ),
    );
    final action = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: open
          ? FilledButton.icon(
              icon: const Icon(Icons.verified_outlined),
              label: Text(l10n.finalizeReconciliation),
              onPressed: _readOnly || _busy || v.differenceMinor != 0
                  ? null
                  : () => _run(
                      () => BankReconciliationService.finalize(widget.id),
                      toast: true,
                    ),
            )
          : OutlinedButton.icon(
              icon: const Icon(Icons.lock_open_outlined),
              label: Text(l10n.reopenReconciliation),
              onPressed: _readOnly || _busy
                  ? null
                  : () => _run(
                      () => BankReconciliationService.reopen(widget.id),
                      toast: true,
                    ),
            ),
    );
    final lineTiles = <Widget>[
      Text(l10n.statementLines, style: Theme.of(context).textTheme.titleSmall),
      if (open)
        Text(
          l10n.statementCsvHint,
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
      for (final line in v.lines)
        ListTile(
          dense: true,
          title: Text(line.reference ?? '—'),
          subtitle: Text(FormatUtils.formatDate(line.date)),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(m(line.amountMinor)),
              if (open)
                IconButton(
                  key: ValueKey('recon_delete_line_${line.id}'),
                  tooltip: l10n.delete,
                  icon: const Icon(Icons.delete_outline),
                  onPressed: _readOnly || _busy ? null : () => _deleteLine(line, v),
                ),
            ],
          ),
        ),
    ];
    final txTiles = <Widget>[
      Text(
        l10n.bookTransactions,
        style: Theme.of(context).textTheme.titleSmall,
      ),
      for (final t in v.transactions)
        CheckboxListTile(
          dense: true,
          value: v.ticked.containsKey(t.key),
          onChanged: !open || _busy || _readOnly
              ? null
              : (on) => _run(
                  () => BankReconciliationService.setReconciled(
                    widget.id,
                    t,
                    reconciled: on == true,
                  ),
                ),
          title: Text(t.label.isEmpty ? '—' : t.label),
          subtitle: Text(
            changed.contains(t.key)
                ? '${FormatUtils.formatDate(t.date)} · ${l10n.itemChanged}'
                : FormatUtils.formatDate(t.date),
          ),
          secondary: Text(m(t.amountMinor)),
        ),
    ];
    // UX-1 AC-04: the running difference stays visible while ticking.
    final differenceBar = Material(
      key: const ValueKey('recon_difference_bar'),
      color: scheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: row(
          l10n.reconciliationDifference,
          v.differenceMinor,
          bold: true,
        ),
      ),
    );
    const pad = EdgeInsets.all(12);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= Breakpoints.masterDetail) {
          // Statement and book side by side.
          return Column(
            children: [
              differenceBar,
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: ListView(
                        key: const ValueKey('recon_statement_pane'),
                        padding: pad,
                        children: [if (_readOnly) const SyncReadOnlyBanner(), summary, action, ...lineTiles],
                      ),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: ListView(
                        key: const ValueKey('recon_book_pane'),
                        padding: pad,
                        children: txTiles,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        }
        return DefaultTabController(
          length: 2,
          child: Column(
            children: [
              differenceBar,
              TabBar(
                tabs: [
                  Tab(text: l10n.statementLines),
                  Tab(text: l10n.bookTransactions),
                ],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    ListView(
                      padding: pad,
                      children: [if (_readOnly) const SyncReadOnlyBanner(), summary, action, ...lineTiles],
                    ),
                    ListView(padding: pad, children: txTiles),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
