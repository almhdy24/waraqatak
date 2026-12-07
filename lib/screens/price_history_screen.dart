import 'package:flutter/material.dart';
import '../localization/app_localizations.dart';
import '../services/price_history_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_design_tokens.dart';
import '../widgets/app_empty_state.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/responsive.dart';

/// S2-13: price / cost change history of one product (list, newest first).
class PriceHistoryScreen extends StatefulWidget {
  final int productId;
  final String productName;
  const PriceHistoryScreen({
    super.key,
    required this.productId,
    required this.productName,
  });

  @override
  State<PriceHistoryScreen> createState() => _PriceHistoryScreenState();
}

class _PriceHistoryScreenState extends State<PriceHistoryScreen> {
  List<PriceHistoryEntry> _rows = const [];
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
      final rows = await PriceHistoryService.getHistory(widget.productId);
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

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ScreenAccessGate(
      screenType: PriceHistoryScreen,
      child: Scaffold(
        appBar: AppBar(
          title: Text('${l10n.priceHistory} · ${widget.productName}'),
          centerTitle: true,
        ),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : _rows.isEmpty
              ? AppEmptyState(
                  icon: Icons.history_outlined,
                  title: l10n.noPriceHistory,
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(AppDesignTokens.space16),
                  itemCount: _rows.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final r = _rows[i];
                    final reason = r.reason == null ? '' : ' · ${r.reason}';
                    return ListTile(
                      title: Text(l10n.priceHistoryField(r.field)),
                      subtitle: Text(
                        '${FormatUtils.formatDateTime(r.changedAt)} · '
                        '${l10n.priceHistorySource(r.source)}$reason',
                      ),
                      trailing: Text(
                        '${r.oldValue == null ? '—' : FormatUtils.formatMoney(r.oldValue)}'
                        ' → '
                        '${r.newValue == null ? '—' : FormatUtils.formatMoney(r.newValue)}',
                        textDirection: TextDirection.ltr,
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }
}
