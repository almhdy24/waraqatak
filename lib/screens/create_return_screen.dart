import 'package:flutter/material.dart';

import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/document.dart';
import '../models/payment_method.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/document_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/number_input.dart';
import '../widgets/app_confirm_dialog.dart';
import '../widgets/app_design_tokens.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

/// S2-03: creates a sales return (from an issued invoice) or a purchase
/// return (from an issued purchase). Quantities are capped by what is still
/// returnable; prices and units come from the original lines (database
/// layer). Pops with the new return's id.
class CreateReturnScreen extends StatefulWidget {
  final int originalDocumentId;
  const CreateReturnScreen({super.key, required this.originalDocumentId});

  @override
  State<CreateReturnScreen> createState() => _CreateReturnScreenState();
}

class _CreateReturnScreenState extends State<CreateReturnScreen> {
  Document? _original;
  String? _returnType;
  List<ReturnableLine> _lines = const [];
  List<PaymentMethod> _methods = const [];
  final Map<int, TextEditingController> _qty = {};
  final _notes = TextEditingController();
  String? _refundMethod;
  bool _loading = true;
  bool _saving = false;
  ({double total, double credit, double refund})? _preview;
  int _previewSeq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _qty.values) {
      c.dispose();
    }
    _notes.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final db = DatabaseHelper.instance;
    try {
      final original = await db.getDocumentById(widget.originalDocumentId);
      final type = original == null
          ? null
          : DocumentService.returnTypeFor(original);
      final lines = type == null
          ? const <ReturnableLine>[]
          : await DocumentService.getReturnableLines(original!.id!);
      final methods = await db.getEnabledPaymentMethods();
      if (!mounted) return;
      setState(() {
        _original = original;
        _returnType = type;
        _lines = lines;
        _methods = methods;
        // S2-R3: never the original's (possibly disabled) method.
        _refundMethod = DocumentService.defaultRefundMethod([
          for (final m in methods) m.key,
        ]);
        for (final l in lines) {
          _qty[l.item.id!] = TextEditingController();
        }
        _loading = false;
      });
      _refreshPreview();
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      AppSnackBar.show(
        context,
        ErrorUtils.getFriendlyErrorMessage(
          e,
          l10n: AppLocalizations.of(context),
        ),
        severity: AppSnackBarSeverity.error,
      );
    }
  }

  /// Entered quantities; null when one exceeds what is returnable.
  Map<int, double>? _entered() {
    final out = <int, double>{};
    for (final l in _lines) {
      final typed = NumberInput.parse(_qty[l.item.id!]!.text) ?? 0;
      if (typed <= 0) continue;
      final q = DocumentService.snapReturnQuantity(typed, l.remaining);
      if (q > l.remaining + 1e-9) return null;
      out[l.item.id!] = q;
    }
    return out;
  }

  /// S2-R3: preview from the same stored amounts as the database.
  void _step(TextEditingController ctrl, int delta, double remaining) {
    final current = NumberInput.parse(ctrl.text) ?? 0;
    final next = (current + delta).clamp(0, remaining).toDouble();
    ctrl.text = next == 0 ? '' : NumberInput.formatForInput(next);
    _refreshPreview();
  }

  Future<void> _refreshPreview() async {
    final original = _original;
    final entered = _entered();
    final seq = ++_previewSeq;
    if (original == null || entered == null) {
      setState(() => _preview = null);
      return;
    }
    try {
      final p = await DocumentService.previewReturn(original, _lines, entered);
      if (!mounted || seq != _previewSeq) return;
      setState(() => _preview = p);
    } catch (e) {
      if (!mounted || seq != _previewSeq) return;
      setState(() => _preview = null);
      AppSnackBar.show(
        context,
        ErrorUtils.getFriendlyErrorMessage(
          e,
          l10n: AppLocalizations.of(context),
        ),
        severity: AppSnackBarSeverity.error,
      );
    }
  }

  bool get _refundBlocked =>
      (_preview?.refund ?? 0) > 0 &&
      !AccessGuard.can(PermissionRegistry.paymentsRecord);

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    final original = _original!;
    final entered = _entered();
    if (entered == null) {
      AppSnackBar.show(
        context,
        l10n.invalidReturnQuantity,
        severity: AppSnackBarSeverity.warning,
      );
      return;
    }
    if (entered.isEmpty) {
      AppSnackBar.show(
        context,
        l10n.selectReturnQuantity,
        severity: AppSnackBarSeverity.warning,
      );
      return;
    }
    final preview = await DocumentService.previewReturn(
      original,
      _lines,
      entered,
    );
    if (!mounted) return;
    if (preview.refund > 0 &&
        !AccessGuard.can(PermissionRegistry.paymentsRecord)) {
      AppSnackBar.show(
        context,
        l10n.returnErrorMessage(ReturnDocumentException.refundNeedsPayments),
        severity: AppSnackBarSeverity.error,
      );
      return;
    }
    final sym = original.currencySymbol;
    final ok = await AppConfirmDialog.show(
      context,
      title: l10n.confirmReturnTitle,
      message:
          '${l10n.confirmReturnMessage('${FormatUtils.formatMoney(preview.total)} $sym')}\n'
          '${_splitText(l10n, preview, sym)}',
      confirmLabel: l10n.confirm,
      icon: Icons.assignment_return_rounded,
    );
    if (!ok || !mounted) return;
    setState(() => _saving = true);
    try {
      final id = await DocumentService.createReturn(
        type: _returnType!,
        originalDocumentId: original.id!,
        lines: [
          for (final e in entered.entries)
            ReturnLineInput(originalItemId: e.key, quantity: e.value),
        ],
        notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
        refundMethod: preview.refund > 0 ? _refundMethod : null,
      );
      if (!mounted) return;
      AppSnackBar.show(
        context,
        l10n.returnCreated,
        severity: AppSnackBarSeverity.success,
      );
      Navigator.pop(context, id);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnackBar.show(
        context,
        ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n),
        severity: AppSnackBarSeverity.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final original = _original;
    final type = _returnType;
    final title = type == DocumentTypes.purchaseReturn
        ? l10n.purchaseReturn
        : l10n.salesReturn;

    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.createReturn)),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final allowed = type != null && DocumentService.canCreateReturn(type);
    final anyLeft = _lines.any((l) => l.remaining > 0);
    if (original == null || !allowed || !anyLeft) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.createReturn)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(AppDesignTokens.space24),
            child: Text(
              allowed || original == null
                  ? l10n.noReturnableItems
                  : l10n.accessDeniedTitle,
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    final preview = _entered() == null ? null : _preview;
    final sym = original.currencySymbol;
    final showRefund = (preview?.refund ?? 0) > 0;

    return Scaffold(
      appBar: AppBar(
        title: Text('$title • ${original.documentNumber}'),
        centerTitle: true,
      ),
      body: ResponsiveCenter(
        child: ListView(
          padding: const EdgeInsets.all(AppDesignTokens.space16),
          children: [
            Text(l10n.returnItemsHint, style: theme.textTheme.bodyMedium),
            const SizedBox(height: AppDesignTokens.space12),
            for (final l in _lines) _lineCard(l, l10n, theme),
            const SizedBox(height: AppDesignTokens.space12),
            if (showRefund && _refundBlocked)
              Text(
                l10n.returnErrorMessage(
                  ReturnDocumentException.refundNeedsPayments,
                ),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            if (showRefund && !_refundBlocked && _methods.isNotEmpty)
              DropdownButtonFormField<String>(
                initialValue: _methods.any((m) => m.key == _refundMethod)
                    ? _refundMethod
                    : null,
                decoration: InputDecoration(
                  labelText: l10n.refundMethod,
                  helperText: l10n.refundMethodHint,
                  helperMaxLines: 3,
                  border: const OutlineInputBorder(),
                ),
                items: [
                  for (final m in _methods)
                    DropdownMenuItem(
                      value: m.key,
                      child: Text(m.label(l10n.langCode)),
                    ),
                ],
                onChanged: (v) => setState(() => _refundMethod = v),
              ),
            const SizedBox(height: AppDesignTokens.space12),
            TextField(
              controller: _notes,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: l10n.reason,
                hintText: l10n.returnReasonHint,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppDesignTokens.space16),
            Card(
              child: ListTile(
                leading: const Icon(Icons.assignment_return_rounded),
                title: Text(l10n.estimatedReturnTotal),
                subtitle: preview == null
                    ? null
                    : Text(_splitText(l10n, preview, sym)),
                // Narrow phones / large text: scale down, never overflow
                // or cut the amount.
                trailing: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerEnd,
                    child: Text(
                      preview == null
                          ? l10n.invalidReturnQuantity
                          : '${FormatUtils.formatMoney(preview.total)} $sym',
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: preview == null ? theme.colorScheme.error : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppDesignTokens.space16),
            FilledButton.icon(
              onPressed: _saving || _refundBlocked ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: AppDesignTokens.icon18,
                      height: AppDesignTokens.icon18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.check_rounded),
              label: Text(l10n.save),
            ),
          ],
        ),
      ),
    );
  }

  String _splitText(
    AppLocalizations l10n,
    ({double total, double credit, double refund}) p,
    String sym,
  ) => l10n.returnSettlementSplit(
    '${FormatUtils.formatMoney(p.credit)} $sym',
    '${FormatUtils.formatMoney(p.refund)} $sym',
  );

  Widget _lineCard(ReturnableLine l, AppLocalizations l10n, ThemeData theme) {
    final unit = l.item.saleUnit;
    final ctrl = _qty[l.item.id!]!;
    final enabled = l.remaining > 0;
    return Card(
      margin: const EdgeInsets.only(bottom: AppDesignTokens.space8),
      child: Padding(
        padding: const EdgeInsets.all(AppDesignTokens.space12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.item.description, style: theme.textTheme.titleSmall),
            const SizedBox(height: AppDesignTokens.space4),
            Text(
              l10n.returnableOf(
                FormatUtils.formatQuantity(l.remaining, unit: unit),
                FormatUtils.formatQuantity(l.item.quantity, unit: unit),
              ),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: AppDesignTokens.space8),
            Row(
              children: [
                // UX-1 R-02: −/+ like the POS cart, clamped to 0..remaining.
                IconButton(
                  key: ValueKey('return_minus_${l.item.id}'),
                  tooltip: l10n.decreaseQuantity,
                  icon: const Icon(Icons.remove),
                  onPressed: enabled
                      ? () => _step(ctrl, -1, l.remaining)
                      : null,
                ),
                Expanded(
                  child: TextField(
                    controller: ctrl,
                    enabled: enabled,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: [AmountInputFormatter()],
                    decoration: InputDecoration(
                      labelText: l10n.quantity,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (_) => _refreshPreview(),
                  ),
                ),
                IconButton(
                  key: ValueKey('return_plus_${l.item.id}'),
                  tooltip: l10n.increaseQuantity,
                  icon: const Icon(Icons.add),
                  onPressed: enabled ? () => _step(ctrl, 1, l.remaining) : null,
                ),
                const SizedBox(width: AppDesignTokens.space8),
                TextButton(
                  onPressed: enabled
                      ? () {
                          ctrl.text = NumberInput.formatForInput(l.remaining);
                          _refreshPreview();
                        }
                      : null,
                  child: Text(l10n.returnAllQuantity),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
