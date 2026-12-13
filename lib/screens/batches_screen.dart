import 'package:flutter/material.dart';

import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/product.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/batch_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/number_input.dart';
import '../widgets/app_date_picker.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

/// S4-04: batches expiring soon (derived remaining, FEFO) and adding batch
/// labels to received stock. Rules in [BatchService].
class BatchesScreen extends StatefulWidget {
  const BatchesScreen({super.key});

  @override
  State<BatchesScreen> createState() => _BatchesScreenState();
}

class _BatchesScreenState extends State<BatchesScreen> {
  int _days = 30;
  List<BatchBalance> _rows = const [];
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
      final r = await BatchService.expiring(withinDays: _days);
      if (!mounted) return;
      setState(() {
        _rows = r;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = ErrorUtils.getFriendlyErrorMessage(
          e,
          l10n: AppLocalizations.of(context),
        );
      });
    }
  }

  Future<void> _run(Future<void> Function() body) async {
    try {
      await body();
    } catch (e) {
      if (mounted) {
        final l10n = AppLocalizations.of(context);
        AppSnackBar.show(
          context,
          e is BatchException
              ? l10n.batchErrorMessage(e.code)
              : ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n),
          severity: AppSnackBarSeverity.error,
        );
      }
    }
    await _load();
  }

  Future<void> _add() async {
    final l10n = AppLocalizations.of(context);
    final products = await DatabaseHelper.instance.getAllProducts(
      type: Product.typeProduct,
    );
    if (!mounted || products.isEmpty) return;
    int? pid = products.first.id;
    DateTime? expiry;
    final no = TextEditingController();
    final qty = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(l10n.addBatch),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<int>(
                  initialValue: pid,
                  isExpanded: true,
                  items: [
                    for (final p in products)
                      DropdownMenuItem(value: p.id, child: Text(p.name)),
                  ],
                  onChanged: (v) => setLocal(() => pid = v),
                ),
                TextField(
                  controller: no,
                  decoration: InputDecoration(labelText: l10n.batchNo),
                ),
                TextField(
                  controller: qty,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(labelText: l10n.quantity),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.expiryDate),
                  subtitle: Text(
                    expiry == null ? '-' : FormatUtils.formatDate(expiry!),
                  ),
                  trailing: const Icon(Icons.event),
                  onTap: () async {
                    final now = DateTime.now();
                    final d = await AppDatePicker.show(
                      context: ctx,
                      initialDate: expiry ?? now,
                      firstDate: DateTime(now.year - 5),
                      lastDate: DateTime(now.year + 20),
                    );
                    if (d != null) setLocal(() => expiry = d);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l10n.save),
            ),
          ],
        ),
      ),
    );
    final q = NumberInput.parse(qty.text);
    final n = no.text;
    no.dispose();
    qty.dispose();
    if (ok != true || pid == null) return;
    await _run(
      () => BatchService.add(
        productId: pid!,
        batchNo: n,
        quantity: q ?? 0,
        expiryDate: expiry,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final canEdit = AccessGuard.can(PermissionRegistry.stockAdjust);
    final today = DateTime.now();
    return ScreenAccessGate(
      screenType: BatchesScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.batchesTitle)),
        floatingActionButton: canEdit
            ? FloatingActionButton.extended(
                onPressed: _add,
                icon: const Icon(Icons.add),
                label: Text(l10n.addBatch),
              )
            : null,
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                  children: [
                    Row(
                      children: [
                        Expanded(child: Text(l10n.expiringWithinDays)),
                        DropdownButton<int>(
                          value: _days,
                          items: [
                            for (final d in const [7, 30, 90, 365])
                              DropdownMenuItem(
                                value: d,
                                child: Text(FormatUtils.formatQuantity(d)),
                              ),
                          ],
                          onChanged: (v) {
                            _days = v ?? _days;
                            _load();
                          },
                        ),
                      ],
                    ),
                    Text(
                      l10n.batchesHint,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    if (_rows.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Center(child: Text(l10n.noExpiringBatches)),
                      ),
                    for (final r in _rows)
                      ListTile(
                        title: Text(
                          '${r.batch.productName ?? ''} · ${r.batch.batchNo}',
                        ),
                        subtitle: Text(
                          [
                            '${l10n.expiryDate}: ${FormatUtils.formatDate(r.batch.expiryDate!)}',
                            if (r.batch.expiryDate!.isBefore(
                              DateTime(today.year, today.month, today.day),
                            ))
                              l10n.expiredLabel,
                          ].join(' · '),
                        ),
                        trailing: Text(
                          '${l10n.batchRemaining}: ${FormatUtils.formatQuantity(r.remaining)}',
                        ),
                        onLongPress: canEdit
                            ? () =>
                                  _run(() => BatchService.voidBatch(r.batch.id))
                            : null,
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
