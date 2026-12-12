import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../database/database_helper.dart';
import '../../localization/app_localizations.dart';
import '../../services/accounting/cash_flow_service.dart';
import '../../services/csv_service.dart';
import '../../services/pdf/pdf_report_builder.dart';
import '../../services/pdf_service.dart';
import '../../utils/error_utils.dart';
import '../../utils/format_utils.dart';
import '../../widgets/access/screen_access_gate.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_loading_view.dart';
import '../../widgets/app_snackbar.dart';
import '../../widgets/responsive.dart';

/// S3-11: statement of cash flows (direct method + indirect-lite line,
/// opening + net change = closing check) with CSV/PDF share.
class CashFlowScreen extends StatefulWidget {
  const CashFlowScreen({super.key});

  @override
  State<CashFlowScreen> createState() => _CashFlowScreenState();
}

class _CashFlowScreenState extends State<CashFlowScreen> {
  late DateTimeRange _range;
  CashFlowStatement? _data;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _range = DateTimeRange(
      start: DateTime(now.year, now.month - 1, 1),
      end: DateTime(now.year, now.month, 0),
    );
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await CashFlowService.load(from: _range.start, to: _range.end);
      if (!mounted) return;
      setState(() {
        _data = d;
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

  String get _rangeLabel =>
      '${FormatUtils.formatDate(_range.start)} - ${FormatUtils.formatDate(_range.end)}';

  Future<void> _csv(CashFlowStatement d) async {
    final l10n = AppLocalizations.of(context);
    try {
      final bytes = CsvService.instance.exportReportToCsv(
        headers: [l10n.cashFlowTitle, _rangeLabel],
        rows: [
          for (final r in CashFlowService.rows(d, l10n)) [r.$1, r.$2],
        ],
      );
      await PdfService.shareCsv(
        bytes: bytes,
        fileName:
            'cash_flow_${DateFormat('yyyyMMdd').format(DateTime.now())}.csv',
      );
    } catch (_) {
      if (mounted) {
        AppSnackBar.show(
          context,
          l10n.operationFailed,
          severity: AppSnackBarSeverity.error,
        );
      }
    }
  }

  Future<void> _pdf(CashFlowStatement d) async {
    final l10n = AppLocalizations.of(context);
    try {
      final business = await DatabaseHelper.instance.getFirstBusiness();
      if (business == null) return;
      await PdfService.shareReportPdf(
        business: business,
        l10n: l10n,
        data: PdfReportData(
          title: l10n.cashFlowTitle,
          dateRange: _rangeLabel,
          warningNotice: d.isReconciled ? null : l10n.cfNotReconciled,
          columns: [
            PdfReportColumn(title: l10n.item, flex: 3),
            PdfReportColumn(title: l10n.amount, flex: 1.5),
          ],
          rows: [
            for (final r in CashFlowService.rows(d, l10n)) [r.$1, r.$2],
          ],
        ),
      );
    } catch (_) {
      if (mounted) {
        AppSnackBar.show(
          context,
          l10n.operationFailed,
          severity: AppSnackBarSeverity.error,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final d = _data;
    return ScreenAccessGate(
      screenType: CashFlowScreen,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.cashFlowTitle),
          actions: [
            if (d != null) ...[
              IconButton(
                tooltip: l10n.exportCsvTable,
                icon: const Icon(Icons.table_chart_outlined),
                onPressed: () => _csv(d),
              ),
              IconButton(
                tooltip: l10n.printOrShareReport,
                icon: const Icon(Icons.picture_as_pdf_outlined),
                onPressed: () => _pdf(d),
              ),
            ],
          ],
        ),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null || d == null
              ? AppErrorState(message: _error ?? '', onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(_rangeLabel),
                      trailing: const Icon(Icons.date_range_outlined),
                      onTap: () async {
                        final r = await showDateRangePicker(
                          context: context,
                          initialDateRange: _range,
                          firstDate: DateTime(2000),
                          lastDate: DateTime(2100),
                        );
                        if (r != null) {
                          setState(() => _range = r);
                          await _load();
                        }
                      },
                    ),
                    if (!d.isReconciled)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(l10n.cfNotReconciled),
                      ),
                    for (final r in CashFlowService.rows(d, l10n))
                      ListTile(
                        dense: true,
                        title: Text(r.$1),
                        trailing: Text(r.$2),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
