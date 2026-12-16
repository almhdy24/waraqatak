import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../database/database_helper.dart';
import '../services/accounting/ledger_service.dart';
import '../localization/app_localizations.dart';
import '../models/business.dart';
import '../models/currency.dart';
import '../services/business_logo_draft.dart';
import '../services/reference_pricing_service.dart';
import 'financial_settings_screen.dart';
import 'payment_methods_screen.dart';
import '../widgets/app_icons.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_confirm_dialog.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';
import '../utils/number_input.dart';
import '../services/analytics/v2/product_analytics.dart';

class BusinessSetupScreen extends StatefulWidget {
  const BusinessSetupScreen({super.key});

  @override
  State<BusinessSetupScreen> createState() => _BusinessSetupScreenState();
}

class _BusinessSetupScreenState extends State<BusinessSetupScreen> {
  final _formKey = GlobalKey<FormState>();

  final _nameController = TextEditingController();
  final _ownerController = TextEditingController();
  final _phoneController = TextEditingController();
  final _addressController = TextEditingController();
  final _emailController = TextEditingController();
  final _taxRateController = TextEditingController(text: '0');

  String _currencyCode = 'SDG';
  String? _logoPath;
  final _logoDraft = BusinessLogoDraft();
  bool _pickingLogo = false;
  Business? _existing;
  bool _isCurrencyLocked = false;
  bool _hasRates = false;
  bool _loading = true;
  bool _loadFailed = false;
  bool _saving = false;
  bool _setupEdited = false;

