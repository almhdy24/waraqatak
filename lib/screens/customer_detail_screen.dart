import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/business.dart';
import '../models/contact.dart';
import '../models/currency.dart';
import '../models/document.dart';
import '../models/document_status.dart';
import 'contact_form_screen.dart';
import 'document_detail_screen.dart';
import 'invoice_screen.dart';
import 'voucher_screen.dart';
import '../services/access/permission_registry.dart';
import '../widgets/access/permission_gate.dart';
import 'purchase_screen.dart';
import '../services/feature_access.dart';
import '../services/license_service.dart';
import '../utils/error_utils.dart';
import '../utils/name_initials.dart';
import '../utils/payment_reminder.dart';
import '../utils/url_launcher_utils.dart';
import '../widgets/app_amount_text.dart';
import '../widgets/app_design_tokens.dart';
import '../widgets/app_empty_state.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_icons.dart';
import '../widgets/app_section_header.dart';
import '../widgets/customer_statement_dialog.dart';
import '../widgets/pro_upgrade_sheet.dart';
import '../widgets/responsive.dart';
import '../widgets/status_badge.dart';

class CustomerDetailScreen extends StatefulWidget {
  final Contact contact;

  /// UX-1 D-02: called after a reload (not the first load) so a list shown
  /// beside this pane can refresh balances.
  final VoidCallback? onChanged;
  const CustomerDetailScreen({
    super.key,
    required this.contact,
    this.onChanged,
  });

  @override
  State<CustomerDetailScreen> createState() => _CustomerDetailScreenState();
}

class _CustomerDetailScreenState extends State<CustomerDetailScreen> {
  late Contact _contact;
  List<Document>? _documents;
  Business? _business;
  double _outstanding = 0;
  Map<String, double> _outstandingByCurrency = {};
  String? _error;
  bool _loadedOnce = false;

  static final _fmt = NumberFormat('#,##0', 'en_US');
  static final _dateFmt = DateFormat('dd/MM/yyyy', 'en_US');

  bool get _isSupplier => _contact.type == 'supplier';

