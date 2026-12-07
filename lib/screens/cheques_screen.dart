import 'package:flutter/material.dart';
import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/cheque.dart';
import '../models/contact.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/cheque_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/number_input.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_confirm_dialog.dart';
import '../widgets/app_date_picker.dart';
import '../widgets/app_design_tokens.dart';
import '../widgets/app_empty_state.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/app_status_colors.dart';
import '../widgets/responsive.dart';

/// S2-14: post-dated cheques register (pending first by due date).
class ChequesScreen extends StatefulWidget {
  const ChequesScreen({super.key});

  @override
  State<ChequesScreen> createState() => _ChequesScreenState();
}

class _ChequesScreenState extends State<ChequesScreen> {
  List<Cheque> _rows = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await ChequeService.instance.list();
      rows.sort((a, b) {
        final ap = a.isPending ? 0 : 1;
        final bp = b.isPending ? 0 : 1;
        if (ap != bp) return ap - bp;
        return a.isPending
            ? a.dueDate.compareTo(b.dueDate)
            : b.dueDate.compareTo(a.dueDate);
      });
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.getFriendlyErrorMessage(
          e,
          l10n: AppLocalizations.of(context),
        );
        _loading = false;
      });
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    final l10n = AppLocalizations.of(context);
    try {
      await action();
      if (!mounted) return;
      AppSnackBar.show(
        context,
        l10n.operationSuccessful,
        severity: AppSnackBarSeverity.success,
      );
    } catch (e) {
      if (!mounted) return;
      AppSnackBar.show(
        context,
        ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n),
        severity: AppSnackBarSeverity.error,
      );
    }
    await _load();
  }

  Future<void> _action(Cheque c, String a) async {
    final l10n = AppLocalizations.of(context);
    final svc = ChequeService.instance;
    switch (a) {
      case 'clear':
        final ok = await AppConfirmDialog.show(
          context,
          title: l10n.clearCheque,
          message: l10n.clearChequeConfirm,
        );
        if (ok) await _run(() async => svc.clearCheque(c.id));
      case 'bounce':
        final ok = await AppConfirmDialog.show(
          context,
          title: l10n.bounceCheque,
          message: '${c.chequeNumber} · ${FormatUtils.formatMoney(c.amount)}',
          isDestructive: true,
        );
        if (ok) await _run(() => svc.bounceCheque(c.id));
      case 'cancel':
        final ok = await AppConfirmDialog.show(
          context,
          title: l10n.cancelCheque,
          message: '${c.chequeNumber} · ${FormatUtils.formatMoney(c.amount)}',
          isDestructive: true,
        );
        if (ok) await _run(() => svc.cancelCheque(c.id));
    }
  }

  Future<void> _add() async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => const _AddChequeDialog(),
    );
    if (saved == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final canClear = AccessGuard.can(PermissionRegistry.paymentsRecord);
    return ScreenAccessGate(
      screenType: ChequesScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.cheques), centerTitle: true),
        floatingActionButton: FloatingActionButton.extended(
          heroTag: 'fab_add_cheque',
          onPressed: _add,
          icon: const Icon(Icons.add),
          label: Text(l10n.addCheque),
        ),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : _rows.isEmpty
              ? AppEmptyState(icon: Icons.money_outlined, title: l10n.noCheques)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.all(AppDesignTokens.space16),
                    children: [for (final c in _rows) _tile(c, l10n, canClear)],
                  ),
                ),
        ),
      ),
    );
  }

  Widget _tile(Cheque c, AppLocalizations l10n, bool canClear) {
    final now = DateTime.now();
    final due =
        c.isPending &&
        !c.dueDate.isAfter(DateTime(now.year, now.month, now.day));
    final color = AppStatusColors.fg(context, switch (c.status) {
      ChequeStatus.cleared => AppStatus.success,
      ChequeStatus.bounced => AppStatus.danger,
      ChequeStatus.cancelled => AppStatus.neutral,
      _ => due ? AppStatus.warning : AppStatus.info,
    });
    final dir = c.direction == ChequeDirection.issued
        ? l10n.chequeIssued
        : l10n.chequeReceived;
    return Card(
      child: ListTile(
        leading: Icon(
          c.direction == ChequeDirection.issued
              ? Icons.call_made_outlined
              : Icons.call_received_outlined,
          color: color,
        ),
        title: Text('${c.chequeNumber} · ${c.contactName ?? ''}'),
        subtitle: Text(
          '$dir · ${FormatUtils.formatDate(c.dueDate)}'
          '${c.bankName == null ? '' : ' · ${c.bankName}'}'
          '${c.documentNumber == null ? '' : ' · ${c.documentNumber}'}\n'
          '${l10n.chequeStatusLabel(c.status)}',
        ),
        isThreeLine: true,
        trailing: c.isPending
            ? PopupMenuButton<String>(
                onSelected: (a) => _action(c, a),
                itemBuilder: (_) => [
                  if (canClear && due)
                    PopupMenuItem(
                      value: 'clear',
                      child: Text(l10n.clearCheque),
                    ),
                  PopupMenuItem(
                    value: 'bounce',
                    child: Text(l10n.bounceCheque),
                  ),
                  PopupMenuItem(
                    value: 'cancel',
                    child: Text(l10n.cancelCheque),
                  ),
                ],
                child: Text(
                  FormatUtils.formatMoney(c.amount),
                  style: TextStyle(fontWeight: FontWeight.bold, color: color),
                ),
              )
            : Text(
                FormatUtils.formatMoney(c.amount),
                style: TextStyle(color: color),
              ),
      ),
    );
  }
}

