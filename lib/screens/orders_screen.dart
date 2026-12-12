import 'package:flutter/material.dart';

import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/product.dart';
import '../services/document_service.dart';
import '../services/order_document_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/number_input.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

/// S4-08: non-posting order documents (rules in [OrderDocumentService]).
class OrdersScreen extends StatefulWidget {
  const OrdersScreen({super.key});

  @override
  State<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends State<OrdersScreen> {
  String? _kind;
  List<OrderDocument> _rows = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _msg(Object e) {
    final l10n = AppLocalizations.of(context);
    return e is OrderDocumentException
        ? l10n.orderErrorMessage(e.code)
        : ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await OrderDocumentService.list(kind: _kind);
      if (!mounted) return;
      setState(() {
        _rows = r;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _msg(e);
      });
    }
  }

  Future<void> _run(Future<void> Function() body) async {
    try {
      await body();
    } catch (e) {
      if (mounted) {
        AppSnackBar.show(context, _msg(e), severity: AppSnackBarSeverity.error);
      }
    }
    await _load();
  }

  Future<void> _create() async {
    final l10n = AppLocalizations.of(context);
    final products = await DatabaseHelper.instance.getAllProducts();
    if (!mounted || products.isEmpty) return;
    var kind = _kind ?? OrderKinds.salesOrder;
    final lines = <DocumentItemInput>[];
    Product? p = products.first;
    final qty = TextEditingController(text: '1');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(l10n.newOrder),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: kind,
                  items: [
                    for (final k in OrderKinds.all)
                      DropdownMenuItem(
                        value: k,
                        child: Text(l10n.orderKindLabel(k)),
                      ),
                  ],
                  onChanged: (v) => setLocal(() => kind = v ?? kind),
                ),
                DropdownButtonFormField<int>(
                  initialValue: p?.id,
                  isExpanded: true,
                  items: [
                    for (final x in products)
                      DropdownMenuItem(value: x.id, child: Text(x.name)),
                  ],
                  onChanged: (v) => setLocal(
                    () => p = products.where((x) => x.id == v).firstOrNull,
                  ),
                ),
                TextField(
                  controller: qty,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(labelText: l10n.quantity),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.add),
                  label: Text(l10n.addLine),
                  onPressed: () {
                    final q = NumberInput.parse(qty.text);
                    final prod = p;
                    if (q == null || prod == null) return;
                    setLocal(
                      () => lines.add(
                        DocumentItemInput(
                          description: prod.name,
                          quantity: q,
                          price: OrderKinds.isPurchase(kind)
                              ? prod.purchasePrice
                              : prod.salePrice,
                          productId: prod.id,
                          taxable: prod.isTaxable,
                        ),
                      ),
                    );
                  },
                ),
                for (final l in lines)
                  ListTile(
                    dense: true,
                    title: Text(l.description),
                    trailing: Text(FormatUtils.formatQuantity(l.quantity)),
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
    qty.dispose();
    if (ok != true) return;
    await _run(() => OrderDocumentService.create(kind: kind, items: lines));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ScreenAccessGate(
      screenType: OrdersScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.ordersTitle)),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _create,
          icon: const Icon(Icons.add),
          label: Text(l10n.newOrder),
        ),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                  children: [
                    Text(
                      l10n.ordersHint,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final k in OrderKinds.all)
                          ChoiceChip(
                            label: Text(l10n.orderKindLabel(k)),
                            selected: _kind == k,
                            onSelected: (s) {
                              _kind = s ? k : null;
                              _load();
                            },
                          ),
                      ],
                    ),
                    for (final o in _rows)
                      ListTile(
                        title: Text(
                          '${o.number} · ${l10n.orderKindLabel(o.kind)}',
                        ),
                        subtitle: Text(
                          '${FormatUtils.formatDate(o.date)} · '
                          '${l10n.orderStatusLabel(o.status)} · '
                          '${FormatUtils.formatMoney(o.total)}',
                        ),
                        trailing: o.status != 'open'
                            ? null
                            : PopupMenuButton<String>(
                                onSelected: (a) => _run(() async {
                                  if (a == 'convert') {
                                    await OrderDocumentService.convert(o.id);
                                  } else if (a == 'fulfil') {
                                    await OrderDocumentService.toFulfilment(
                                      o.id,
                                    );
                                  } else {
                                    await OrderDocumentService.cancel(o.id);
                                  }
                                }),
                                itemBuilder: (_) => [
                                  PopupMenuItem(
                                    value: 'convert',
                                    child: Text(l10n.convertToDraft),
                                  ),
                                  if (o.kind == OrderKinds.salesOrder ||
                                      o.kind == OrderKinds.purchaseOrder)
                                    PopupMenuItem(
                                      value: 'fulfil',
                                      child: Text(l10n.toFulfilment),
                                    ),
                                  PopupMenuItem(
                                    value: 'cancel',
                                    child: Text(l10n.cancel),
                                  ),
                                ],
                              ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
