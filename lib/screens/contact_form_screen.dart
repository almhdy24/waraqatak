import 'package:flutter/material.dart';

import '../database/database_helper.dart';
import '../features/wholesale/wholesale_feature.dart';
import '../localization/app_localizations.dart';
import '../models/contact.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/analytics/analytics_service.dart';
import '../utils/error_utils.dart';
import '../utils/number_input.dart';
import '../widgets/app_confirm_dialog.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

class ContactFormScreen extends StatefulWidget {
  final Contact? contact;
  final String? initialType;
  const ContactFormScreen({super.key, this.contact, this.initialType});

  @override
  State<ContactFormScreen> createState() => _ContactFormScreenState();
}

class _ContactFormScreenState extends State<ContactFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _addressController = TextEditingController();
  final _notesController = TextEditingController();
  final _creditLimitController = TextEditingController();
  String _type = 'customer';
  String _pricingCategory = Contact.categoryRetail;
  bool _wholesalePricingEnabled = false;
  bool _active = true;
  bool _saving = false;

  bool get _isDirty {
    if (widget.contact == null) {
      return _nameController.text.isNotEmpty ||
          _phoneController.text.isNotEmpty ||
          _emailController.text.isNotEmpty ||
          _addressController.text.isNotEmpty ||
          _notesController.text.isNotEmpty;
    }
    final c = widget.contact!;
    return _nameController.text != c.name ||
        _phoneController.text != (c.phone ?? '') ||
        _emailController.text != (c.email ?? '') ||
        _addressController.text != (c.address ?? '') ||
        _notesController.text != (c.notes ?? '') ||
        _creditLimitController.text != _formatLimit(c.creditLimit) ||
        _type != c.type ||
        _pricingCategory != c.pricingCategory ||
        _active != c.active;
  }

  Future<bool> _onWillPop() async {
    if (!_isDirty || _saving) return true;
    final l10n = AppLocalizations.of(context);
    return AppConfirmDialog.show(
      context,
      title: l10n.unsavedChangesTitle,
      message: l10n.unsavedChangesMessage,
      confirmLabel: l10n.discardChanges,
      isDestructive: true,
    );
  }

  @override
  void initState() {
    super.initState();
    if (widget.contact != null) {
      _nameController.text = widget.contact!.name;
      _phoneController.text = widget.contact!.phone ?? '';
      _emailController.text = widget.contact!.email ?? '';
      _addressController.text = widget.contact!.address ?? '';
      _notesController.text = widget.contact!.notes ?? '';
      _type = widget.contact!.type;
      _pricingCategory = widget.contact!.pricingCategory;
      _active = widget.contact!.active;
      _creditLimitController.text = _formatLimit(widget.contact!.creditLimit);
    } else if (widget.initialType != null) {
      _type = widget.initialType!;
    }
    _loadWholesaleStatus();
  }

  Future<void> _loadWholesaleStatus() async {
    final b = await DatabaseHelper.instance.getFirstBusiness();
    if (mounted) {
      setState(
        () =>
            _wholesalePricingEnabled = WholesaleFeature.isEnabledForBusiness(b),
      );
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _addressController.dispose();
    _notesController.dispose();
    _creditLimitController.dispose();
    super.dispose();
  }

  static String _formatLimit(double? v) =>
      v == null ? '' : NumberInput.formatForInput(v);

  /// S2-04: only holders of contacts.set_credit_limit edit the limit.
  bool get _canSetCreditLimit =>
      AccessGuard.can(PermissionRegistry.contactsSetCreditLimit);

  Future<void> _save() async {
    if (_saving || !_formKey.currentState!.validate()) return;

    setState(() => _saving = true);

    final contact = Contact(
      id: widget.contact?.id,
      name: _nameController.text.trim(),
      phone: _phoneController.text.trim().isEmpty
          ? null
          : _phoneController.text.trim(),
      email: _emailController.text.trim().isEmpty
          ? null
          : _emailController.text.trim(),
      address: _addressController.text.trim().isEmpty
          ? null
          : _addressController.text.trim(),
      notes: _notesController.text.trim().isEmpty
          ? null
          : _notesController.text.trim(),
      type: _type,
      pricingCategory: _type == 'customer'
          ? (_wholesalePricingEnabled
                ? _pricingCategory
                : (widget.contact?.pricingCategory ?? Contact.categoryRetail))
          : Contact.categoryRetail,
      active: _active,
    );

    try {
      final isNew = contact.id == null;
      final int contactId;
      if (isNew) {
        contactId = await DatabaseHelper.instance.insertContact(contact);
      } else {
        await DatabaseHelper.instance.updateContact(contact);
        contactId = contact.id!;
      }
      if (_type == 'customer' && _canSetCreditLimit) {
        final text = _creditLimitController.text.trim();
        final limit = text.isEmpty ? null : NumberInput.parse(text);
        if (limit != widget.contact?.creditLimit) {
          await DatabaseHelper.instance.setContactCreditLimit(contactId, limit);
        }
      }

      try {
        AnalyticsService.instance.track(AnalyticsEvent.contactSaved, {
          'kind': _type == 'customer' ? 'customer' : 'supplier',
          'is_new': isNew,
        });
      } catch (_) {}

      if (!mounted) return;
      // UX-1 polish: visible save confirmation (the form closes).
      AppSnackBar.show(
        context,
        AppLocalizations.of(context).savedNamed(contact.name),
        severity: AppSnackBarSeverity.success,
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      AppSnackBar.show(
        context,
        ErrorUtils.getFriendlyErrorMessage(
          e,
          l10n: AppLocalizations.of(context),
        ),
        severity: AppSnackBarSeverity.error,
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final primaryColor = Theme.of(context).colorScheme.primary;
    final isEdit = widget.contact != null;
    final isSupplier = _type == 'supplier';
    final title = isEdit
        ? (isSupplier ? l10n.editSupplier : l10n.editCustomer)
        : (isSupplier ? l10n.addSupplier : l10n.addCustomer);

    return PopScope(
      canPop: !_isDirty || _saving,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final proceed = await _onWillPop();
        if (proceed && context.mounted) {
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(title: Text(title), centerTitle: true),
        body: ResponsiveCenter(
          child: Form(
            key: _formKey,
            autovalidateMode: AutovalidateMode.onUserInteraction,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextFormField(
                          controller: _nameController,
                          textInputAction: TextInputAction.next,
                          decoration: InputDecoration(
                            labelText: isSupplier
                                ? l10n.supplier
                                : l10n.customer,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          validator: (v) => v == null || v.trim().isEmpty
                              ? l10n.required
                              : null,
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _phoneController,
                          textInputAction: TextInputAction.next,
                          textDirection: TextDirection.ltr,
                          decoration: InputDecoration(
                            labelText: l10n.phone,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          keyboardType: TextInputType.phone,
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _emailController,
                          textInputAction: TextInputAction.next,
                          textDirection: TextDirection.ltr,
                          decoration: InputDecoration(
                            labelText: l10n.email,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          keyboardType: TextInputType.emailAddress,
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _addressController,
                          decoration: InputDecoration(
                            labelText: l10n.address,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _notesController,
                          decoration: InputDecoration(
                            labelText: l10n.notes,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          maxLines: 2,
                        ),
                        const SizedBox(height: 16),
                        DropdownButtonFormField<String>(
                          initialValue: _type,
                          items: [
                            DropdownMenuItem(
                              value: 'customer',
                              child: Text(l10n.customer),
                            ),
                            DropdownMenuItem(
                              value: 'supplier',
                              child: Text(l10n.supplier),
                            ),
                          ],
                          onChanged: (value) => setState(() => _type = value!),
                          decoration: InputDecoration(
                            labelText: l10n.type,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                        if (_type == 'customer' &&
                            _wholesalePricingEnabled) ...[
                          const SizedBox(height: 16),
                          DropdownButtonFormField<String>(
                            initialValue: _pricingCategory,
                            decoration: InputDecoration(
                              labelText: l10n.pricingCategory,
                              helperText: l10n.pricingCategoryCustomerDesc,
                              prefixIcon: const Icon(
                                Icons.price_change_outlined,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            items: [
                              DropdownMenuItem(
                                value: Contact.categoryRetail,
                                child: Text(l10n.retail),
                              ),
                              DropdownMenuItem(
                                value: Contact.categoryWholesale,
                                child: Text(l10n.wholesale),
                              ),
                            ],
                            onChanged: (val) {
                              if (val != null) {
                                setState(() => _pricingCategory = val);
                              }
                            },
                          ),
                        ],
                        if (_type == 'customer' &&
                            (_canSetCreditLimit ||
                                widget.contact?.creditLimit != null)) ...[
                          const SizedBox(height: 16),
                          TextFormField(
                            controller: _creditLimitController,
                            enabled: _canSetCreditLimit,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            inputFormatters: [AmountInputFormatter()],
                            decoration: InputDecoration(
                              labelText: l10n.creditLimit,
                              helperText: l10n.creditLimitHint,
                              prefixIcon: const Icon(
                                Icons.credit_score_outlined,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            validator: (v) {
                              final t = v?.trim() ?? '';
                              if (t.isEmpty) return null;
                              final n = NumberInput.parse(t);
                              return n == null || n < 0
                                  ? l10n.invalidAmount
                                  : null;
                            },
                          ),
                        ],
                        if (isEdit) ...[
                          const SizedBox(height: 12),
                          SwitchListTile(
                            title: Text(_active ? l10n.active : l10n.inactive),
                            value: _active,
                            onChanged: (v) => setState(() => _active = v),
                            contentPadding: EdgeInsets.zero,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: FilledButton(
                    onPressed: _saving ? null : _save,
                    style: FilledButton.styleFrom(
                      backgroundColor: primaryColor,
                      foregroundColor: Theme.of(context).colorScheme.onPrimary,
                    ),
                    child: _saving
                        ? SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Theme.of(context).colorScheme.onPrimary,
                            ),
                          )
                        : Text(
                            isEdit
                                ? l10n.saveChanges
                                : (isSupplier
                                      ? l10n.saveSupplier
                                      : l10n.saveCustomer),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
