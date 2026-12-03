import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../screens/journal_diff_screen.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/access/session_manager.dart';
import '../services/accounting/journal_backfill_service.dart';
import '../services/accounting/journal_diff_report.dart';
import '../services/accounting/ledger_service.dart';

/// One-time offer, shown to users allowed to repair the system, to produce
/// financial reports from the persisted journal. Existing installs keep the
/// derived ledger until the user accepts; the comparison is shown first.
class JournalSwitchPrompt {
  JournalSwitchPrompt._();

  static bool _shownThisSession = false;

  static Future<void> maybeShow(BuildContext context) async {
    if (_shownThisSession) return;
    try {
      if (!AccessGuard.can(PermissionRegistry.systemRepair)) return;
      // The comparison screen is owner-only; keep the offer consistent.
      if (!(SessionManager.instance.currentUser?.isOwner ?? true)) return;
      if (await LedgerService.isJournalReportsEnabled()) return;
      if (await LedgerService.isSwitchPromptDone()) return;
      if (!await JournalBackfillService.isBackfillCompleted()) return;
      final report = await JournalDiffReport.build();
      if (!context.mounted) return;
      _shownThisSession = true;
      final l10n = AppLocalizations.of(context);
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l10n.journalPromptTitle),
          content: Text(
            l10n.journalPromptBody +
                (report.isIdentical
                    ? l10n.journalDiffIdentical
                    : l10n.journalDiffDifferent(report.differing.length)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'later'),
              child: Text(l10n.journalSwitchLater),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'never'),
              child: Text(l10n.journalSwitchDontAsk),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'details'),
              child: Text(l10n.journalDiffButton),
            ),
          ],
        ),
      );
      if (choice == 'never') {
        await LedgerService.markSwitchPromptDone();
      } else if (choice == 'details' && context.mounted) {
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const JournalDiffScreen()),
        );
      }
    } catch (_) {
      // Purely advisory UI: never block app start.
    }
  }
}
