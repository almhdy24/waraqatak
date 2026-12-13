import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/widgets.dart' as pw;
import '../../database/database_helper.dart';
import '../../localization/app_localizations.dart';
import '../../models/date_range_filter.dart';
import '../../services/business_reporting_service.dart';
import '../../services/csv_service.dart';
import '../../services/feature_access.dart';
import '../../services/license_service.dart';
import '../../services/pdf/pdf_report_builder.dart';
import '../../services/pdf_service.dart';
import '../../utils/format_utils.dart';
import '../../utils/error_utils.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_status_colors.dart';
import '../../widgets/access/screen_access_gate.dart';
import '../../widgets/pro_upgrade_sheet.dart';
import '../../widgets/report_export_menu.dart';
import '../../widgets/responsive.dart';
import 'report_date_filter.dart';
import 'reports_date_scope.dart';

class AdvancedInventoryAnalyticsScreen extends StatefulWidget {
  const AdvancedInventoryAnalyticsScreen({super.key});

  @override
  State<AdvancedInventoryAnalyticsScreen> createState() =>
      _AdvancedInventoryAnalyticsScreenState();
}

class _AdvancedInventoryAnalyticsScreenState
    extends State<AdvancedInventoryAnalyticsScreen>
    with SingleTickerProviderStateMixin {
  DateRangeFilter _range = ReportsDateNotifier.instance.range;
  AdvancedInventoryMetrics? _metrics;
  List<String> _categories = [];
  String? _selectedCategory;
  bool _loading = true;
  String? _error;
  int _querySeq = 0;
  late TabController _tabController;

  static final _numFmt = NumberFormat('#,##0.##');

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _checkEntitlementAndLoad();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _checkEntitlementAndLoad() async {
    final entitlement = await LicenseService.instance.checkEntitlement(
      force: true,
    );
    if (!FeatureAccess.canAccess(Feature.advancedReports, entitlement)) {
      if (mounted) {
        final activated = await ProUpgradeSheet.show(
          context,
          feature: Feature.advancedReports,
        );
        if (activated && mounted) {
          final updated = await LicenseService.instance.checkEntitlement(
            force: true,
          );
          if (FeatureAccess.canAccess(Feature.advancedReports, updated)) {
            await _load();
            return;
          }
        }
        if (mounted) Navigator.of(context).pop();
      }
      return;
    }
    await _load();
  }

  Future<void> _load() async {
    final seq = ++_querySeq;
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final db = await DatabaseHelper.instance.database;
      final catRows = await db.rawQuery(
        "SELECT DISTINCT category FROM products WHERE category IS NOT NULL AND category != '' ORDER BY category ASC",
      );
      if (!mounted || seq != _querySeq) return;
      _categories = catRows.map((r) => r['category'] as String).toList();

      final metrics = await BusinessReportingService.instance
          .getAdvancedInventoryMetrics(
            from: _range.from,
            to: _range.to,
            category: _selectedCategory,
          );

      if (!mounted || seq != _querySeq) return;
      setState(() {
        _metrics = metrics;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _querySeq) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  PdfReportData _buildPdfData(AppLocalizations l10n) {
    final columns = [
      PdfReportColumn(title: l10n.product, flex: 2.2),
      PdfReportColumn(title: l10n.category, flex: 1.4),
      PdfReportColumn(title: l10n.stock, flex: 1.2, align: pw.TextAlign.right),
      PdfReportColumn(
        title: l10n.salesVelocity,
        flex: 1.4,
        align: pw.TextAlign.right,
      ),
      PdfReportColumn(
        title: l10n.estimatedDaysRemaining,
        flex: 1.4,
        align: pw.TextAlign.right,
      ),
      PdfReportColumn(
        title: l10n.reorderRecommendations,
        flex: 1.4,
        align: pw.TextAlign.right,
      ),
    ];

    final rows = _metrics!.velocityItems.map((item) {
      return <String>[
        item.product.name,
        item.product.category ?? '—',
        FormatUtils.formatQuantity(item.stockQuantity),
        FormatUtils.formatDecimal(item.salesVelocity),
        item.estimatedDaysRemaining != null
            ? '~${item.estimatedDaysRemaining}'
            : '—',
        item.reorderSuggestion > 0
            ? FormatUtils.formatQuantity(item.reorderSuggestion)
            : '—',
      ];
    }).toList();

    return PdfReportData(
      title: l10n.advancedInventoryAnalytics,
      dateRange: _range.label(l10n),
      summaryCards: [
        PdfReportSummaryCard(
          label: l10n.inventoryTurnover,
          value: FormatUtils.formatDecimal(_metrics!.inventoryTurnoverRatio),
        ),
        PdfReportSummaryCard(
          label: l10n.tiedUpCapital,
          value: _numFmt.format(_metrics!.totalTiedUpCapitalInSlowMoving),
        ),
        PdfReportSummaryCard(
          label: l10n.reorderRecommendations,
          value: '${_metrics!.reorderCount}',
        ),
        PdfReportSummaryCard(
          label: l10n.negativeMarginAlert,
          value: '${_metrics!.negativeMarginCount}',
        ),
      ],
      columns: columns,
      rows: rows,
    );
  }

  Future<void> _exportPdf({required bool isShare}) async {
    if (_metrics == null) return;
    final l10n = AppLocalizations.of(context);
    final business = await DatabaseHelper.instance.getFirstBusiness();
    if (business == null) return;
    final data = _buildPdfData(l10n);

    try {
      if (isShare) {
        await PdfService.shareReportPdf(
          data: data,
          business: business,
          l10n: l10n,
        );
      } else {
        await PdfService.printOrShareReportPdf(
          data: data,
          business: business,
          l10n: l10n,
        );
      }
    } catch (_) {}
  }

  Future<void> _shareWhatsApp(AppLocalizations l10n) async {
    final metrics = _metrics;
    if (metrics == null) return;
    final text =
        '${l10n.advancedInventoryAnalytics} · ${_range.label(l10n)}\n'
        '${l10n.inventoryTurnover}: ${FormatUtils.formatDecimal(metrics.inventoryTurnoverRatio)}\n'
        '${l10n.tiedUpCapital}: ${_numFmt.format(metrics.totalTiedUpCapitalInSlowMoving)}\n'
        '${l10n.reorderRecommendations}: ${metrics.reorderCount}';
    await PdfService.shareText(text: text);
  }

  Future<void> _exportCsv(AppLocalizations l10n) async {
    final metrics = _metrics;
    if (metrics == null) return;
    final headers = [
      l10n.product,
      l10n.category,
      l10n.stock,
      l10n.salesVelocity,
      l10n.estimatedDaysRemaining,
      l10n.reorderRecommendations,
    ];
    final csvRows = metrics.velocityItems.map((item) {
      return [
        item.product.name,
        item.product.category ?? '',
        item.stockQuantity,
        item.salesVelocity,
        item.estimatedDaysRemaining ?? '',
        item.reorderSuggestion,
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
            'inventory_analytics_${DateFormat('yyyyMMdd').format(DateTime.now())}.csv',
      );
    } catch (_) {}
  }

  void _openExportMenu(BuildContext context, AppLocalizations l10n) {
    ReportExportMenu.show(
      context: context,
      title: l10n.advancedInventoryAnalytics,
      onPrintPdf: () => _exportPdf(isShare: false),
      onSharePdf: () => _exportPdf(isShare: true),
      onShareWhatsApp: () => _shareWhatsApp(l10n),
      onExportCsv: () => _exportCsv(l10n),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;

    return ScreenAccessGate(
      screenType: AdvancedInventoryAnalyticsScreen,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.advancedInventoryAnalytics),
          actions: [
            IconButton(
              icon: const Icon(Icons.picture_as_pdf_outlined),
              tooltip: l10n.printOrShareReport,
              onPressed: _metrics != null && ReportExportMenu.canExport()
                  ? () => _openExportMenu(context, l10n)
                  : null,
            ),
          ],
          bottom: TabBar(
            controller: _tabController,
            isScrollable: true,
            tabs: [
              Tab(text: l10n.salesVelocity),
              Tab(
                text:
                    '${l10n.slowMovingStock} (${_metrics?.slowMovingCount ?? 0})',
              ),
              Tab(
                text:
                    '${l10n.negativeMarginAlert} (${_metrics?.negativeMarginCount ?? 0})',
              ),
              Tab(text: l10n.categoryValuationShare),
            ],
          ),
        ),
        body: ResponsiveCenter(
          child: Column(
            children: [
              // Date Filter
              ReportDateFilter(
                range: _range,
                onChanged: (newRange) {
                  setState(() => _range = newRange);
                  ReportsDateScope.update(context, newRange);
                  _load();
                },
              ),

              // Category Filter
              if (_categories.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      Text(
                        l10n.category,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(width: 8),
                      DropdownButton<String?>(
                        value: _selectedCategory,
                        hint: Text(
                          l10n.allCategories,
                          style: const TextStyle(fontSize: 12),
                        ),
                        items: [
                          DropdownMenuItem(
                            value: null,
                            child: Text(
                              l10n.allCategories,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                          ..._categories.map(
                            (c) => DropdownMenuItem(
                              value: c,
                              child: Text(
                                c,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ),
                        ],
                        onChanged: (val) {
                          setState(() => _selectedCategory = val);
                          _load();
                        },
                      ),
                    ],
                  ),
                ),

              // Key Metrics Summary Cards
              if (_metrics != null) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      _chip(
                        l10n.inventoryTurnover,
                        FormatUtils.formatDecimal(
                          _metrics!.inventoryTurnoverRatio,
                        ),
                        AppStatusColors.fg(context, AppStatus.info),
                      ),
                      const SizedBox(width: 8),
                      _chip(
                        l10n.tiedUpCapital,
                        _numFmt.format(
                          _metrics!.totalTiedUpCapitalInSlowMoving,
                        ),
                        AppStatusColors.fg(context, AppStatus.warning),
                      ),
                      const SizedBox(width: 8),
                      _chip(
                        l10n.reorderRecommendations,
                        '${_metrics!.reorderCount}',
                        AppStatusColors.fg(context, AppStatus.success),
                      ),
                      const SizedBox(width: 8),
                      _chip(
                        l10n.negativeMarginAlert,
                        '${_metrics!.negativeMarginCount}',
                        _metrics!.negativeMarginCount > 0
                            ? cs.error
                            : cs.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ],

              const Divider(height: 1),

              // Tab Views
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                    ? AppErrorState(
                        message: ErrorUtils.toFriendlyMessage(
                          _error!,
                          AppLocalizations.of(context),
                        ),
                        onRetry: _load,
                      )
                    : TabBarView(
                        controller: _tabController,
                        children: [
                          // 1. Sales Velocity & Reorder Suggestions
                          _buildVelocityTab(l10n, cs),

                          // 2. Slow-Moving Stock
                          _buildSlowMovingTab(l10n, cs),

                          // 3. Negative Margins
                          _buildNegativeMarginTab(l10n, cs),

                          // 4. Category Valuation Share
                          _buildCategoryShareTab(l10n, cs),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(String label, String value, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.2)),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 13,
                color: color,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 9,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVelocityTab(AppLocalizations l10n, ColorScheme cs) {
    final items = _metrics?.velocityItems ?? [];
    if (items.isEmpty) return Center(child: Text(l10n.noMatchingProduct));

    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (ctx, idx) {
        final it = items[idx];
        return ListTile(
          title: Text(
            it.product.name,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          subtitle: Text(
            '${l10n.stock}: ${FormatUtils.formatQuantity(it.stockQuantity)} • '
            '${l10n.salesVelocity}: ${FormatUtils.formatDecimal(it.salesVelocity)}${l10n.perDaySuffix} • '
            '${l10n.estimatedDaysRemaining}: ${it.estimatedDaysRemaining != null ? l10n.daysRemainingCount(it.estimatedDaysRemaining!) : "—"}',
            style: const TextStyle(fontSize: 11),
          ),
          trailing: it.reorderSuggestion > 0
              ? Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: AppStatusColors.bg(ctx, AppStatus.warning),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    l10n.reorderSuggestionTag(
                      FormatUtils.formatQuantity(it.reorderSuggestion),
                    ),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: AppStatusColors.fg(ctx, AppStatus.warning),
                    ),
                  ),
                )
              : null,
        );
      },
    );
  }

  Widget _buildSlowMovingTab(AppLocalizations l10n, ColorScheme cs) {
    final items = _metrics?.slowMovingItems ?? [];
    if (items.isEmpty) return Center(child: Text(l10n.noMatchingProduct));

    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (ctx, idx) {
        final it = items[idx];
        return ListTile(
          leading: Icon(
            Icons.hourglass_bottom_rounded,
            color: AppStatusColors.fg(ctx, AppStatus.warning),
          ),
          title: Text(
            it.product.name,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          subtitle: Text(
            '${l10n.stock}: ${FormatUtils.formatQuantity(it.stockQuantity)} ${it.product.unit ?? ""} • '
            '${l10n.category}: ${it.product.category ?? "—"}',
            style: const TextStyle(fontSize: 11),
          ),
          trailing: it.valuation != null
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      _numFmt.format(it.valuation),
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                        color: AppStatusColors.fg(ctx, AppStatus.warning),
                      ),
                    ),
                    Text(
                      l10n.tiedUpCapital,
                      style: TextStyle(fontSize: 9, color: cs.onSurfaceVariant),
                    ),
                  ],
                )
              : null,
        );
      },
    );
  }

  Widget _buildNegativeMarginTab(AppLocalizations l10n, ColorScheme cs) {
    final items = _metrics?.negativeMarginItems ?? [];
    if (items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.check_circle_outline,
                size: 48,
                color: AppStatusColors.fg(context, AppStatus.success),
              ),
              const SizedBox(height: 8),
              Text(
                l10n.noProductsBelowCost,
                style: TextStyle(
                  fontSize: 13,
                  color: AppStatusColors.fg(context, AppStatus.success),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (ctx, idx) {
        final p = items[idx];
        final avgCost = p.averageCost ?? 0.0;
        final loss = avgCost - p.salePrice;

        return ListTile(
          leading: Icon(Icons.warning_rounded, color: cs.error),
          title: Text(
            p.name,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          subtitle: Text(
            '${l10n.sellingPrice}: ${_numFmt.format(p.salePrice)} | ${l10n.averageCost}: ${_numFmt.format(avgCost)}',
            style: const TextStyle(fontSize: 11),
          ),
          trailing: Text(
            l10n.lossAmount(_numFmt.format(loss)),
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 12,
              color: cs.error,
            ),
          ),
        );
      },
    );
  }

  Widget _buildCategoryShareTab(AppLocalizations l10n, ColorScheme cs) {
    final items = _metrics?.categoryValuations ?? [];
    if (items.isEmpty) return Center(child: Text(l10n.noMatchingProduct));

    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (ctx, idx) {
        final cat = items[idx];
        return ListTile(
          leading: CircleAvatar(
            backgroundColor: cs.primaryContainer,
            child: Text(
              FormatUtils.formatPercent(cat.sharePercentage, decimals: 0),
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: cs.onPrimaryContainer,
              ),
            ),
          ),
          title: Text(
            cat.category,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          subtitle: Text(
            '${cat.productCount} ${l10n.product}',
            style: const TextStyle(fontSize: 11),
          ),
          trailing: Text(
            _numFmt.format(cat.valuationAtCost),
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
          ),
        );
      },
    );
  }
}
