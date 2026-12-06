import 'package:flutter/material.dart';
import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/currency.dart';
import '../models/document.dart';
import '../models/document_status.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/document_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/money_utils.dart';
import '../utils/number_input.dart';
import 'amount_field.dart';
import 'app_snackbar.dart';

/// S2-06: applies part of a customer's unapplied deposit (2130) to an
/// issued invoice. The database transaction re-checks everything
/// (permission, balance, remaining, period lock).
abstract final class ApplyDepositDialog {
  /// True when [invoice] can receive a deposit from its customer. Deposits
  /// are base-currency only (S2-R4).
  static bool eligible(Document invoice, {required String? baseCurrency}) =>
      invoice.type == 'invoice' &&
      baseCurrency != null &&
      invoice.currencyCode == baseCurrency &&
      invoice.id != null &&
      invoice.contactId != null &&
      (invoice.status == DocumentStatus.issued ||
          invoice.status == DocumentStatus.partiallyPaid) &&
      invoice.remaining > 0 &&
      AccessGuard.can(PermissionRegistry.salesApplyDeposit);

  /// min(balance, remaining) floored to the currency's minor units, so the
  /// prefill never exceeds either (3-decimal currencies included).
  static double prefillAmount(double balance, double remaining, int digits) {
    final scale = MoneyUtils.toMinorUnits(1, digits);
    int floorMinor(double v) => (v * scale + 1e-6).floor();
    final b = floorMinor(balance);
    final r = floorMinor(remaining);
    final m = b < r ? b : r;
    return MoneyUtils.fromMinorUnits(m < 0 ? 0 : m, digits);
  }

  /// Asks for the amount (prefilled with min(balance, remaining)) and
  /// applies it. Returns true when a deposit was applied. When [askFirst]
  /// (after saving an invoice) nothing is shown unless a balance exists.
  static Future<bool> show(
    BuildContext context,
    Document invoice, {
    bool askFirst = false,
  }) async {
    final base = (await DatabaseHelper.instance.getFirstBusiness())
        ?.currencyCode;
    if (!eligible(invoice, baseCurrency: base)) return false;
    final double balance;
    try {
      balance = await DocumentService.getCustomerDepositBalance(
        invoice.contactId!,
      );
    } catch (e) {
      if (context.mounted && !askFirst) {
        AppSnackBar.show(
          context,
          ErrorUtils.getFriendlyErrorMessage(e),
          severity: AppSnackBarSeverity.error,
        );
      }
      return false;
    }
    if (!context.mounted || balance <= 0) return false;
    final l10n = AppLocalizations.of(context);
    final digits = Currency.decimalDigitsForCode(invoice.currencyCode);
    final controller = TextEditingController(
      text: FormatUtils.formatDecimal(
        prefillAmount(balance, invoice.remaining, digits),
        decimals: digits,
      ),
    );
    final amount = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.applyCustomerDeposit),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              askFirst
                  ? l10n.applyDepositPrompt(FormatUtils.formatMoney(balance))
                  : l10n.customerDepositBalance(
                      FormatUtils.formatMoney(balance),
                    ),
            ),
            const SizedBox(height: 12),
            AmountField(controller: controller, autofocus: !askFirst),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(ctx, NumberInput.parse(controller.text) ?? 0.0),
            child: Text(l10n.applyCustomerDeposit),
          ),
        ],
      ),
    );
    controller.dispose();
    if (amount == null || !context.mounted) return false;
    try {
      await DocumentService.applyCustomerDeposit(
        invoiceId: invoice.id!,
        amount: amount,
      );
      if (context.mounted) {
        AppSnackBar.show(context, l10n.depositAppliedSuccess);
      }
      return true;
    } catch (e) {
      if (context.mounted) {
        AppSnackBar.show(
          context,
          ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n),
          severity: AppSnackBarSeverity.error,
        );
      }
      return false;
    }
  }
}
