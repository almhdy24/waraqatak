import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../screens/custom_document_screen.dart';
import '../screens/invoice_screen.dart';
import '../screens/purchase_screen.dart';
import '../screens/quotation_screen.dart';
import '../screens/voucher_screen.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/access/session_manager.dart';
import '../services/feature_access.dart';
import '../services/license_service.dart';
import 'pro_upgrade_sheet.dart';

/// UX-1 D-01 / X-03: the "new document" choices, filtered by what the user
/// may create (the rule DocumentService enforces). Shared by Home («مستند
/// آخر») and the Documents tab FAB.
class NewDocumentSheet {
  NewDocumentSheet._();

  static bool _can(String permission) =>
      !SessionManager.instance.isMultiUserEnabled ||
      AccessGuard.can(permission);

  static bool get canCreateInvoice => _can(PermissionRegistry.salesCreate);

  static bool get canCreateAny =>
      _can(PermissionRegistry.purchasesCreate) ||
      _can(PermissionRegistry.vouchersCreate) ||
      _can(PermissionRegistry.salesCreate);

  /// [open] pushes the chosen screen; [openProGated] gates a Pro feature
  /// (defaults to an entitlement check + upgrade sheet).
  static Future<void> show(
    BuildContext context, {
    required Future<void> Function(Widget screen) open,
    Future<void> Function(Feature feature, Future<void> Function() open)?
    openProGated,
    bool includeInvoice = false,
  }) {
    final l10n = AppLocalizations.of(context);
    final gate = openProGated ?? (f, o) => _defaultGate(context, f, o);
    Widget tile({
      required Key key,
      required IconData icon,
      required String title,
      required VoidCallback onTap,
      Widget? trailing,
    }) => ListTile(
      key: key,
      leading: Icon(icon),
      title: Text(title),
      trailing: trailing,
      onTap: onTap,
    );
    return showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        void pick(Future<void> Function() action) {
          Navigator.pop(ctx);
          action();
        }

        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    l10n.createDocument,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (includeInvoice && _can(PermissionRegistry.salesCreate))
                  tile(
                    key: const ValueKey('new_doc_invoice'),
                    icon: Icons.receipt_long,
                    title: l10n.invoice,
                    onTap: () => pick(() => open(const InvoiceScreen())),
                  ),
                if (_can(PermissionRegistry.purchasesCreate))
                  tile(
                    key: const ValueKey('new_doc_purchase'),
                    icon: Icons.shopping_cart_outlined,
                    title: l10n.purchase,
                    trailing: const ProBadge(),
                    onTap: () => pick(
                      () => gate(
                        Feature.purchases,
                        () => open(const PurchaseScreen()),
                      ),
                    ),
                  ),
                if (_can(PermissionRegistry.salesCreate))
                  tile(
                    key: const ValueKey('new_doc_quotation'),
                    icon: Icons.request_quote_outlined,
                    title: l10n.quotation,
                    onTap: () => pick(() => open(const QuotationScreen())),
                  ),
                if (_can(PermissionRegistry.vouchersCreate)) ...[
                  tile(
                    key: const ValueKey('new_doc_receipt'),
                    icon: Icons.call_received,
                    title: l10n.paymentReceipt,
                    onTap: () => pick(
                      () => open(
                        const VoucherScreen(type: VoucherType.paymentReceipt),
                      ),
                    ),
                  ),
                  tile(
                    key: const ValueKey('new_doc_expense'),
                    icon: Icons.money_off,
                    title: l10n.expenseVoucher,
                    onTap: () => pick(
                      () => open(
                        const VoucherScreen(type: VoucherType.expenseVoucher),
                      ),
                    ),
                  ),
                ],
                if (_can(PermissionRegistry.salesCreate))
                  tile(
                    key: const ValueKey('new_doc_custom'),
                    icon: Icons.description_outlined,
                    title: l10n.customDocument,
                    onTap: () => pick(() => open(const CustomDocumentScreen())),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  static Future<void> _defaultGate(
    BuildContext context,
    Feature feature,
    Future<void> Function() open,
  ) async {
    final e = await LicenseService.instance.checkEntitlement(force: true);
    if (FeatureAccess.canAccess(feature, e)) return open();
    if (!context.mounted) return;
    final upgraded = await ProUpgradeSheet.show(context, feature: feature);
    if (!upgraded) return;
    final again = await LicenseService.instance.checkEntitlement(force: true);
    if (FeatureAccess.canAccess(feature, again)) await open();
  }
}
