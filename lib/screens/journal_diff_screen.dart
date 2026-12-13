import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../services/accounting/journal_backfill_service.dart';
import '../services/accounting/journal_diff_report.dart';
import '../services/accounting/ledger_service.dart';
import '../services/pdf_service.dart';
import '../utils/error_utils.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_amount_text.dart';
import '../widgets/app_confirm_dialog.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';
import '../utils/money_utils.dart';

/// Read-only comparison of the figures reports show today (derived ledger)
/// against the persisted journal, with an optional switch.
class JournalDiffScreen extends StatefulWidget {
  const JournalDiffScreen({super.key});

  @override
  State<JournalDiffScreen> createState() => _JournalDiffScreenState();
}

class _JournalDiffScreenState extends State<JournalDiffScreen> {
  JournalDiffReport? _report;
  Object? _error;
  bool _journalOn = false;
  bool _backfilled = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await JournalDiffReport.build();
      final on = await LedgerService.isJournalReportsEnabled();
      final backfilled = await JournalBackfillService.isBackfillCompleted();
      if (!mounted) return;
      setState(() {
        _report = r;
        _journalOn = on;
        _backfilled = backfilled;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  Future<void> _setSource(bool journal) async {
    final l10n = AppLocalizations.of(context);
    final ok = await AppConfirmDialog.show(
      context,
      title: l10n.switchJournalReportsTitle,
      message: l10n.switchJournalReportsConfirm,
      confirmLabel: l10n.confirm,
    );
    if (!ok) return;
    await LedgerService.setJournalReportsEnabled(journal);
    await LedgerService.markSwitchPromptDone();
    if (!mounted) return;
    setState(() => _journalOn = journal);
    AppSnackBar.show(
      context,
      journal ? l10n.journalSourcePersisted : l10n.journalSourceDerived,
      severity: AppSnackBarSeverity.success,
    );
  }

  Widget _amount(JournalDiffReport r, int minor) => AppAmountText(
    amount: MoneyUtils.fromMinorUnits(minor, r.decimalDigits),
    decimalDigits: r.decimalDigits,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final r = _report;
    return ScreenAccessGate(
      screenType: JournalDiffScreen,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.journalDiffTitle),
          actions: [
            if (r != null)
              IconButton(
                tooltip: l10n.journalDiffShare,
                icon: const Icon(Icons.ios_share),
                onPressed: () => PdfService.shareText(
                  text: r.toText(accountName: (a) => l10n.accountName(a.code)),
                ),
              ),
          ],
        ),
        // UX-1 tablet: reading width capped like the other screens.
        body: ResponsiveCenter(
          child: _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(ErrorUtils.toFriendlyMessage(_error!, l10n)),
                  ),
                )
              : r == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Text(
                      r.isIdentical
                          ? l10n.journalDiffIdentical
                          : l10n.journalDiffDifferent(r.differing.length),
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 12),
                    for (final row in r.rows)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${row.account.code} · ${l10n.accountName(row.account.code)}',
                        ),
                        subtitle: Text(
                          '${l10n.journalDiffCurrent}: ${AppAmountText(amount: MoneyUtils.fromMinorUnits(row.derivedMinor, r.decimalDigits), decimalDigits: r.decimalDigits).fullText}'
                          '   ${l10n.journalDiffJournal}: ${AppAmountText(amount: MoneyUtils.fromMinorUnits(row.journalMinor, r.decimalDigits), decimalDigits: r.decimalDigits).fullText}',
                        ),
                        trailing: row.diffMinor == 0
                            ? const Icon(Icons.check, size: 18)
                            : _amount(r, row.diffMinor),
                      ),
                    const Divider(),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.journalDiffNetProfit),
                      subtitle: Text(
                        '${l10n.journalDiffCurrent}: ${AppAmountText(amount: MoneyUtils.fromMinorUnits(r.totals.derivedNetProfitMinor, r.decimalDigits), decimalDigits: r.decimalDigits).fullText}'
                        '   ${l10n.journalDiffJournal}: ${AppAmountText(amount: MoneyUtils.fromMinorUnits(r.totals.journalNetProfitMinor, r.decimalDigits), decimalDigits: r.decimalDigits).fullText}',
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: (_journalOn || _backfilled)
                          ? () => _setSource(!_journalOn)
                          : null,
                      child: Text(
                        _journalOn
                            ? l10n.journalSourceDerived
                            : l10n.journalSwitchNow,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