  @override
  void initState() {
    super.initState();
    _contact = widget.contact;
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _documents = null;
      _business = null;
      _outstanding = 0;
      _outstandingByCurrency = {};
      _error = null;
    });
    try {
      final db = DatabaseHelper.instance;
      final docType = _isSupplier ? 'purchase' : 'invoice';
      final contactId = _contact.id;
      final results = await Future.wait([
        db.getFirstBusiness(),
        if (contactId != null)
          db.getDocumentsByContact(contactId)
        else
          Future.value(<Document>[]),
        if (contactId != null)
          db.getContactOutstandingByCurrency(contactId, docType)
        else
          Future.value(<String, double>{}),
        if (contactId != null)
          db.getContactById(contactId)
        else
          Future.value(null),
      ]);
      if (!mounted) return;
      final biz = results[0] as Business?;
      final byCurrency = results[2] as Map<String, double>;
      final baseCurrency = biz?.currencyCode ?? 'SDG';
      final baseOutstanding = byCurrency[baseCurrency] ?? 0.0;
      final freshContact = results[3] as Contact?;

      if (_loadedOnce) widget.onChanged?.call();
      _loadedOnce = true;
      setState(() {
        if (freshContact != null) {
          _contact = freshContact;
        }
        _business = biz;
        _documents = results[1] as List<Document>;
        _outstandingByCurrency = byCurrency;
        _outstanding = baseOutstanding;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  Future<void> _editContact() async {
    final result = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => ContactFormScreen(contact: _contact)),
    );
    if (result == true && mounted) {
      _load();
    }
  }

  Future<void> _createDocument() async {
    if (_isSupplier) {
      final entitlement = await LicenseService.instance.checkEntitlement(
        force: true,
      );
      if (!mounted) return;
      if (!FeatureAccess.canAccess(Feature.purchases, entitlement)) {
        final result = await ProUpgradeSheet.show(
          context,
          feature: Feature.purchases,
        );
        if (result == true && mounted) {
          _createDocument();
        }
        return;
      }
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PurchaseScreen(preselectedContact: _contact),
        ),
      );
    } else {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => InvoiceScreen(preselectedContact: _contact),
        ),
      );
    }
    if (mounted) {
      _load();
    }
  }

  Future<void> _sendReminder(AppLocalizations l10n, String currency) {
    final text = l10n.agingReminderMessage(
      _contact.name.isEmpty ? l10n.unspecified : _contact.name,
      _fmt.format(_outstanding),
      currency,
    );
    return PaymentReminder.send(text: text, phone: _contact.phone);
  }

  Future<void> _openPaymentVoucher() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => VoucherScreen(
          type: _isSupplier
              ? VoucherType.expenseVoucher
              : VoucherType.paymentReceipt,
          preselectedContact: _contact,
        ),
      ),
    );
    if (mounted) _load();
  }

  Future<void> _openStatement() =>
      CustomerStatementDialog.showGated(context, contact: _contact);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final currency = _business?.currencySymbol ?? '';

    return Scaffold(
      appBar: AppBar(
        title: Text(_contact.name),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.assignment_outlined),
            tooltip: _isSupplier
                ? l10n.supplierStatement
                : l10n.customerStatement,
            onPressed: _openStatement,
          ),
          IconButton(
            icon: const Icon(Icons.edit_outlined),
            tooltip: l10n.edit,
            onPressed: _editContact,
          ),
        ],
      ),
      body: ResponsiveCenter(
        child: _error != null
            ? _ErrorView(
                message: ErrorUtils.getFriendlyErrorMessage(
                  _error!,
                  l10n: l10n,
                ),
                onRetry: _load,
              )
            : _documents == null || _business == null
            ? const Center(child: CircularProgressIndicator())
            : _buildBody(context, l10n, cs, currency),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    AppLocalizations l10n,
    ColorScheme cs,
    String currency,
  ) {
    final relevantType = _isSupplier ? 'purchase' : 'invoice';
    // Same scope as the outstanding balance: drafts and cancelled documents
    // are not amounts owed.
    final relevantDocs = _documents!
        .where(
          (d) =>
              d.type == relevantType &&
              d.status != DocumentStatus.draft &&
              d.status != DocumentStatus.cancelled,
        )
        .toList();
    final baseCurrencyCode = _business?.currencyCode ?? 'SDG';
    final baseDocs = relevantDocs
        .where((d) => d.currencyCode == baseCurrencyCode)
        .toList();
    final totalAmount = baseDocs.fold<double>(0, (s, d) => s + d.total);
    final totalPaid = baseDocs.fold<double>(0, (s, d) => s + d.paid);
    final legacyCurrencies = _outstandingByCurrency.entries
        .where((e) => e.key != baseCurrencyCode && e.value > 0)
        .toList();

    final avatarColor = _contactColor(_contact.name, cs);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 100),
      children: [
        // ── Hero ──────────────────────────────────────────────────────────
        Container(
          margin: const EdgeInsets.symmetric(vertical: 16),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                avatarColor.withValues(alpha: 0.9),
                avatarColor.withValues(alpha: 0.6),
              ],
              begin: AlignmentDirectional.topStart,
              end: AlignmentDirectional.bottomEnd,
            ),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            children: [
              // Avatar + inactive badge
              Stack(
                alignment: Alignment.center,
                children: [
                  Container(
                    width: 72,
                    height: 72,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      shape: BoxShape.circle,
                    ),
                    child: Center(
                      child: Text(
                        initialOf(_contact.name),
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 26,
                        ),
                      ),
                    ),
                  ),
                  if (!_contact.active)
                    PositionedDirectional(
                      bottom: 0,
                      end: 0,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          l10n.inactive,
                          style: TextStyle(
                            color: cs.onSurfaceVariant,
                            fontSize: 9,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                _contact.name,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _isSupplier ? Icons.store_outlined : Icons.person_outline,
                      size: 13,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _isSupplier ? l10n.supplier : l10n.customer,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              if (_contact.phone != null || _contact.email != null) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.center,
                  children: [
                    if (_contact.phone != null)
                      _InfoChip(
                        Icons.phone_outlined,
                        _contact.phone!,
                        onTap: () => UrlLauncherUtils.launchUri(
                          context,
                          Uri(scheme: 'tel', path: _contact.phone!),
                        ),
                      ),
                    if (_contact.email != null)
                      _InfoChip(
                        Icons.email_outlined,
                        _contact.email!,
                        onTap: () => UrlLauncherUtils.launchUri(
                          context,
                          Uri(scheme: 'mailto', path: _contact.email!),
                        ),
                      ),
                    if (_contact.address != null)
                      _InfoChip(Icons.location_on_outlined, _contact.address!),
                  ],
                ),
              ],
            ],
          ),
        ),

        // ── Financial stats ───────────────────────────────────────────────
        Row(
          children: [
            Expanded(
              child: _StatCard(
                label: _isSupplier ? l10n.purchase : l10n.invoice,
                value: _fmt.format(totalAmount),
                currency: currency,
                icon: _isSupplier
                    ? Icons.shopping_cart_outlined
                    : Icons.receipt_long_outlined,
                color: cs.primary,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _StatCard(
                label: l10n.paid,
                value: _fmt.format(totalPaid),
                currency: currency,
                icon: Icons.check_circle_outline,
                color: AppDesignTokens.semanticSuccess(context),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _StatCard(
                label: _isSupplier ? l10n.payable : l10n.receivable,
                value: _fmt.format(_outstanding),
                currency: currency,
                icon: Icons.account_balance_wallet_outlined,
                color: _outstanding > 0 ? cs.error : cs.outline,
                highlight: _outstanding > 0,
              ),
            ),
          ],
        ),

        if (legacyCurrencies.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: Theme.of(
                context,
              ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.history,
                      size: 16,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _isSupplier
                          ? l10n.legacyPayablesOtherCurrencies
                          : l10n.legacyReceivablesOtherCurrencies,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: legacyCurrencies.map((e) {
                    final sym = Currency.symbolForCode(e.key);
                    return Chip(
                      label: Text(
                        '${_fmt.format(e.value)} $sym',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: cs.error,
                          fontSize: 12,
                        ),
                      ),
                      backgroundColor: Theme.of(context).colorScheme.surface,
                      padding: EdgeInsets.zero,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: 16),

        // ── Notes ─────────────────────────────────────────────────────────
        if (_contact.notes != null) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: cs.outlineVariant),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.notes_outlined,
                  size: 17,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _contact.notes!,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],

        // ── Create document CTA ───────────────────────────────────────────
        SizedBox(
          height: 50,
          child: FilledButton.icon(
            onPressed: _createDocument,
            icon: Icon(
              _isSupplier ? Icons.shopping_cart_outlined : Icons.receipt_long,
            ),
            label: Text(_isSupplier ? l10n.newPurchase : l10n.createInvoice),
          ),
        ),
        // UX-1 C-02: the most frequent action for a debtor: receive a
        // payment (pay, for a supplier) with the contact already chosen.
        PermissionGate(
          permission: PermissionRegistry.vouchersCreate,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(top: 8),
            child: SizedBox(
              height: 48,
              child: OutlinedButton.icon(
                key: const ValueKey('contact_receive_payment'),
                onPressed: _openPaymentVoucher,
                icon: Icon(
                  _isSupplier ? Icons.call_made_rounded : Icons.call_received,
                ),
                label: Text(
                  _isSupplier
                      ? l10n.paySupplierAction
                      : l10n.receivePaymentAction,
                ),
              ),
            ),
          ),
        ),
        // UX-1 C-03: remind a debtor on WhatsApp (share sheet without a
        // usable phone), same text as the aging report.
        if (!_isSupplier && _outstanding > 0)
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 8),
            child: SizedBox(
              height: 48,
              child: OutlinedButton.icon(
                key: const ValueKey('contact_send_reminder'),
                onPressed: () => _sendReminder(l10n, currency),
                icon: const Icon(Icons.chat_outlined),
                label: Text(l10n.sendPaymentReminder),
              ),
            ),
          ),
        // S2-07: suppliers get the mirror statement.
        const SizedBox(height: 8),
        SizedBox(
          height: 48,
          child: OutlinedButton.icon(
            onPressed: _openStatement,
            icon: const Icon(Icons.assignment_outlined),
            label: Text(
              _isSupplier ? l10n.supplierStatement : l10n.customerStatement,
            ),
          ),
        ),
        const SizedBox(height: 24),

        // ── Documents ─────────────────────────────────────────────────────
        AppSectionHeader(
          title: l10n.recentDocuments,
          count: _documents!.isNotEmpty ? _documents!.length : null,
        ),
        const SizedBox(height: 8),
        if (_documents!.isEmpty)
          AppEmptyState(
            icon: Icons.description_outlined,
            title: l10n.noDocuments,
            description: l10n.noDocumentsHint,
          )
        else
          ..._documents!.map(
            (doc) => _DocumentTile(
              doc: doc,
              currency: doc.currencySymbol,
              fmt: _fmt,
              dateFmt: _dateFmt,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => DocumentDetailScreen(documentId: doc.id!),
                ),
              ).then((_) => _load()),
            ),
          ),
      ],
    );
  }

  Color _contactColor(String name, ColorScheme cs) {
    final colors = [cs.primary, cs.secondary, cs.tertiary];
    return colors[initialOf(name).runes.first % colors.length];
  }
}

