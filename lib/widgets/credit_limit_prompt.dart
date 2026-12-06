import 'package:flutter/material.dart';
import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/contact.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../utils/format_utils.dart';
import 'app_confirm_dialog.dart';
import 'app_snackbar.dart';

/// S2-04: UI pre-check before issuing/editing a credit sale. The
/// authoritative check runs again inside the database transaction.
abstract final class CreditLimitPrompt {
  /// Returns null to abort, otherwise the `overrideCreditLimit` flag to pass
  /// to `DocumentService`. [addedCredit] is the credit this action adds (for
  /// an edit: new remaining minus the stored remaining).
  static Future<bool?> resolve(
    BuildContext context, {
    required int? contactId,
    required double addedCredit,
  }) async {
    if (contactId == null || addedCredit <= 0) return false;
    final status = await DatabaseHelper.instance.checkCreditLimit(
      contactId,
      addedCredit,
    );
    if (!context.mounted) return null;
    if (!status.exceeded) return false;
    final l10n = AppLocalizations.of(context);
    final message = l10n.creditLimitExceededMessage(
      FormatUtils.formatMoney(status.limit),
      FormatUtils.formatMoney(status.openBalance),
      FormatUtils.formatMoney(status.addedCredit),
    );
    if (status.blocking &&
        !AccessGuard.can(PermissionRegistry.salesOverrideCreditLimit)) {
      AppSnackBar.show(
        context,
        '${l10n.creditLimitBlockedNoOverride}\n$message',
        severity: AppSnackBarSeverity.error,
      );
      return null;
    }
    final ok = await AppConfirmDialog.show(
      context,
      title: l10n.creditLimitExceededTitle,
      message: message,
      confirmLabel: status.blocking
          ? l10n.creditLimitOverride
          : l10n.continueAnyway,
      isDestructive: status.blocking,
    );
    if (!ok) return null;
    return status.blocking;
  }

  /// Runs [action] without override; when the database refuses it for the
  /// credit limit (block mode) and the user may override, asks and retries
  /// with override. Returns false when the user declined.
  static Future<bool> runWithOverride(
    BuildContext context,
    Future<void> Function(bool overrideCreditLimit) action,
  ) async {
    try {
      await action(false);
      return true;
    } on CreditLimitExceededException catch (e) {
      if (!context.mounted ||
          !AccessGuard.can(PermissionRegistry.salesOverrideCreditLimit)) {
        rethrow;
      }
      final l10n = AppLocalizations.of(context);
      final ok = await AppConfirmDialog.show(
        context,
        title: l10n.creditLimitExceededTitle,
        message: l10n.creditLimitExceededMessage(
          FormatUtils.formatMoney(e.limit),
          FormatUtils.formatMoney(e.openBalance),
          FormatUtils.formatMoney(e.addedCredit),
        ),
        confirmLabel: l10n.creditLimitOverride,
        isDestructive: true,
      );
      if (!ok) return false;
      await action(true);
      return true;
    }
  }
}
