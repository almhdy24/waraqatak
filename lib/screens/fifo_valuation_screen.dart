import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/fifo_valuation_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

/// S4-05: FIFO valuation next to the book (weighted-average) value. The
/// switch only shows/hides the comparison; the books never change.
class FifoValuationScreen extends StatefulWidget {
  const FifoValuationScreen({super.key});

  @override
  State<FifoValuationScreen> createState() => _FifoValuationScreenState();
}

class _FifoValuationScreenState extends State<FifoValuationScreen> {
  bool _enabled = false;
  List<FifoProductValuation> _rows = const [];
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
      final en = await FifoValuationService.isEnabled();
      final rows = en
          ? await FifoValuationService.valuation()
          : const <FifoProductValuation>[];
      if (!mounted) return;
      setState(() {
        _enabled = en;
        _rows = rows;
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

  Future<void> _toggle(bool v) async {
    try {
      await FifoValuationService.setEnabled(v);
    } catch (e) {
      if (mounted) {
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
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    String m(double v) => FormatUtils.formatMoney(v);
    final totalBook = _rows.fold(0.0, (s, r) => s + r.bookValue);
    final totalFifo = _rows.fold(0.0, (s, r) => s + r.fifoValue);
    return ScreenAccessGate(
      screenType: FifoValuationScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.fifoTitle)),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    SwitchListTile(
                      title: Text(l10n.fifoEnabledLabel),
                      subtitle: Text(l10n.fifoHint),
                      value: _enabled,
                      onChanged:
                          AccessGuard.can(PermissionRegistry.settingsManage)
                          ? _toggle
                          : null,
                    ),
                    if (_enabled) ...[
                      ListTile(
                        title: Text(l10n.fifoBookValue),
                        trailing: Text(m(totalBook)),
                      ),
                      ListTile(
                        title: Text(l10n.fifoValue),
                        trailing: Text(m(totalFifo)),
                      ),
                      const Divider(),
                      for (final r in _rows)
                        ListTile(
                          dense: true,
                          title: Text(r.name),
                          subtitle: Text(
                            [
                              '${l10n.fifoBookValue}: ${m(r.bookValue)}',
                              '${l10n.fifoValue}: ${m(r.fifoValue)}',
                              if (!r.reliable) l10n.fifoUnreliable,
                            ].join(' · '),
                          ),
                          trailing: Text(
                            '${l10n.fifoDifference}: ${m(r.difference)}',
                          ),
                        ),
                    ],
                  ],
                ),
        ),
      ),
    );
  }
}
