import '../../utils/format_utils.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/widgets.dart' as pw;
import '../../database/database_helper.dart';
import '../../localization/app_localizations.dart';
import '../../models/business.dart';
import '../../models/currency.dart';
import '../../models/date_range_filter.dart';
import '../../models/document.dart';
import '../../models/document_status.dart';
import '../../services/csv_service.dart';
import '../../services/inventory_costing_service.dart';
import '../../services/pdf/pdf_report_builder.dart';
import '../../services/pdf_service.dart';
import '../../widgets/app_design_tokens.dart';
import '../../widgets/app_empty_state.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_loading_view.dart';
import '../../widgets/app_metric_card.dart';
import '../../widgets/app_snackbar.dart';
import '../../widgets/app_status_colors.dart';
import '../../widgets/report_export_menu.dart';
import '../document_detail_screen.dart';
import '../../widgets/access/screen_access_gate.dart';
import 'report_date_filter.dart';
import 'reports_date_scope.dart';
import '../../widgets/responsive.dart';

class SalesReportScreen extends StatefulWidget {
  const SalesReportScreen({super.key});

  /// Aggregates sales, COGS, trusted profit, paid, and remaining amounts by currency.
  /// Cancelled documents are ignored.
  static Map<
    String,
    ({
      double sales,
      double cogs,
      double trustedProfit,
      double paid,
      double remaining,
      bool hasIncompleteCost,
    })
  >
  aggregateByCurrency(List<SaleProfitSummary> sales) {
    final result =
        <
          String,
          ({
            double sales,
            double cogs,
            double trustedProfit,
            double paid,
            double remaining,
            bool hasIncompleteCost,
          })
        >{};
    for (final s in sales) {
      if (s.document.status == DocumentStatus.cancelled) continue;
      final code = s.document.currencyCode;
      final prev =
          result[code] ??
          (
            sales: 0.0,
            cogs: 0.0,
            trustedProfit: 0.0,
            paid: 0.0,
            remaining: 0.0,
            hasIncompleteCost: false,
          );
      result[code] = (
        sales: prev.sales + s.document.total,
        cogs: prev.cogs + s.cogs,
        trustedProfit: prev.trustedProfit + (s.trustedGrossProfit ?? 0.0),
        paid: prev.paid + s.document.paid,
        remaining: prev.remaining + s.document.remaining,
        hasIncompleteCost: prev.hasIncompleteCost || !s.isCostReliable,
      );
    }
    return result;
  }

  @override
  State<SalesReportScreen> createState() => _SalesReportScreenState();
}

class _SalesReportScreenState extends State<SalesReportScreen> {
  DateRangeFilter _range = ReportsDateNotifier.instance.range;
  List<SaleProfitSummary>? _sales;
  List<SaleProfitSummary>? _filteredSales;
  Business? _business;
  double? _previousSalesTotal;
  String? _error;

  final TextEditingController _searchController = TextEditingController();
  Timer? _debounce;
  int _querySeq = 0;
  bool _sortByAmount = false;