class _AddChequeDialog extends StatefulWidget {
  const _AddChequeDialog();

  @override
  State<_AddChequeDialog> createState() => _AddChequeDialogState();
}

class _AddChequeDialogState extends State<_AddChequeDialog> {
  final _number = TextEditingController();
  final _bank = TextEditingController();
  final _amount = TextEditingController();
  String _direction = ChequeDirection.received;
  List<Contact> _contacts = const [];
  int? _contactId;
  List<Map<String, Object?>> _docs = const [];
  int? _docId;
  DateTime _due = DateTime.now();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadContacts();
  }

  @override
  void dispose() {
    _number.dispose();
    _bank.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _loadContacts() async {
    final list = await DatabaseHelper.instance.getAllContacts(
      type: _direction == ChequeDirection.issued ? 'supplier' : 'customer',
    );
    if (!mounted) return;
    setState(() {
      _contacts = list;
      _contactId = null;
      _docs = const [];
      _docId = null;
    });
  }

  Future<void> _loadDocs() async {
    final id = _contactId;
    if (id == null) return;
    final docs = await DatabaseHelper.instance.getOpenDocumentsForContact(
      id,
      ChequeService.docTypeFor(_direction),
    );
    if (!mounted) return;
    setState(() {
      _docs = docs;
      _docId = null;
    });
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    final amount = NumberInput.parse(_amount.text);
    if (_contactId == null || amount == null) {
      AppSnackBar.show(
        context,
        l10n.chequeErrorMessage(ChequeException.invalidData),
        severity: AppSnackBarSeverity.warning,
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await ChequeService.instance.addCheque(
        direction: _direction,
        contactId: _contactId!,
        chequeNumber: _number.text,
        bankName: _bank.text,
        amount: amount,
        dueDate: _due,
        documentId: _docId,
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
    return AlertDialog(
      title: Text(l10n.addCheque),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<String>(
              initialValue: _direction,
              items: [
                DropdownMenuItem(
                  value: ChequeDirection.received,
                  child: Text(l10n.chequeReceived),
                ),
                DropdownMenuItem(
                  value: ChequeDirection.issued,
                  child: Text(l10n.chequeIssued),
                ),
              ],
              onChanged: (v) {
                if (v == null || v == _direction) return;
                setState(() => _direction = v);
                _loadContacts();
              },
            ),
            DropdownButtonFormField<int>(
              key: ValueKey('contact_$_direction'),
              initialValue: _contactId,
              isExpanded: true,
              decoration: InputDecoration(labelText: l10n.chequeParty),
              items: [
                for (final c in _contacts)
                  DropdownMenuItem(value: c.id, child: Text(c.name)),
              ],
              onChanged: (v) {
                setState(() => _contactId = v);
                _loadDocs();
              },
            ),
            if (_docs.isNotEmpty)
              DropdownButtonFormField<int?>(
                key: ValueKey('docs_$_contactId'),
                initialValue: _docId,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: l10n.chequeLinkedDocument,
                ),
                items: [
                  DropdownMenuItem<int?>(
                    value: null,
                    child: Text(l10n.chequeNoLinkedDocument),
                  ),
                  for (final d in _docs)
                    DropdownMenuItem<int?>(
                      value: d['id'] as int,
                      child: Text(
                        '${d['document_number']} · '
                        '${FormatUtils.formatMoney(d['remaining'] as num?)}',
                      ),
                    ),
                ],
                onChanged: (v) => setState(() => _docId = v),
              ),
            TextField(
              controller: _number,
              decoration: InputDecoration(labelText: l10n.chequeNumber),
            ),
            TextField(
              controller: _bank,
              decoration: InputDecoration(labelText: l10n.chequeBank),
            ),
            TextField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(labelText: l10n.amount),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.chequeDueDate),
              subtitle: Text(FormatUtils.formatDate(_due)),
              trailing: const Icon(Icons.calendar_today_outlined),
              onTap: () async {
                final picked = await AppDatePicker.show(
                  context: context,
                  initialDate: _due,
                );
                if (picked != null) setState(() => _due = picked);
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: Text(l10n.cancel),
        ),
        FilledButton(onPressed: _saving ? null : _save, child: Text(l10n.save)),
      ],
    );
  }
}
