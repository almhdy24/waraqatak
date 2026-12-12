import 'package:flutter/material.dart';

import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/product.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/warehouse_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/number_input.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

/// S4-03: warehouses/branches, the multi-warehouse switch, stock per
/// warehouse of a product and transfers. Rules live in [WarehouseService]
/// and `DatabaseHelper` (availability, StockLedger).
class WarehousesScreen extends StatefulWidget {
  const WarehousesScreen({super.key});

  @override
  State<WarehousesScreen> createState() => _WarehousesScreenState();
}

class _WarehousesScreenState extends State<WarehousesScreen> {
  List<Warehouse> _warehouses = const [];
  List<Product> _products = const [];
  Product? _product;
  Map<int, double> _stock = const {};
  bool _enabled = false;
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
      final w = await WarehouseService.list();
      final p = await DatabaseHelper.instance.getAllProducts(
        type: Product.typeProduct,
      );
      final en = await DatabaseHelper.instance.isWarehousesEnabled();
      final sel = _product == null
          ? null
          : p.where((x) => x.id == _product!.id).firstOrNull;
      final st = sel?.id == null
          ? const <int, double>{}
          : await WarehouseService.stockByWarehouse(sel!.id!);
      if (!mounted) return;
      setState(() {
        _warehouses = w;
        _products = p;
        _product = sel;
        _stock = st;
        _enabled = en;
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

  void _fail(Object e) {
    if (!mounted) return;
    final l10n = AppLocalizations.of(context);
    AppSnackBar.show(
      context,
      e is WarehouseException
          ? l10n.warehouseErrorMessage(e.code)
          : ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n),
      severity: AppSnackBarSeverity.error,
    );
  }

  Future<void> _run(Future<void> Function() body) async {
    try {
      await body();
    } catch (e) {
      _fail(e);
    }
    await _load();
  }

  Future<String?> _askName(String? initial) async {
    final l10n = AppLocalizations.of(context);
    final c = TextEditingController(text: initial ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.warehouseName),
        content: TextField(controller: c, autofocus: true),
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
    );
    final v = c.text;
    c.dispose();
    return ok == true ? v : null;
  }

  Future<void> _transfer() async {
    final l10n = AppLocalizations.of(context);
    final p = _product;
    if (p?.id == null) return;
    final active = _warehouses.where((w) => w.isActive).toList();
    if (active.length < 2) return;
    int from = active.first.id;
    int to = active[1].id;
    final qty = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(l10n.stockTransfer),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<int>(
                initialValue: from,
                decoration: InputDecoration(labelText: l10n.fromWarehouse),
                items: [
                  for (final w in active)
                    DropdownMenuItem(
                      value: w.id,
                      child: Text(l10n.warehouseLabel(w.name, w.isDefault)),
                    ),
                ],
                onChanged: (v) => setLocal(() => from = v ?? from),
              ),
              DropdownButtonFormField<int>(
                initialValue: to,
                decoration: InputDecoration(labelText: l10n.toWarehouse),
                items: [
                  for (final w in active)
                    DropdownMenuItem(
                      value: w.id,
                      child: Text(l10n.warehouseLabel(w.name, w.isDefault)),
                    ),
                ],
                onChanged: (v) => setLocal(() => to = v ?? to),
              ),
              TextField(
                controller: qty,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(labelText: l10n.quantity),
              ),
            ],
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
    qty.dispose();
    if (ok != true || q == null) return;
    await _run(
      () => WarehouseService.transfer(
        productId: p!.id!,
        fromWarehouseId: from,
        toWarehouseId: to,
        quantity: q,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final canManage = AccessGuard.can(PermissionRegistry.warehousesManage);
    final canSettings = AccessGuard.can(PermissionRegistry.settingsManage);
    return ScreenAccessGate(
      screenType: WarehousesScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.warehousesTitle)),
        floatingActionButton: canManage
            ? FloatingActionButton.extended(
                onPressed: () async {
                  final n = await _askName(null);
                  if (n != null) await _run(() => WarehouseService.add(n));
                },
                icon: const Icon(Icons.add),
                label: Text(l10n.addWarehouse),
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
                    SwitchListTile(
                      title: Text(l10n.warehousesEnabledLabel),
                      subtitle: Text(l10n.warehousesEnabledHint),
                      value: _enabled,
                      onChanged: canSettings
                          ? (v) => _run(
                              () => DatabaseHelper.instance
                                  .setWarehousesEnabled(v),
                            )
                          : null,
                    ),
                    const Divider(),
                    for (final w in _warehouses)
                      ListTile(
                        leading: const Icon(Icons.warehouse_outlined),
                        title: Text(l10n.warehouseLabel(w.name, w.isDefault)),
                        subtitle: w.isActive
                            ? null
                            : Text(l10n.warehouseInactive),
                        trailing: !canManage || w.isDefault
                            ? null
                            : PopupMenuButton<String>(
                                onSelected: (a) async {
                                  if (a == 'rename') {
                                    final n = await _askName(w.name);
                                    if (n != null) {
                                      await _run(
                                        () => WarehouseService.rename(w.id, n),
                                      );
                                    }
                                  } else {
                                    await _run(
                                      () => WarehouseService.setActive(
                                        w.id,
                                        !w.isActive,
                                      ),
                                    );
                                  }
                                },
                                itemBuilder: (_) => [
                                  PopupMenuItem(
                                    value: 'rename',
                                    child: Text(l10n.edit),
                                  ),
                                  PopupMenuItem(
                                    value: 'active',
                                    child: Text(
                                      w.isActive
                                          ? l10n.deactivateWarehouse
                                          : l10n.activateWarehouse,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    const Divider(),
                    ListTile(title: Text(l10n.stockByWarehouse)),
                    DropdownButton<int>(
                      isExpanded: true,
                      value: _product?.id,
                      hint: Text(l10n.selectProduct),
                      items: [
                        for (final p in _products)
                          DropdownMenuItem(value: p.id, child: Text(p.name)),
                      ],
                      onChanged: (id) {
                        _product = _products
                            .where((p) => p.id == id)
                            .firstOrNull;
                        _load();
                      },
                    ),
                    for (final w in _warehouses)
                      if (_stock.containsKey(w.id))
                        ListTile(
                          dense: true,
                          title: Text(l10n.warehouseLabel(w.name, w.isDefault)),
                          trailing: Text(
                            FormatUtils.formatQuantity(_stock[w.id]),
                          ),
                        ),
                    if (canManage && _enabled && _product != null)
                      Padding(
                        padding: const EdgeInsets.all(8),
                        child: FilledButton.icon(
                          onPressed: _transfer,
                          icon: const Icon(Icons.swap_horiz),
                          label: Text(l10n.stockTransfer),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