// ── Sub-widgets ───────────────────────────────────────────────────────────────

class _InfoChip extends StatelessWidget {
  final IconData icon;
  final String text;
  final VoidCallback? onTap;
  const _InfoChip(this.icon, this.text, {this.onTap});

  @override
  Widget build(BuildContext context) {
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: Colors.white),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              text,
              style: const TextStyle(color: Colors.white, fontSize: 12),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
    if (onTap == null) return chip;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: chip,
    );
  }
}

class _StatCard extends StatelessWidget {
  final String label;
  final String value;
  final String currency;
  final IconData icon;
  final Color color;
  final bool highlight;

  const _StatCard({
    required this.label,
    required this.value,
    required this.currency,
    required this.icon,
    required this.color,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: highlight
          ? color.withValues(alpha: 0.06)
          : Theme.of(context).colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AppDesignTokens.cardRadius),
      border: Border.all(
        color: highlight
            ? color.withValues(alpha: 0.3)
            : Theme.of(context).colorScheme.outlineVariant,
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(height: 6),
        Text(
          value,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.bold,
            color: highlight ? color : null,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          currency,
          style: TextStyle(
            fontSize: 10,
            color: Theme.of(context).colorScheme.outline,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(
            fontSize: 10,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    ),
  );
}

class _DocumentTile extends StatelessWidget {
  final Document doc;
  final String currency;
  final NumberFormat fmt;
  final DateFormat dateFmt;
  final VoidCallback onTap;

  const _DocumentTile({
    required this.doc,
    required this.currency,
    required this.fmt,
    required this.dateFmt,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppDesignTokens.cardRadius),
        side: BorderSide(color: cs.outlineVariant),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppDesignTokens.cardRadius),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: cs.primaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  _iconForType(doc.type),
                  size: 20,
                  color: cs.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      doc.documentNumber,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      dateFmt.format(doc.date),
                      style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.outline,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  AppAmountText(
                    amount: doc.total,
                    currencySymbol: doc.currencySymbol,
                    decimalDigits: fmt.maximumFractionDigits,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                  const SizedBox(height: 4),
                  StatusBadge(status: doc.status),
                ],
              ),
              const SizedBox(width: 4),
              Icon(
                AppIcons.chevronForward(context),
                size: 18,
                color: cs.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ],
          ),
        ),
      ),
    );
  }

  IconData _iconForType(String type) => switch (type) {
    'invoice' => Icons.receipt_long,
    'purchase' => Icons.shopping_cart_outlined,
    'quotation' => Icons.request_quote,
    'payment_receipt' => Icons.call_received,
    'expense_voucher' => Icons.money_off,
    _ => Icons.description,
  };
}

class _ErrorView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const _ErrorView({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) =>
      AppErrorState(message: message, onRetry: onRetry);
}