  static final _numFmt = NumberFormat('#,##0.##');
  static final _dateFmt = DateFormat('dd/MM/yy');

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String query) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) setState(() => _applyFilter());
    });
  }

  void _applyFilter() {
    if (_sales == null) return;
    final query = _searchController.text.trim().toLowerCase();
    var list = _sales!;
    if (query.isNotEmpty) {
      list = list.where((s) {
        final docNum = s.document.documentNumber.toLowerCase();
        final party = (s.document.recipientName ?? '').toLowerCase();
        final phone = (s.document.recipientPhone ?? '').toLowerCase();
        return docNum.contains(query) ||
            party.contains(query) ||
            phone.contains(query);
      }).toList();
    }
    list = List.of(list);
    if (_sortByAmount) {
      list.sort((a, b) => b.document.total.compareTo(a.document.total));
    } else {
      list.sort((a, b) => b.document.date.compareTo(a.document.date));
    }
    _filteredSales = list;
  }

  Future<void> _load() async {
    final seq = ++_querySeq;
    setState(() {
      _sales = null;
      _filteredSales = null;
      _previousSalesTotal = null;
      _error = null;
    });
    try {
      final prevRange = _range.previousPeriod();
      final results = await Future.wait([
        InventoryCostingService.instance.getSalesReportWithCost(
          from: _range.from,
          to: _range.to,
          includeCancelled: true,
        ),
        DatabaseHelper.instance.getFirstBusiness(),
        DatabaseHelper.instance.getDocumentsInPeriod(
          type: 'invoice',
          from: prevRange.from,
          to: prevRange.to,
        ),
      ]);
      if (!mounted || seq != _querySeq) return;
      final prevDocs = results[2] as List<Document>;
      final prevFinalized = prevDocs.where(
        (d) => d.status != DocumentStatus.cancelled,
      );
      final prevTotal = prevFinalized.fold(0.0, (sum, d) => sum + d.total);

      setState(() {
        _sales = results[0] as List<SaleProfitSummary>;
        _business = results[1] as Business?;
        _previousSalesTotal = prevTotal;
        _applyFilter();
      });
    } catch (e) {
      if (!mounted || seq != _querySeq) return;
      setState(() => _error = e.toString());
    }
  }

  PdfReportData _buildPdfData(AppLocalizations l10n, Business business) {
    final baseCurrency = business.currencyCode;
    final baseSymbol = business.currencySymbol;
    final finalized = _sales!
        .where((s) => s.document.status != DocumentStatus.cancelled)
        .toList();
    final baseFinalized = finalized
        .where((s) => s.document.currencyCode == baseCurrency)
        .toList();
    final legacyFinalized = finalized
        .where((s) => s.document.currencyCode != baseCurrency)
        .toList();
    final hasLegacyForeign = legacyFinalized.isNotEmpty;

    final totalSales = baseFinalized.fold(
      0.0,
      (s, item) => s + item.document.total,
    );
    final totalCogs = baseFinalized.fold(0.0, (s, item) => s + item.cogs);
    final totalTrustedProfit = baseFinalized.fold(
      0.0,
      (s, item) => s + (item.trustedGrossProfit ?? 0.0),
    );
    final totalPaid = baseFinalized.fold(
      0.0,
      (s, item) => s + item.document.paid,
    );
    final totalRemaining = baseFinalized.fold(
      0.0,
      (s, item) => s + item.document.remaining,
    );
    final hasIncompleteCost = baseFinalized.any((s) => !s.isCostReliable);

    final columns = [
      PdfReportColumn(title: l10n.date, flex: 1.2),
      PdfReportColumn(title: l10n.invoice, flex: 1.5),
      PdfReportColumn(title: l10n.customer, flex: 2.0),
      PdfReportColumn(
        title: l10n.salesValue,
        flex: 1.3,
        align: pw.TextAlign.right,
      ),
      PdfReportColumn(title: l10n.cogs, flex: 1.3, align: pw.TextAlign.right),
      PdfReportColumn(
        title: l10n.grossProfit,
        flex: 1.3,
        align: pw.TextAlign.right,
      ),
      PdfReportColumn(title: l10n.paid, flex: 1.2, align: pw.TextAlign.right),
      PdfReportColumn(
        title: l10n.remaining,
        flex: 1.2,
        align: pw.TextAlign.right,
      ),
    ];

    final rows = _sales!.map((item) {
      final doc = item.document;
      final isCancelled = doc.status == DocumentStatus.cancelled;
      final profitStr = isCancelled
          ? '—'
          : (item.isCostReliable ? _numFmt.format(item.grossProfit) : '—');

      return [
        _dateFmt.format(doc.date),
        doc.documentNumber,
        doc.recipientName ?? '—',
        isCancelled
            ? l10n.cancelledCount
            : '${_numFmt.format(doc.total)} ${doc.currencySymbol}',
        isCancelled ? '—' : _numFmt.format(item.cogs),
        profitStr,
        isCancelled ? '—' : _numFmt.format(doc.paid),
        isCancelled ? '—' : _numFmt.format(doc.remaining),
      ];
    }).toList();

    return PdfReportData(
      title: l10n.salesReport,
      dateRange: _range.label(l10n),
      warningNotice: hasIncompleteCost
          ? l10n.unknownCostNotice
          : (hasLegacyForeign ? l10n.mixedCurrenciesNotice : null),
      summaryCards: [
        PdfReportSummaryCard(
          label: l10n.totalSales,
          value: '${_numFmt.format(totalSales)} $baseSymbol',
        ),
        PdfReportSummaryCard(
          label: l10n.cogs,
          value: '${_numFmt.format(totalCogs)} $baseSymbol',
        ),
        PdfReportSummaryCard(
          label: l10n.grossProfit,
          value: hasIncompleteCost
              ? '${_numFmt.format(totalTrustedProfit)}* $baseSymbol'
              : '${_numFmt.format(totalTrustedProfit)} $baseSymbol',
        ),
        PdfReportSummaryCard(
          label: l10n.totalPaid,
          value: '${_numFmt.format(totalPaid)} $baseSymbol',
        ),
      ],
      columns: columns,
      rows: rows,
      totalsRow: [
        l10n.total,
        '',
        '',
        '${_numFmt.format(totalSales)} $baseSymbol',
        '${_numFmt.format(totalCogs)} $baseSymbol',
        hasIncompleteCost
            ? '${_numFmt.format(totalTrustedProfit)}* $baseSymbol'
            : '${_numFmt.format(totalTrustedProfit)} $baseSymbol',
        '${_numFmt.format(totalPaid)} $baseSymbol',
        '${_numFmt.format(totalRemaining)} $baseSymbol',
      ],
    );
  }

  Future<void> _exportPdf({required bool isShare}) async {
    final l10n = AppLocalizations.of(context);
    final business = await DatabaseHelper.instance.getFirstBusiness();
    if (business == null || _sales == null) return;
    final data = _buildPdfData(l10n, business);

    try {
      if (isShare) {
        await PdfService.shareReportPdf(
          business: business,
          l10n: l10n,
          data: data,
        );
      } else {
        await PdfService.printOrShareReportPdf(
          business: business,
          l10n: l10n,
          data: data,
        );
      }
    } catch (e) {
      if (!mounted) return;
      AppSnackBar.show(
        context,
        '${l10n.operationFailed}: $e',
        severity: AppSnackBarSeverity.error,
      );
    }
  }

  Future<void> _shareWhatsApp(
    AppLocalizations l10n,
    double totalSales,
    double totalProfit,
    String baseSymbol,
  ) async {
    final text =
        '${l10n.salesReport} · ${_range.label(l10n)}\n'
        '${l10n.totalSales}: ${_numFmt.format(totalSales)} $baseSymbol\n'
        '${l10n.grossProfit}: ${_numFmt.format(totalProfit)} $baseSymbol';
    await PdfService.shareText(text: text);
  }

  Future<void> _exportCsv(AppLocalizations l10n) async {
    if (_sales == null) return;
    final headers = [
      l10n.date,
      l10n.invoice,
      l10n.customer,
      l10n.salesValue,
      l10n.cogs,
      l10n.grossProfit,
      l10n.paid,
      l10n.remaining,
      l10n.currency,
      l10n.status,
    ];
    final csvRows = _sales!.map((item) {
      final doc = item.document;
      final isCancelled = doc.status == DocumentStatus.cancelled;
      return [
        doc.date,
        doc.documentNumber,
        doc.recipientName ?? '',
        isCancelled ? 0.0 : doc.total,
        isCancelled ? 0.0 : item.cogs,
        (isCancelled || !item.isCostReliable) ? '' : item.grossProfit,
        isCancelled ? 0.0 : doc.paid,
        isCancelled ? 0.0 : doc.remaining,
        doc.currencyCode,
        isCancelled ? l10n.cancelledCount : l10n.finalized,
      ];
    }).toList();

    try {
      final bytes = CsvService.instance.exportReportToCsv(
        headers: headers,
        rows: csvRows,
      );
      await PdfService.shareCsv(
        bytes: bytes,
        fileName:
            'sales_report_${DateFormat('yyyyMMdd').format(DateTime.now())}.csv',
      );
    } catch (e) {
      if (mounted) {
        AppSnackBar.show(
          context,
          '${l10n.operationFailed}: $e',
          severity: AppSnackBarSeverity.error,
        );
      }
    }
  }

  void _openExportMenu(
    BuildContext context,
    AppLocalizations l10n,
    double totalSales,
    double totalProfit,
    String baseSymbol,
  ) {
    ReportExportMenu.show(
      context: context,
      title: l10n.salesReport,
      onPrintPdf: () => _exportPdf(isShare: false),
      onSharePdf: () => _exportPdf(isShare: true),
      onShareWhatsApp: () =>
          _shareWhatsApp(l10n, totalSales, totalProfit, baseSymbol),
      onExportCsv: () => _exportCsv(l10n),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final baseCurrency = _business?.currencyCode ?? 'SDG';
    final baseSymbol = _business?.currencySymbol ?? '';

    final finalized =
        _sales
            ?.where((s) => s.document.status != DocumentStatus.cancelled)
            .toList() ??
        [];
    final cancelled =
        _sales
            ?.where((s) => s.document.status == DocumentStatus.cancelled)
            .toList() ??
        [];
    final baseFinalized = finalized
        .where((s) => s.document.currencyCode == baseCurrency)
        .toList();
    final legacyFinalized = finalized
        .where((s) => s.document.currencyCode != baseCurrency)
        .toList();
    final salesByCurrency = SalesReportScreen.aggregateByCurrency(finalized);
    final totalSales = baseFinalized.fold(
      0.0,
      (s, item) => s + item.document.total,
    );
    final totalCogs = baseFinalized.fold(0.0, (s, item) => s + item.cogs);
    // Only include gross profit from fully-costed invoices in aggregate totals.
    final totalTrustedProfit = baseFinalized.fold(
      0.0,
      (s, item) => s + (item.trustedGrossProfit ?? 0.0),
    );
    final totalPaid = baseFinalized.fold(
      0.0,
      (s, item) => s + item.document.paid,
    );
    final totalRemaining = baseFinalized.fold(
      0.0,
      (s, item) => s + item.document.remaining,
    );
    final hasIncompleteCost = baseFinalized.any((s) => !s.isCostReliable);

    double? deltaPercentage;
    if (_previousSalesTotal != null && _previousSalesTotal! > 0) {
      deltaPercentage =
          ((totalSales - _previousSalesTotal!) / _previousSalesTotal!) * 100;
    } else if (_previousSalesTotal == 0 && totalSales > 0) {
      deltaPercentage = 100.0;
    }

    return ScreenAccessGate(
      screenType: SalesReportScreen,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.salesReport),
          centerTitle: true,
          actions: [
            IconButton(
              icon: const Icon(Icons.picture_as_pdf_outlined),
              tooltip: l10n.printOrShareReport,
              onPressed:
                  _sales != null &&
                      _sales!.isNotEmpty &&
                      ReportExportMenu.canExport()
                  ? () => _openExportMenu(
                      context,
                      l10n,
                      totalSales,
                      totalTrustedProfit,
                      baseSymbol,
                    )
                  : null,
            ),
          ],
        ),
        body: ResponsiveCenter(
          child: Column(
            children: [
              ReportDateFilter(
                range: _range,
                onChanged: (r) {
                  setState(() => _range = r);
                  ReportsDateScope.update(context, r);
                  _load();
                },
              ),
              if (_sales != null && _sales!.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: AppMetricCard(
                    title: l10n.totalSales,
                    value: '${_numFmt.format(totalSales)} $baseSymbol',
                    subtitle: deltaPercentage != null
                        ? '${deltaPercentage >= 0 ? '+' : ''}${_numFmt.format(deltaPercentage)}% ${l10n.salesGrowthVsPrevious}'
                        : null,
                    icon: Icons.trending_up,
                    color: AppStatusColors.fg(context, AppStatus.success),
                    compact: true,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: AppMetricCard(
                          title: l10n.cogs,
                          value: '${_numFmt.format(totalCogs)} $baseSymbol',
                          icon: Icons.inventory_2_outlined,
                          color: cs.secondary,
                          compact: true,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: AppMetricCard(
                          title: l10n.grossProfit,
                          value:
                              '${_numFmt.format(totalTrustedProfit)} $baseSymbol',
                          icon: Icons.monetization_on_outlined,
                          color: AppStatusColors.fg(context, AppStatus.success),
                          compact: true,
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: AppMetricCard(
                          title: l10n.totalPaid,
                          value: '${_numFmt.format(totalPaid)} $baseSymbol',
                          icon: Icons.check_circle_outline,
                          color: AppStatusColors.fg(context, AppStatus.success),
                          compact: true,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: AppMetricCard(
                          title: l10n.totalOutstanding,
                          value:
                              '${_numFmt.format(totalRemaining)} $baseSymbol',
                          icon: Icons.account_balance_wallet_outlined,
                          color: Theme.of(context).colorScheme.error,
                          compact: true,
                        ),
                      ),
                    ],
                  ),
                ),
                if (legacyFinalized.isNotEmpty) ...[
                  // Segregated read-only section for historical legacy currencies
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest
                            .withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: Theme.of(context).colorScheme.outlineVariant,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.history,
                                size: 16,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                l10n.legacyForeignDocumentsNotice,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                              ),
                              const Spacer(),
                              Text(
                                '${legacyFinalized.length} ${l10n.invoice}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          ...salesByCurrency.entries
                              .where((e) => e.key != baseCurrency)
                              .map((e) {
                                final sym = Currency.symbolForCode(e.key);
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 6),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.surface,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .outlineVariant
                                            .withValues(alpha: 0.5),
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.primaryContainer,
                                            borderRadius: BorderRadius.circular(
                                              4,
                                            ),
                                          ),
                                          child: Text(
                                            e.key,
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.bold,
                                              color: Theme.of(
                                                context,
                                              ).colorScheme.onPrimaryContainer,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                '${l10n.totalSales}: ${_numFmt.format(e.value.sales)} $sym',
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                '${l10n.paid}: ${_numFmt.format(e.value.paid)} $sym • ${l10n.totalOutstanding}: ${_numFmt.format(e.value.remaining)} $sym',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              }),
                        ],
                      ),
                    ),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      Text(
                        '${l10n.finalized}: ${finalized.length}',
                        style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 12),
                      if (cancelled.isNotEmpty)
                        Text(
                          '${l10n.cancelledCount}: ${cancelled.length}',
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      const Spacer(),
                      if (hasIncompleteCost) ...[
                        Icon(
                          Icons.info_outline,
                          size: 13,
                          color: AppStatusColors.fg(context, AppStatus.warning),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          l10n.costIncomplete,
                          style: TextStyle(
                            fontSize: 11,
                            color: AppStatusColors.fg(
                              context,
                              AppStatus.warning,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _searchController,
                          decoration: InputDecoration(
                            hintText: l10n.searchInvoices,
                            prefixIcon: const Icon(Icons.search, size: 18),
                            suffixIcon: _searchController.text.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.clear, size: 16),
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() => _applyFilter());
                                    },
                                  )
                                : null,
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(
                                AppDesignTokens.smallRadius,
                              ),
                            ),
                          ),
                          onChanged: _onSearchChanged,
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        icon: Icon(
                          _sortByAmount
                              ? Icons.format_list_numbered
                              : Icons.access_time_rounded,
                          size: 20,
                        ),
                        tooltip: _sortByAmount
                            ? l10n.sortByAmount
                            : l10n.sortByDate,
                        onPressed: () {
                          setState(() {
                            _sortByAmount = !_sortByAmount;
                            _applyFilter();
                          });
                        },
                      ),
                    ],
                  ),
                ),
              ],
              Expanded(child: _buildList(context, l10n)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildList(BuildContext context, AppLocalizations l10n) {
    if (_error != null) {
      return AppErrorState(message: l10n.operationFailed, onRetry: _load);
    }
    if (_sales == null) return const AppLoadingView();
    if (_sales!.isEmpty) {
      return AppEmptyState(
        icon: Icons.trending_up_rounded,
        title: l10n.noReportData,
        description: l10n.noDataForPeriod,
      );
    }
    final items = _filteredSales ?? [];
    if (items.isEmpty) {
      return AppEmptyState(icon: Icons.search_off, title: l10n.noReportData);
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        itemCount: items.length,
        padding: const EdgeInsets.only(top: 4, bottom: 16),
        itemBuilder: (ctx, i) {
          final item = items[i];
          final doc = item.document;
          final isCancelled = doc.status == DocumentStatus.cancelled;
          return Card(
            elevation: 0,
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppDesignTokens.cardRadius),
              side: BorderSide(
                color: Theme.of(
                  context,
                ).colorScheme.outlineVariant.withValues(alpha: 0.7),
              ),
            ),
            child: ListTile(
              title: Row(
                children: [
                  Expanded(
                    child: Text(
                      doc.documentNumber,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        decoration: isCancelled
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                  ),
                  if (!isCancelled && !item.isCostReliable)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: AppStatusColors.bg(context, AppStatus.warning),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: AppStatusColors.border(
                            context,
                            AppStatus.warning,
                          ),
                          width: 0.5,
                        ),
                      ),
                      child: Text(
                        l10n.costIncomplete,
                        style: TextStyle(
                          fontSize: 10,
                          color: AppStatusColors.fg(context, AppStatus.warning),
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  Text(
                    '${_numFmt.format(doc.total)} ${doc.currencySymbol}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          doc.recipientName ?? '',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      Text(
                        _dateFmt.format(doc.date),
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  if (!isCancelled) ...[
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Text(
                          item.isCostReliable
                              ? '${l10n.grossProfit}: ${_numFmt.format(item.grossProfit)} ${doc.currencySymbol}'
                              : '${l10n.grossProfit}: —',
                          style: TextStyle(
                            fontSize: 11,
                            color:
                                (item.isCostReliable && item.grossProfit >= 0)
                                ? AppStatusColors.fg(context, AppStatus.success)
                                : (item.isCostReliable
                                      ? Theme.of(context).colorScheme.error
                                      : Theme.of(
                                          context,
                                        ).colorScheme.onSurfaceVariant),
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        if (item.isCostReliable &&
                            item.recognizedRevenue > 0) ...[
                          const SizedBox(width: 8),
                          Text(
                            '(${FormatUtils.formatPercent(item.profitMargin)})',
                            style: TextStyle(
                              fontSize: 11,
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
              onTap: () => Navigator.push(
                ctx,
                MaterialPageRoute(
                  builder: (_) => DocumentDetailScreen(documentId: doc.id!),
                ),
              ).then((_) => _load()),
            ),
          );
        },
      ),
    );
  }
}
