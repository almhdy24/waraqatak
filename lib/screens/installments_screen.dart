import 'package:flutter/material.dart';
import '../localization/app_localizations.dart';
import '../models/installment.dart';
import '../services/installment_service.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_design_tokens.dart';
import '../widgets/app_empty_state.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_status_colors.dart';
import '../widgets/responsive.dart';
import 'document_detail_screen.dart';

/// S2-12: unpaid installments of active plans, overdue first.
class InstallmentsScreen extends StatefulWidget {
  const InstallmentsScreen({super.key});

  @override
  State<InstallmentsScreen> createState() => _InstallmentsScreenState();
}

class _InstallmentsScreenState extends State<InstallmentsScreen> {
  List<DueInstallment> _rows = const [];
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
      final rows = await InstallmentService.instance.getDueInstallments();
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
      screenType: InstallmentsScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.installments), centerTitle: true),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : _rows.isEmpty
              ? AppEmptyState(
                  icon: Icons.event_available_outlined,
                  title: l10n.noDueInstallments,
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.all(AppDesignTokens.space16),
                    children: [for (final r in _rows) _tile(r, l10n)],
                  ),
                ),
        ),
      ),
    );
  }

  Widget _tile(DueInstallment r, AppLocalizations l10n) {
    final i = r.view.installment;
    final overdue = r.view.status == InstallmentStatus.overdue;
    final color = AppStatusColors.fg(
      context,
      overdue ? AppStatus.danger : AppStatus.info,
    );
    return Card(
      child: ListTile(
        leading: Icon(
          overdue ? Icons.event_busy_outlined : Icons.event_outlined,
          color: color,
        ),
        title: Text(
          '${r.documentNumber}${r.partyName == null ? '' : ' · ${r.partyName}'}',
        ),
        subtitle: Text(
          '${FormatUtils.formatDate(i.dueDate)} · '
          '${l10n.installmentStatusLabel(r.view.status)}',
        ),
        trailing: Text(
          '${FormatUtils.formatMoney(r.view.outstanding)} ${r.currencyCode}',
          style: TextStyle(fontWeight: FontWeight.bold, color: color),
        ),
        onTap: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => DocumentDetailScreen(documentId: r.documentId),
            ),
          );
          if (mounted) _load();
        },
      ),
    );
  }
}
