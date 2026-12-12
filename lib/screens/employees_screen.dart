import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../services/employee_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../utils/number_input.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

/// S4-09: employees and their payments (rules in [EmployeeService]).
class EmployeesScreen extends StatefulWidget {
  const EmployeesScreen({super.key});

  @override
  State<EmployeesScreen> createState() => _EmployeesScreenState();
}

class _EmployeesScreenState extends State<EmployeesScreen> {
  List<Employee> _rows = const [];
  Map<int, double> _paid = const {};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _msg(Object e) {
    final l10n = AppLocalizations.of(context);
    return e is EmployeeException
        ? l10n.employeeErrorMessage(e.code)
        : ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await EmployeeService.list();
      final p = await EmployeeService.totalsPaid();
      if (!mounted) return;
      setState(() {
        _rows = r;
        _paid = p;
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

  Future<(String, double?, String)?> _ask({
    required String title,
    required String first,
    required String second,
    bool withKind = false,
  }) async {
    final l10n = AppLocalizations.of(context);
    final a = TextEditingController();
    final b = TextEditingController();
    var kind = EmployeeService.kinds.first;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (withKind)
                DropdownButtonFormField<String>(
                  initialValue: kind,
                  items: [
                    for (final k in EmployeeService.kinds)
                      DropdownMenuItem(
                        value: k,
                        child: Text(l10n.employeePayKind(k)),
                      ),
                  ],
                  onChanged: (v) => setLocal(() => kind = v ?? kind),
                )
              else
                TextField(
                  controller: a,
                  decoration: InputDecoration(labelText: first),
                ),
              TextField(
                controller: b,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(labelText: second),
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
    final res = (a.text, NumberInput.parse(b.text), kind);
    a.dispose();
    b.dispose();
    return ok == true ? res : null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ScreenAccessGate(
      screenType: EmployeesScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.employeesTitle)),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () async {
            final r = await _ask(
              title: l10n.addEmployee,
              first: l10n.employeeName,
              second: l10n.monthlySalary,
            );
            if (r != null) {
              await _run(
                () => EmployeeService.add(name: r.$1, monthlySalary: r.$2 ?? 0),
              );
            }
          },
          icon: const Icon(Icons.person_add_alt),
          label: Text(l10n.addEmployee),
        ),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                  children: [
                    for (final e in _rows)
                      ListTile(
                        enabled: e.isActive,
                        title: Text(e.name),
                        subtitle: Text(
                          '${l10n.monthlySalary}: ${FormatUtils.formatMoney(e.monthlySalary)} · '
                          '${l10n.totalPaidLabel}: ${FormatUtils.formatMoney(_paid[e.id] ?? 0)}',
                        ),
                        trailing: IconButton(
                          tooltip: l10n.recordEmployeePayment,
                          icon: const Icon(Icons.payments_outlined),
                          onPressed: !e.isActive
                              ? null
                              : () async {
                                  final r = await _ask(
                                    title: l10n.recordEmployeePayment,
                                    first: '',
                                    second: l10n.amount,
                                    withKind: true,
                                  );
                                  if (r != null) {
                                    await _run(
                                      () => EmployeeService.recordPayment(
                                        e.id,
                                        amount: r.$2 ?? 0,
                                        kind: r.$3,
                                        kindLabel: l10n.employeePayKind(r.$3),
                                      ),
                                    );
                                  }
                                },
                        ),
                        onLongPress: () => _run(
                          () => EmployeeService.setActive(e.id, !e.isActive),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
