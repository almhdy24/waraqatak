import 'package:flutter/material.dart';
import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/cash_shift.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/number_input.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/amount_field.dart';
import '../widgets/app_design_tokens.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/app_status_colors.dart';
import '../widgets/responsive.dart';

/// S2-08: open/close the current user's cash shift and list shifts (own, or
/// all with `shifts.view_all`). The difference is reporting only.
class CashShiftScreen extends StatefulWidget {
  const CashShiftScreen({super.key});

  @override
  State<CashShiftScreen> createState() => _CashShiftScreenState();
}

class _CashShiftScreenState extends State<CashShiftScreen> {
  CashShift? _open;
  CashShiftTotals? _openTotals;
  List<CashShift> _shifts = const [];
  bool _loading = true;
  bool _busy = false;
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
      final db = DatabaseHelper.instance;
      final open = await db.getOpenCashShift();
      final totals = open == null
          ? null
          : await db.computeCashShiftTotals(open.id);
      final shifts = await db.getCashShifts();
      if (!mounted) return;
      setState(() {
        _open = open;
        _openTotals = totals;
        _shifts = shifts;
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

  Future<({double amount, String note})?> _askAmount({
    required String title,
    required String label,
    Widget? header,
  }) async {
    final l10n = AppLocalizations.of(context);
    final amountCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (header != null) header,
              AmountField(
                controller: amountCtrl,
                autofocus: true,
                decoration: InputDecoration(labelText: label),
              ),
              const SizedBox(height: AppDesignTokens.space12),
              TextField(
                controller: noteCtrl,
                decoration: InputDecoration(labelText: l10n.notes),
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
    );
    final amount = NumberInput.parse(amountCtrl.text);
    final note = noteCtrl.text;
    amountCtrl.dispose();
    noteCtrl.dispose();
    if (ok != true) return null;
    return (amount: amount ?? -1, note: note);
  }

  Future<void> _run(Future<void> Function() action) async {
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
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
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await _load();
  }

  Future<void> _openShift() async {
    final l10n = AppLocalizations.of(context);
    final r = await _askAmount(
      title: l10n.openShift,
      label: l10n.shiftOpeningCash,
    );
    if (r == null || !mounted) return;
    await _run(
      () => DatabaseHelper.instance.openCashShift(
        openingCash: r.amount,
        note: r.note,
      ),
    );
  }

  Future<void> _closeShift(CashShift shift) async {
    final l10n = AppLocalizations.of(context);
    final totals = await DatabaseHelper.instance.computeCashShiftTotals(
      shift.id,
    );
    if (!mounted) return;
    final r = await _askAmount(
      title: l10n.closeShift,
      label: l10n.countedCash,
      header: Padding(
        padding: const EdgeInsets.only(bottom: AppDesignTokens.space12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${l10n.expectedCash}: ${FormatUtils.formatMoney(totals.expectedCash)}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: AppDesignTokens.space4),
            Text(
              l10n.shiftNoJournalHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
    if (r == null || !mounted) return;
    await _run(
      () => DatabaseHelper.instance.closeCashShift(
        shift.id,
        countedCash: r.amount,
        note: r.note,
      ),
    );
  }

  Widget _row(String label, num? value, {Color? color, bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Text(
            FormatUtils.formatMoney(value),
            style: TextStyle(
              color: color,
              fontWeight: bold ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }

  Color? _diffColor(double? d) {
    if (d == null || d == 0) return null;
    return AppStatusColors.fg(
      context,
      d < 0 ? AppStatus.danger : AppStatus.warning,
    );
  }

  Widget _currentCard(AppLocalizations l10n) {
    final open = _open;
    final t = _openTotals;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppDesignTokens.space16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.currentShift,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: AppDesignTokens.space8),
            if (open == null) ...[
              Text(l10n.noOpenShift),
              const SizedBox(height: AppDesignTokens.space12),
              if (AccessGuard.can(PermissionRegistry.shiftsOpen))
                FilledButton.icon(
                  onPressed: _busy ? null : _openShift,
                  icon: const Icon(Icons.lock_open_outlined),
                  label: Text(l10n.openShift),
                ),
            ] else ...[
              Text(
                '${l10n.shiftOpenedAt}: ${FormatUtils.formatDateTime(open.openedAt)}',
              ),
              const SizedBox(height: AppDesignTokens.space8),
              _row(l10n.shiftOpeningCash, open.openingCash),
              if (t != null) ...[
                _row(l10n.shiftCashIn, t.cashIn),
                _row(l10n.shiftCashOut, t.cashOut),
                _row(l10n.expectedCash, t.expectedCash, bold: true),
              ],
              const SizedBox(height: AppDesignTokens.space12),
              if (AccessGuard.can(PermissionRegistry.shiftsClose))
                FilledButton.icon(
                  onPressed: _busy ? null : () => _closeShift(open),
                  icon: const Icon(Icons.lock_outline),
                  label: Text(l10n.closeShift),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _shiftTile(AppLocalizations l10n, CashShift s) {
    final canClose =
        s.isOpen &&
        s.id != _open?.id &&
        AccessGuard.can(PermissionRegistry.shiftsClose) &&
        AccessGuard.can(PermissionRegistry.shiftsViewAll);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppDesignTokens.space12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${s.openedByName ?? s.openedBy} · '
                    '${FormatUtils.formatDateTime(s.openedAt)}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                Text(s.isOpen ? l10n.shiftStatusOpen : l10n.shiftStatusClosed),
              ],
            ),
            const SizedBox(height: AppDesignTokens.space4),
            _row(l10n.shiftOpeningCash, s.openingCash),
            if (!s.isOpen) ...[
              Text(
                '${l10n.shiftClosedAt}: ${FormatUtils.formatDateTime(s.closedAt)}',
              ),
              _row(l10n.expectedCash, s.expectedCash),
              _row(l10n.countedCash, s.countedCash),
              _row(
                l10n.shiftDifference,
                s.difference,
                bold: true,
                color: _diffColor(s.difference),
              ),
            ],
            if ((s.note ?? '').isNotEmpty) Text(s.note!),
            if (canClose)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: _busy ? null : () => _closeShift(s),
                  child: Text(l10n.closeShift),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ScreenAccessGate(
      screenType: CashShiftScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.cashShifts), centerTitle: true),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.all(AppDesignTokens.space16),
                    children: [
                      _currentCard(l10n),
                      const SizedBox(height: AppDesignTokens.space16),
                      Text(
                        l10n.shiftHistory,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: AppDesignTokens.space8),
                      if (_shifts.where((s) => s.id != _open?.id).isEmpty)
                        Text(l10n.noShiftsYet)
                      else
                        for (final s in _shifts.where((s) => s.id != _open?.id))
                          _shiftTile(l10n, s),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}
