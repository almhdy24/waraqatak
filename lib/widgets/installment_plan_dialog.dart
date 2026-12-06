import 'package:flutter/material.dart';
import '../localization/app_localizations.dart';
import '../models/currency.dart';
import '../models/document.dart';
import '../models/installment.dart';
import '../services/installment_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/number_input.dart';
import 'app_date_picker.dart';
import 'app_snackbar.dart';

/// S2-12: creates an installment plan for the invoice's remaining balance,
/// with a live preview of the schedule. Returns true when a plan was saved.
class InstallmentPlanDialog extends StatefulWidget {
  final Document invoice;
  const InstallmentPlanDialog({super.key, required this.invoice});

  static Future<bool> show(BuildContext context, Document invoice) async =>
      await showDialog<bool>(
        context: context,
        builder: (_) => InstallmentPlanDialog(invoice: invoice),
      ) ==
      true;

  @override
  State<InstallmentPlanDialog> createState() => _InstallmentPlanDialogState();
}

class _InstallmentPlanDialogState extends State<InstallmentPlanDialog> {
  final _countCtrl = TextEditingController(text: '3');
  String _frequency = InstallmentFrequency.monthly;
  late DateTime _firstDue;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final base = widget.invoice.date.isAfter(now) ? widget.invoice.date : now;
    _firstDue = InstallmentScheduler.dueDate(
      DateTime(base.year, base.month, base.day),
      InstallmentFrequency.monthly,
      1,
    );
  }

  @override
  void dispose() {
    _countCtrl.dispose();
    super.dispose();
  }

  int? get _count {
    final v = NumberInput.parse(_countCtrl.text);
    if (v == null || v != v.roundToDouble()) return null;
    return v.round();
  }

  List<({DateTime due, double amount})>? _preview() {
    final c = _count;
    if (c == null) return null;
    try {
      return InstallmentScheduler.generate(
        total: widget.invoice.remaining,
        count: c,
        firstDue: _firstDue,
        frequency: _frequency,
        digits: Currency.decimalDigitsForCode(widget.invoice.currencyCode),
      );
    } on InstallmentException {
      return null;
    }
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    final c = _count;
    if (c == null) return;
    setState(() => _saving = true);
    try {
      await InstallmentService.instance.createPlan(
        documentId: widget.invoice.id!,
        count: c,
        firstDueDate: _firstDue,
        frequency: _frequency,
      );
      if (mounted) Navigator.pop(context, true);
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
    final preview = _preview();
    final cur = widget.invoice.currencyCode;
    return AlertDialog(
      title: Text(l10n.createInstallmentPlan),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${l10n.remaining}: ${FormatUtils.formatMoney(widget.invoice.remaining)} $cur',
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _countCtrl,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: l10n.installmentCount),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: _frequency,
              decoration: InputDecoration(labelText: l10n.installmentFrequency),
              items: [
                DropdownMenuItem(
                  value: InstallmentFrequency.monthly,
                  child: Text(l10n.frequencyMonthly),
                ),
                DropdownMenuItem(
                  value: InstallmentFrequency.weekly,
                  child: Text(l10n.frequencyWeekly),
                ),
              ],
              onChanged: (v) => setState(() => _frequency = v ?? _frequency),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.firstDueDate),
              subtitle: Text(FormatUtils.formatDate(_firstDue)),
              trailing: const Icon(Icons.calendar_today_outlined),
              onTap: () async {
                final d = widget.invoice.date;
                final picked = await AppDatePicker.show(
                  context: context,
                  initialDate: _firstDue,
                  firstDate: DateTime(d.year, d.month, d.day),
                );
                if (picked != null) setState(() => _firstDue = picked);
              },
            ),
            Text(
              l10n.installmentsHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (preview != null) ...[
              const SizedBox(height: 8),
              for (final p in preview)
                Text(
                  '${FormatUtils.formatDate(p.due)}  ·  ${FormatUtils.formatMoney(p.amount)} $cur',
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: (_saving || preview == null) ? null : _save,
          child: Text(l10n.save),
        ),
      ],
    );
  }
}