  bool get _hasSetupInput =>
      _existing == null &&
      (_nameController.text.isNotEmpty ||
          _ownerController.text.isNotEmpty ||
          _phoneController.text.isNotEmpty ||
          _addressController.text.isNotEmpty ||
          _emailController.text.isNotEmpty ||
          _logoPath != null ||
          _currencyCode != 'SDG');

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    if (!_saving) unawaited(_logoDraft.discard());
    _nameController.dispose();
    _ownerController.dispose();
    _phoneController.dispose();
    _addressController.dispose();
    _emailController.dispose();
    _taxRateController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final business = await DatabaseHelper.instance.getFirstBusiness();
      final isLocked = await DatabaseHelper.instance.isCurrencyLocked();
      final hasRates = await ReferencePricingService.hasRates();
      if (!mounted) return;
      setState(() {
        _existing = business;
        _isCurrencyLocked = isLocked;
        _hasRates = hasRates;
        if (business != null) {
          _nameController.text = business.name;
          _ownerController.text = business.ownerName;
          _phoneController.text = business.phone;
          _addressController.text = business.address;
          _emailController.text = business.email ?? '';
          _taxRateController.text = NumberInput.formatForInput(
            business.taxRate,
            maxDecimals: 2,
          );
          _logoPath = business.logoPath;
          _currencyCode = business.currencyCode;
        }
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  Future<void> _pickLogo() async {
    if (_saving || _pickingLogo) return;
    setState(() => _pickingLogo = true);
    try {
      final file = await FilePicker.pickFile(type: FileType.image);
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) throw Exception('No data');
      final directory = await getApplicationDocumentsDirectory();
      if (!mounted) return;
      final path = await _logoDraft.replace(directory, bytes);
      if (!mounted) {
        await _logoDraft.discard();
        return;
      }
      setState(() => _logoPath = path);
    } catch (_) {
      if (!mounted) return;
      AppSnackBar.show(
        context,
        AppLocalizations.of(context).logoLoadFailed,
        severity: AppSnackBarSeverity.error,
      );
    } finally {
      if (mounted) setState(() => _pickingLogo = false);
    }
  }

  void _removeLogo() {
    if (_saving || _pickingLogo) return;
    unawaited(_logoDraft.discard());
    setState(() => _logoPath = null);
  }

  Future<void> _save() async {
    if (_saving || _pickingLogo || !_formKey.currentState!.validate()) return;

    if (!_isCurrencyLocked) {
      final currencyChanged =
          _existing == null || _existing!.currencyCode != _currencyCode;
      if (currencyChanged) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(AppLocalizations.of(ctx).currencyConfirmTitle),
            content: Text(
              AppLocalizations.of(ctx).currencyConfirmMessage(_currencyCode),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(AppLocalizations.of(ctx).cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(AppLocalizations.of(ctx).confirm),
              ),
            ],
          ),
        );
        if (!mounted || confirmed != true) return;
      }
    }

    setState(() => _saving = true);

    final business = _existing != null
        ? _existing!.copyWith(
            name: _nameController.text.trim(),
            ownerName: _ownerController.text.trim(),
            phone: _phoneController.text.trim(),
            address: _addressController.text.trim(),
            email: _emailController.text.trim().isEmpty
                ? null
                : _emailController.text.trim(),
            logoPath: _logoPath,
            clearLogoPath: _logoPath == null,
            currencyCode: _currencyCode,
            taxRate:
                NumberInput.parse(_taxRateController.text) ??
                _existing!.taxRate,
          )
        : Business(
            name: _nameController.text.trim(),
            ownerName: _ownerController.text.trim(),
            phone: _phoneController.text.trim(),
            address: _addressController.text.trim(),
            email: _emailController.text.trim().isEmpty
                ? null
                : _emailController.text.trim(),
            logoPath: _logoPath,
            currencyCode: _currencyCode,
            taxRate: NumberInput.parse(_taxRateController.text) ?? 0,
          );

    try {
      if (business.id == null) {
        await DatabaseHelper.instance.insertBusiness(business);
        // S1-14: a genuinely fresh install (no documents yet) reads its
        // reports from the persisted journal from day one. Existing installs
        // keep the derived ledger until the user accepts the switch prompt.
        try {
          await LedgerService.enableForFreshInstall();
        } catch (_) {
          // advisory default only; reports stay on the derived ledger
        }
      } else {
        final updated = await DatabaseHelper.instance.updateBusiness(business);
        if (updated != 1) throw StateError('Business was not updated');
      }
      await _logoDraft.committed(
        _existing?.logoPath,
        business.logoPath,
        getApplicationDocumentsDirectory,
      );
      ProductAnalytics.instance.milestone(PaMilestone.onboardingDone);
      ProductAnalytics.instance.flowCompleted(const ['onboarding']);
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (_) {
      if (!mounted) return;
      AppSnackBar.show(
        context,
        AppLocalizations.of(context).businessSaveError,
        severity: AppSnackBarSeverity.error,
      );
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      } else {
        await _logoDraft.discard();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final primaryColor = Theme.of(context).colorScheme.primary;

    if (_loading) {
      return Scaffold(body: AppLoadingView(message: l10n.loadingBusiness));
    }
    if (_loadFailed) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.businessData)),
        body: Center(
          child: SingleChildScrollView(
            child: AppErrorState(
              message: l10n.businessLoadError,
              onRetry: () {
                setState(() {
                  _loading = true;
                  _loadFailed = false;
                });
                _load();
              },
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(l10n.businessData), centerTitle: true),
      body: ResponsiveCenter(
        child: Form(
          key: _formKey,
          canPop: !_saving && !_hasSetupInput,
          onChanged: () {
            final edited = _hasSetupInput;
            if (_setupEdited != edited) setState(() => _setupEdited = edited);
          },
          onPopInvokedWithResult: (didPop, result) async {
            if (didPop || _saving) return;
            final discard = await AppConfirmDialog.show(
              context,
              title: l10n.unsavedChangesTitle,
              message: l10n.unsavedChangesMessage,
              confirmLabel: l10n.discardChanges,
              isDestructive: true,
            );
            if (discard && context.mounted) Navigator.pop(context);
          },
          autovalidateMode: AutovalidateMode.onUserInteraction,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // ── Section 1: Business Identity & Contact ──
              _sectionHeader(l10n.basicInfo, Icons.business_outlined),
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextFormField(
                        controller: _nameController,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: l10n.businessName,
                          prefixIcon: const Icon(
                            Icons.storefront_outlined,
                            size: 20,
                          ),
                          border: const OutlineInputBorder(),
                        ),
                        validator: (v) => v == null || v.trim().isEmpty
                            ? l10n.required
                            : null,
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _ownerController,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: l10n.ownerName,
                          prefixIcon: const Icon(
                            Icons.person_outline,
                            size: 20,
                          ),
                          border: const OutlineInputBorder(),
                        ),
                        validator: (v) => v == null || v.trim().isEmpty
                            ? l10n.required
                            : null,
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _phoneController,
                        textDirection: TextDirection.ltr,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: l10n.phone,
                          prefixIcon: const Icon(
                            Icons.phone_outlined,
                            size: 20,
                          ),
                          border: const OutlineInputBorder(),
                        ),
                        keyboardType: TextInputType.phone,
                        validator: (v) => v == null || v.trim().isEmpty
                            ? l10n.required
                            : null,
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _addressController,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: l10n.address,
                          prefixIcon: const Icon(
                            Icons.location_on_outlined,
                            size: 20,
                          ),
                          border: const OutlineInputBorder(),
                        ),
                        validator: (v) => v == null || v.trim().isEmpty
                            ? l10n.required
                            : null,
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _emailController,
                        textDirection: TextDirection.ltr,
                        decoration: InputDecoration(
                          labelText: l10n.email,
                          prefixIcon: const Icon(
                            Icons.email_outlined,
                            size: 20,
                          ),
                          border: const OutlineInputBorder(),
                        ),
                        keyboardType: TextInputType.emailAddress,
                        validator: (v) {
                          if (v == null || v.trim().isEmpty) return null;
                          final emailRegExp = RegExp(
                            r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
                          );
                          return emailRegExp.hasMatch(v.trim())
                              ? null
                              : l10n.invalidAmount;
                        },
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),

              // ── Section 2: Logo & Visual Branding ──
              _sectionHeader(l10n.visualBranding, Icons.image_outlined),
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      if (_logoPath != null && File(_logoPath!).existsSync())
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.file(
                            File(_logoPath!),
                            width: 72,
                            height: 72,
                            fit: BoxFit.cover,
                          ),
                        )
                      else
                        Container(
                          width: 72,
                          height: 72,
                          decoration: BoxDecoration(
                            color: Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest
                                .withValues(alpha: 0.5),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(
                            Icons.business_outlined,
                            size: 36,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                        ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.businessLogo,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                OutlinedButton.icon(
                                  onPressed: _saving || _pickingLogo ? null : _pickLogo,
                                  icon: const Icon(Icons.upload_file, size: 18),
                                  label: Text(l10n.changeLogo),
                                  style: OutlinedButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ),
                                if (_logoPath != null)
                                  TextButton(
                                    onPressed: _saving || _pickingLogo ? null : _removeLogo,
                                    style: TextButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      foregroundColor: Theme.of(context)
                                          .colorScheme
                                          .error,
                                    ),
                                    child: Text(l10n.removeLogo),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),

              // ── Section 3: Financial Defaults & Currency ──
              _sectionHeader(
                l10n.financialDefaults,
                Icons.account_balance_outlined,
              ),
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      DropdownButtonFormField<String>(
                        key: ValueKey('currency_dropdown_$_currencyCode'),
                        initialValue: _currencyCode,
                        isExpanded: true,
                        items: Currency.supportedCurrencies.map((currency) {
                          return DropdownMenuItem<String>(
                            value: currency.code,
                            child: Text(
                              '${l10n.isArabic ? currency.nameAr : currency.nameEn} (\u2068${currency.symbol}\u2069)',
                            ),
                          );
                        }).toList(),
                        onChanged: (_isCurrencyLocked || _hasRates)
                            ? null
                            : (value) {
                                setState(() => _currencyCode = value!);
                              },
                        decoration: InputDecoration(
                          labelText: l10n.currency,
                          prefixIcon: Icon(
                            (_isCurrencyLocked || _hasRates)
                                ? Icons.lock_outline
                                : Icons.currency_exchange,
                            size: 20,
                            color: (_isCurrencyLocked || _hasRates)
                                ? Theme.of(context).colorScheme.outline
                                : null,
                          ),
                          helperText: _hasRates
                              ? l10n.currencyChangeBlockedByRates
                              : (_isCurrencyLocked
                                    ? l10n.currencyLockedNote
                                    : l10n.currencyInitialWarningNote),
                          helperMaxLines: 5,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Divider(),
                      const SizedBox(height: 6),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.receipt_long_outlined,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        title: Text(
                          l10n.legalAndTaxInfo,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                        subtitle: Text(
                          _existing?.taxesEnabled == true
                              ? '${l10n.taxesEnabledActive} • ${l10n.taxId}: ${_existing?.taxId ?? l10n.notConfigured}'
                              : '${l10n.taxesDisabledInactive} • ${l10n.taxSettingsManagedInFinancial}',
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                        ),
                        trailing: Icon(AppIcons.chevronForward(context)),
                        onTap: () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const FinancialSettingsScreen(),
                            ),
                          );
                          _load();
                        },
                      ),
                      const Divider(),
                      const SizedBox(height: 6),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.payments_outlined,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        title: Text(
                          l10n.paymentMethods,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                        subtitle: Text(
                          l10n.configurePaymentMethods,
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                        ),
                        trailing: Icon(AppIcons.chevronForward(context)),
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const PaymentMethodsScreen(),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton(
                  onPressed: _saving || _pickingLogo ? null : _save,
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
                      : Text(l10n.save),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionHeader(String title, IconData icon) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 8),
          Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 14,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ],
      ),
    );
  }
}
