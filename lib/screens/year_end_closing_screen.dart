import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/accounting/year_end_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/money_utils.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

/// S3-09: year-end closing (dry-run preview, close, reverse latest). Rules,
/// period lock and audit live in [YearEndService].
class YearEndClosingScreen extends StatefulWidget {
  const YearEndClosingScreen({super.key});

  @override
  State<YearEndClosingScreen> createState() => _YearEndClosingScreenState();
}

class _YearEndClosingScreenState extends State<YearEndClosingScreen> {
  DateTime _yearEnd = DateTime(DateTime.now().year - 1, 12, 31);
  YearEndPreview? _preview;
  List<YearEndClosingRecord> _closings = const [];
  bool _lock = false;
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
      final p = await YearEndService.preview(_yearEnd);
      final c = await YearEndService.list();
      if (!mounted) return;
      setState(() {
        _preview = p;
        _closings = c;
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

  String _m(int minor) {
    final d = _preview?.decimalDigits ?? 2;
    return FormatUtils.formatMoney(
      MoneyUtils.fromMinorUnits(minor, d),
      decimals: d,
    );
  }

  Future<bool> _confirm(String title, String body) async {
    final l10n = AppLocalizations.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(title),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _run(Future<Object?> Function() action) async {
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
    }
    if (!mounted) return;
    setState(() => _busy = false);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final p = _preview;
    return ScreenAccessGate(
      screenType: YearEndClosingScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.yearEndClosingTitle)),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null || p == null
              ? AppErrorState(message: _error ?? '', onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    Text(l10n.yearEndIntro),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.fiscalYearEnd),
                      subtitle: Text(FormatUtils.formatDate(_yearEnd)),
                      trailing: const Icon(Icons.calendar_today_outlined),
                      onTap: () async {
                        final d = await showDatePicker(
                          context: context,
                          initialDate: _yearEnd,
                          firstDate: DateTime(2000),
                          lastDate: DateTime(2100),
                        );
                        if (d != null) {
                          setState(() => _yearEnd = d);
                          await _load();
                        }
                      },
                    ),
                    Text(
                      l10n.yearEndPreview,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    for (final l in p.lines)
                      ListTile(
                        dense: true,
                        title: Text(
                          '${l.accountCode} ${l10n.accountName(l.accountCode)}',
                        ),
                        trailing: Text(
                          l.balanceMinor > 0
                              ? '${l10n.credit} ${_m(l.balanceMinor)}'
                              : '${l10n.debit} ${_m(-l.balanceMinor)}',
                        ),
                      ),
                    ListTile(
                      title: Text(l10n.yearEndNetProfit),
                      trailing: Text(_m(p.netProfitMinor)),
                    ),
                    if (AccessGuard.can(
                      PermissionRegistry.accountingPeriodLock,
                    ))
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _lock,
                        title: Text(l10n.yearEndLockBooks),
                        onChanged: (v) => setState(() => _lock = v ?? false),
                      ),
                    FilledButton(
                      onPressed: _busy || p.lines.isEmpty
                          ? null
                          : () async {
                              if (!await _confirm(
                                l10n.yearEndClose,
                                l10n.yearEndCloseConfirm,
                              )) {
                                return;
                              }
                              await _run(
                                () => YearEndService.close(
                                  _yearEnd,
                                  lockBooks: _lock,
                                ),
                              );
                            },
                      child: Text(l10n.yearEndClose),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      l10n.yearEndClosings,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    for (final c in _closings)
                      ListTile(
                        title: Text(FormatUtils.formatDate(c.yearEnd)),
                        subtitle: Text(
                          [
                            _m(c.netProfitMinor),
                            if (c.reversedById != null) l10n.reversedLabel,
                          ].join(' · '),
                        ),
                        trailing:
                            c.reversedById == null &&
                                c ==
                                    _closings.firstWhere(
                                      (x) => x.reversedById == null,
                                    )
                            ? IconButton(
                                tooltip: l10n.reverseEntry,
                                icon: const Icon(Icons.undo),
                                onPressed: _busy
                                    ? null
                                    : () async {
                                        if (!await _confirm(
                                          l10n.reverseEntry,
                                          l10n.reverseEntryConfirm,
                                        )) {
                                          return;
                                        }
                                        await _run(
                                          () => YearEndService.reverse(c.id),
                                        );
                                      },
                              )
                            : null,
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
