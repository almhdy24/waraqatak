import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/business.dart';
import '../models/date_range_filter.dart';
import '../models/document.dart';
import '../models/entitlement.dart';
import '../services/business_alerts_service.dart';
import '../services/feature_access.dart';
import '../services/license_service.dart';
import '../services/access/access_guard.dart';
import '../services/access/permission_registry.dart';
import '../services/access/session_manager.dart';
import '../widgets/access/permission_gate.dart';
import '../widgets/app_date_picker.dart';
import '../widgets/app_design_tokens.dart';
import '../widgets/app_empty_state.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_icons.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_metric_card.dart';
import '../widgets/app_section_header.dart';
import '../widgets/app_status_colors.dart';
import '../widgets/pro_upgrade_sheet.dart';
import '../widgets/status_badge.dart';
import 'activation_screen.dart';
import 'business_alerts_screen.dart';
import 'cash_shift_screen.dart';
import 'cheques_screen.dart';
import 'business_setup_screen.dart';
import 'custom_document_screen.dart';
import 'document_detail_screen.dart';
import 'documents_screen.dart';
import 'invoice_screen.dart';
import 'quick_sale_screen.dart';
import 'inventory_screen.dart';
import 'purchase_screen.dart';
import 'quotation_screen.dart';
import 'reports_screen.dart';
import 'voucher_screen.dart';
import 'notifications_inbox_screen.dart';
import '../services/app_ops_service.dart';
import '../widgets/responsive.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.onViewAllDocuments});

  /// Switches the shell to the Documents tab (UX-1). When null (the screen
  /// is pushed on its own) the Documents list is opened as a route.
  final VoidCallback? onViewAllDocuments;

  @override
  HomeScreenState createState() => HomeScreenState();
}

class HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  Business? _business;
  List<Document> _recentDocuments = [];
  Map<String, dynamic> _dashboardData = {};
  DateRangeFilter _dateRange = DateRangeFilter.thisMonth();
  bool _loading = true;
  String? _error;
  EntitlementState? _entitlement;
  bool _freeModeBannerDismissed = false;
  List<BusinessAlert> _alerts = const []; // S2-10

  static final _numFmt = NumberFormat('#,##0');
  static final _dateFmt = DateFormat('dd/MM/yyyy');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    AppOpsService.instance.init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshEntitlement();
      AppOpsService.instance.syncInbox();
    }
  }

  /// Re-evaluates the entitlement (not the cached one) and shows it.
  Future<EntitlementState?> _refreshEntitlement() async {
    try {
      final e = await LicenseService.instance.checkEntitlement(force: true);
      if (mounted) setState(() => _entitlement = e);
      return e;
    } catch (_) {
      return _entitlement;
    }
  }

  void reload() => _load();

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final db = DatabaseHelper.instance;
      final business = await db.getFirstBusiness();
      final results = await Future.wait([
        Future.value(business),
        db.getPeriodSummary(
          from: _dateRange.from,
          to: _dateRange.to,
          currencyCode: business?.currencyCode,
        ),
        db.getRecentDocuments(limit: 5),
      ]);

      // Load entitlement from cache (no I/O if already checked this session).
      LicenseService.instance
          .checkEntitlement(force: false)
          .then((e) {
            if (mounted) setState(() => _entitlement = e);
          })
          .catchError((_) {});

      // S2-10: local alerts, loaded after the dashboard; a failure here must
      // not break it.
      BusinessAlertsService.instance
          .compute()
          .then((alerts) {
            if (mounted) setState(() => _alerts = alerts);
          })
          .catchError((Object e) {
            debugPrint('Business alerts failed: $e');
          });

      if (!mounted) return;
      setState(() {
        _business = results[0] as Business?;
        _dashboardData = results[1] as Map<String, dynamic>;
        _recentDocuments = results[2] as List<Document>;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _viewAllDocuments() {
    final open = widget.onViewAllDocuments;
    if (open != null) {
      open();
    } else {
      _openScreen(const DocumentsScreen());
    }
  }

  Future<void> _openScreen(Widget screen) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
    if (mounted) _load();
  }

  /// Open the activation screen and refresh entitlement on return.
  Future<void> _openActivationScreen() async {
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const ActivationScreen()),
    );
    if (!mounted) return;
    LicenseService.instance.invalidateCache();
    _load();
  }

  /// Gate a Pro feature. Shows [ProUpgradeSheet] when access is denied,
  /// then routes to activation screen if the user chooses to enter a key.
  Future<void> _openProGated(
    Feature feature,
    Future<void> Function() open,
  ) async {
    // Never trust the entitlement cached when the screen loaded: it may have
    // expired since.
    final entitlement = await _refreshEntitlement();
    if (!mounted) return;
    if (FeatureAccess.canAccess(feature, entitlement)) {
      await open();
      return;
    }
    if (!mounted) return;
    final result = await ProUpgradeSheet.show(context, feature: feature);
    if (result == true && mounted) {
      _load();
      final updated = await _refreshEntitlement();
      if (FeatureAccess.canAccess(feature, updated)) {
        await open();
      }
    }
  }

  Future<void> _pickCustomRange() async {
    final now = DateTime.now();
    final picked = await AppDatePicker.showRange(
      context: context,
      firstDate: DateTime(now.year - 3),
      lastDate: now,
      initialDateRange: DateTimeRange(
        start: _dateRange.from,
        end: _dateRange.to,
      ),
    );
    if (picked != null && mounted) {
      setState(
        () => _dateRange = DateRangeFilter.custom(picked.start, picked.end),
      );
      _load();
    }
  }

  void _showOtherDocumentsSheet() {
    final l10n = AppLocalizations.of(context);
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                l10n.createDocument,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            if (_can(PermissionRegistry.purchasesCreate))
              ListTile(
                leading: const Icon(Icons.shopping_cart_outlined),
                title: Text(l10n.purchase),
                trailing: const ProBadge(),
                onTap: () async {
                  Navigator.pop(ctx);
                  await _openProGated(
                    Feature.purchases,
                    () => _openScreen(const PurchaseScreen()),
                  );
                },
              ),
            if (_can(PermissionRegistry.salesCreate))
              ListTile(
                leading: const Icon(Icons.request_quote_outlined),
                title: Text(l10n.quotation),
                onTap: () {
                  Navigator.pop(ctx);
                  _openScreen(const QuotationScreen());
                },
              ),
            if (_can(PermissionRegistry.vouchersCreate))
              ListTile(
                leading: const Icon(Icons.call_received),
                title: Text(l10n.paymentReceipt),
                onTap: () {
                  Navigator.pop(ctx);
                  _openScreen(
                    const VoucherScreen(type: VoucherType.paymentReceipt),
                  );
                },
              ),
            if (_can(PermissionRegistry.vouchersCreate))
              ListTile(
                leading: const Icon(Icons.money_off),
                title: Text(l10n.expenseVoucher),
                onTap: () {
                  Navigator.pop(ctx);
                  _openScreen(
                    const VoucherScreen(type: VoucherType.expenseVoucher),
                  );
                },
              ),
            if (_can(PermissionRegistry.salesCreate))
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: Text(l10n.customDocument),
                onTap: () {
                  Navigator.pop(ctx);
                  _openScreen(const CustomDocumentScreen());
                },
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final primaryColor = Theme.of(context).colorScheme.primary;

    if (_loading) {
      return const Scaffold(body: AppLoadingView());
    }

    if (_error != null) {
      return Scaffold(
        body: ResponsiveCenter(
          child: AppErrorState(message: l10n.operationFailed, onRetry: _load),
        ),
      );
    }

    if (_business == null) {
      final theme = Theme.of(context);
      return Scaffold(
        appBar: AppBar(title: Text(l10n.appTitle), centerTitle: true),
        body: ResponsiveCenter(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 88,
                      height: 88,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.add_business_rounded,
                        size: 44,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      l10n.appTitle,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.welcomeFirstTime,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 32),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton.icon(
                        onPressed: () =>
                            _openScreen(const BusinessSetupScreen()),
                        icon: const Icon(Icons.store_rounded),
                        label: Text(l10n.setupBusiness),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final currencySymbol = _business!.currencySymbol;
    final cs = Theme.of(context).colorScheme;
    final d = _dashboardData;
    final double sales = (d['sales'] as num?)?.toDouble() ?? 0;
    final double purchases = (d['purchases'] as num?)?.toDouble() ?? 0;
    final double paymentsIn = (d['paymentsIn'] as num?)?.toDouble() ?? 0;
    final double paymentsOut = (d['paymentsOut'] as num?)?.toDouble() ?? 0;
    final double customerOutstanding =
        (d['customerOutstanding'] as num?)?.toDouble() ?? 0;
    final double supplierPayable =
        (d['supplierPayable'] as num?)?.toDouble() ?? 0;
    final int totalProducts = (d['totalProducts'] as num?)?.toInt() ?? 0;
    final int lowStock = (d['lowStock'] as num?)?.toInt() ?? 0;
    final int outOfStock = (d['outOfStock'] as num?)?.toInt() ?? 0;

    final canCreateInvoice = _can(PermissionRegistry.salesCreate);
    final alertCount = _alerts.fold<int>(0, (s, a) => s + a.count);

    return Scaffold(
      appBar: AppBar(
        title: Text(_business!.name),
        centerTitle: true,
        actions: [
          ValueListenableBuilder<int>(
            valueListenable: AppOpsService.instance.unreadCount,
            builder: (context, unread, _) {
              return IconButton(
                icon: Badge(
                  isLabelVisible: unread > 0,
                  label: Text('$unread'),
                  child: const Icon(Icons.notifications_outlined),
                ),
                tooltip: l10n.inboxTitle,
                onPressed: () async {
                  await _openScreen(const NotificationsInboxScreen());
                  AppOpsService.instance.refreshUnreadCount();
                },
              );
            },
          ),
        ],
      ),
      // UX-1: «فاتورة جديدة» is the home primary action (same route as
      // before), shown only to users allowed to create sales.
      floatingActionButton: canCreateInvoice
          ? FloatingActionButton.extended(
              key: const ValueKey('home_new_invoice_fab'),
              heroTag: 'home_new_invoice_fab',
              onPressed: () => _openScreen(const InvoiceScreen()),
              icon: const Icon(Icons.receipt_long),
              label: Text(l10n.createInvoice),
            )
          : null,
      body: ResponsiveCenter(
        child: RefreshIndicator(
          onRefresh: _load,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            // Bottom room for the extended FAB so it never covers the last
            // card.
            padding: EdgeInsetsDirectional.fromSTEB(
              _gap,
              _gap,
              _gap,
              canCreateInvoice ? _fabClearance : _gap,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Subscription status banner (trial countdown / renewal warning)
                if (_buildSubscriptionBanner(l10n) case final banner?) banner,

                // Quick actions
                // UX-1 X-03: only actions this user may complete.
                if (canCreateInvoice || _canAnyOtherDocument)
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 52),
                    child: Row(
                      children: [
                        if (canCreateInvoice)
                          Expanded(
                            key: const ValueKey('home_quick_sale'),
                            child: FilledButton.icon(
                              onPressed: () =>
                                  _openScreen(const QuickSaleScreen()),
                              icon: const Icon(Icons.point_of_sale),
                              label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  l10n.posQuickSale,
                                  style: const TextStyle(fontSize: 16),
                                ),
                              ),
                              style: FilledButton.styleFrom(
                                backgroundColor: primaryColor,
                                foregroundColor: Theme.of(
                                  context,
                                ).colorScheme.onPrimary,
                              ),
                            ),
                          ),
                        if (canCreateInvoice && _canAnyOtherDocument)
                          const SizedBox(width: 8),
                        if (_canAnyOtherDocument)
                          Expanded(
                            key: const ValueKey('home_other_document'),
                            child: OutlinedButton.icon(
                              onPressed: _showOtherDocumentsSheet,
                              icon: const Icon(Icons.add_circle_outline),
                              label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  l10n.otherDocument,
                                  style: const TextStyle(fontSize: 16),
                                ),
                              ),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: primaryColor,
                                side: BorderSide(color: primaryColor),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),

                const SizedBox(height: _gap),

                // Date range filter chips
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _dateChip(l10n.today, DateRangePreset.today, l10n),
                      const SizedBox(width: 6),
                      _dateChip(
                        l10n.last7Days,
                        DateRangePreset.last7Days,
                        l10n,
                      ),
                      const SizedBox(width: 6),
                      _dateChip(
                        l10n.thisMonth,
                        DateRangePreset.thisMonth,
                        l10n,
                      ),
                      const SizedBox(width: 6),
                      FilterChip(
                        label: Text(
                          _dateRange.preset == DateRangePreset.custom
                              ? _dateRange.label(l10n)
                              : l10n.customRange,
                        ),
                        selected: _dateRange.preset == DateRangePreset.custom,
                        onSelected: (_) => _pickCustomRange(),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: _gap),

                PermissionGate(
                  permission: PermissionRegistry.dashboardViewTotals,
                  child: Column(
                    children: [
                      // Financial cards 2x2
                      _metricPair(
                        _statCard(
                          l10n.salesPeriod,
                          '${_numFmt.format(sales)} $currencySymbol',
                          icon: Icons.trending_up_rounded,
                          color: AppStatusColors.fg(context, AppStatus.success),
                        ),
                        _statCard(
                          l10n.purchasesPeriod,
                          '${_numFmt.format(purchases)} $currencySymbol',
                          icon: Icons.shopping_cart_outlined,
                          color: AppStatusColors.fg(context, AppStatus.warning),
                        ),
                      ),
                      const SizedBox(height: _gap),
                      _metricPair(
                        _statCard(
                          l10n.paymentsIn,
                          '${_numFmt.format(paymentsIn)} $currencySymbol',
                          icon: Icons.call_received_rounded,
                          color: cs.tertiary,
                        ),
                        _statCard(
                          l10n.paymentsOut,
                          '${_numFmt.format(paymentsOut)} $currencySymbol',
                          icon: Icons.call_made_rounded,
                          color: cs.error,
                        ),
                      ),
                      const SizedBox(height: _gap),
                      // Balance cards (all-time)
                      _metricPair(
                        _statCard(
                          key: const ValueKey('home_receivable_card'),
                          l10n.receivable,
                          '${_numFmt.format(customerOutstanding)} $currencySymbol',
                          icon: Icons.person_outlined,
                          // UX-1: money owed to you is good news (never
                          // red); zero is neutral.
                          color: customerOutstanding > 0
                              ? AppStatusColors.fg(context, AppStatus.success)
                              : AppStatusColors.fg(context, AppStatus.neutral),
                          subtitle: l10n.allTimeBalance,
                        ),
                        _statCard(
                          key: const ValueKey('home_payable_card'),
                          l10n.payable,
                          '${_numFmt.format(supplierPayable)} $currencySymbol',
                          icon: Icons.store_outlined,
                          color: supplierPayable > 0
                              ? AppStatusColors.fg(context, AppStatus.warning)
                              : AppStatusColors.fg(context, AppStatus.neutral),
                          subtitle: l10n.allTimeBalance,
                        ),
                      ),
                    ],
                  ),
                ),

                // Inventory status (only when there are tracked products).
                // UX-1: icon, then the title block in an Expanded (Pro chip
                // after the title), so nothing overlaps at 360 dp / 1.3x.
                if (totalProducts > 0) ...[
                  const SizedBox(height: _gap),
                  _homeCard(
                    key: const ValueKey('home_inventory_card'),
                    onTap: () => _openProGated(
                      Feature.inventory,
                      () => _openScreen(const InventoryScreen()),
                    ),
                    child: Row(
                      children: [
                        _leadingIcon(Icons.warehouse_outlined, cs.primary),
                        const SizedBox(width: AppDesignTokens.space12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      l10n.inventorySummary,
                                      style: _cardTitleStyle(context),
                                    ),
                                  ),
                                  if (!FeatureAccess.canAccess(
                                    Feature.inventory,
                                    _entitlement,
                                  )) ...[
                                    const SizedBox(
                                      width: AppDesignTokens.space8,
                                    ),
                                    const ProBadge(),
                                  ],
                                ],
                              ),
                              const SizedBox(height: AppDesignTokens.space4),
                              Wrap(
                                spacing: AppDesignTokens.space6,
                                runSpacing: AppDesignTokens.space4,
                                children: [
                                  if (outOfStock > 0)
                                    _badge(
                                      l10n.outOfStockCount(outOfStock),
                                      cs.error,
                                    ),
                                  if (lowStock > 0)
                                    _badge(
                                      l10n.lowStockCount(lowStock),
                                      AppStatusColors.fg(
                                        context,
                                        AppStatus.warning,
                                      ),
                                    ),
                                  if (outOfStock == 0 && lowStock == 0)
                                    Text(
                                      l10n.trackedProductsCount(totalProducts),
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: AppDesignTokens.space4),
                        Icon(
                          AppIcons.chevronForward(context),
                          size: AppDesignTokens.icon18,
                          color: cs.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: _gap),

                // S2-10: business alerts
                if (_alerts.isNotEmpty) ...[
                  _homeCard(
                    key: const ValueKey('home_alerts_card'),
                    onTap: () => _openScreen(const BusinessAlertsScreen()),
                    child: Row(
                      children: [
                        // UX-1: the alert count sits on the bell.
                        Semantics(
                          label: l10n.businessAlertsBadge(alertCount),
                          excludeSemantics: true,
                          child: Badge(
                            key: const ValueKey('home_alerts_badge'),
                            label: Text(_numFmt.format(alertCount)),
                            isLabelVisible: alertCount > 0,
                            child: _leadingIcon(
                              Icons.notifications_active_outlined,
                              AppStatusColors.fg(context, AppStatus.warning),
                            ),
                          ),
                        ),
                        const SizedBox(width: AppDesignTokens.space12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.businessAlerts,
                                style: _cardTitleStyle(context),
                              ),
                              const SizedBox(height: AppDesignTokens.space4),
                              Text(
                                _alerts
                                    .map(
                                      (a) => l10n.alertTypeLabel(a.type.name),
                                    )
                                    .join(' · '),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(color: cs.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: AppDesignTokens.space4),
                        Icon(
                          AppIcons.chevronForward(context),
                          size: AppDesignTokens.icon18,
                          color: cs.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: _gap),
                ],

                // UX-1: reports, cash shifts and cheques as one row of equal
                // tiles (same routes and permission gates as before).
                Row(
                  key: const ValueKey('home_shortcuts_row'),
                  children: [
                    for (final (i, t) in [
                      (
                        Icons.bar_chart_rounded,
                        l10n.viewReports,
                        () => _openScreen(const ReportsScreen()),
                      ),
                      if (_can(PermissionRegistry.shiftsOpen))
                        (
                          Icons.point_of_sale_outlined,
                          l10n.cashShifts,
                          () => _openScreen(const CashShiftScreen()),
                        ),
                      if (_can(PermissionRegistry.chequesManage))
                        (
                          Icons.money_outlined,
                          l10n.cheques,
                          () => _openScreen(const ChequesScreen()),
                        ),
                    ].indexed) ...[
                      if (i > 0) const SizedBox(width: AppDesignTokens.space8),
                      Expanded(child: _shortcutTile(t.$1, t.$2, t.$3)),
                    ],
                  ],
                ),

                const SizedBox(height: _gap),

                // Recent documents
                // UX-1: no count bubble (always 5 or fewer); «عرض الكل»
                // opens the Documents tab.
                AppSectionHeader(
                  key: const ValueKey('home_recent_header'),
                  title: l10n.recentDocuments,
                  actionLabel: _recentDocuments.isEmpty ? null : l10n.viewAll,
                  onAction: _viewAllDocuments,
                  padding: const EdgeInsetsDirectional.only(
                    bottom: AppDesignTokens.space8,
                  ),
                ),
                if (_recentDocuments.isEmpty)
                  AppEmptyState(
                    icon: Icons.receipt_long_outlined,
                    title: l10n.noDocuments,
                    actionLabel: canCreateInvoice ? l10n.createInvoice : null,
                    onAction: canCreateInvoice
                        ? () => _openScreen(const InvoiceScreen())
                        : null,
                  )
                else
                  ..._recentDocuments.map(
                    (doc) => Padding(
                      padding: const EdgeInsetsDirectional.only(
                        bottom: AppDesignTokens.space8,
                      ),
                      child: _homeCard(
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) =>
                                DocumentDetailScreen(documentId: doc.id!),
                          ),
                        ).then((_) => _load()),
                        child: Row(
                          children: [
                            _leadingIcon(_iconForType(doc.type), primaryColor),
                            const SizedBox(width: AppDesignTokens.space12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    doc.documentNumber,
                                    style: _cardTitleStyle(context),
                                  ),
                                  const SizedBox(
                                    height: AppDesignTokens.space2,
                                  ),
                                  Text(
                                    doc.recipientName?.isNotEmpty == true
                                        ? doc.recipientName!
                                        : _dateFmt.format(doc.date),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(color: cs.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: AppDesignTokens.space8),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(
                                  '${_numFmt.format(doc.total)} ${doc.currencySymbol}',
                                  style: Theme.of(context).textTheme.titleSmall
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: AppDesignTokens.space4),
                                StatusBadge(status: doc.status),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget? _buildSubscriptionBanner(AppLocalizations l10n) {
    final e = _entitlement;
    if (e == null) return null;

    String? message;
    AppStatus status = AppStatus.info;
    bool isWarning = false;
    bool dismissible = false;
    String? actionLabel;
    VoidCallback? onAction;

    switch (e.status) {
      case EntitlementStatus.trialActive:
        isWarning = e.trialDaysRemaining <= 5;
        message = '${l10n.daysLeftInTrial}: ${e.trialDaysRemaining}';
        status = isWarning ? AppStatus.warning : AppStatus.success;
        actionLabel = l10n.enterActivationKeyAction;
        onAction = _openActivationScreen;
      case EntitlementStatus.licensed:
        if (e.licenseExpiresAt != null) {
          final daysLeft = e.licenseExpiresAt!
              .difference(DateTime.now())
              .inDays;
          if (daysLeft <= 14) {
            message =
                '${l10n.licenseExpiresOn} ${e.licenseExpiresAt!.toLocal().toString().split(' ').first}';
            status = AppStatus.warning;
            isWarning = true;
            actionLabel = l10n.enterActivationKeyAction;
            onAction = _openActivationScreen;
          }
        }
      case EntitlementStatus.trialExpired:
      case EntitlementStatus.licenseExpired:
        if (_freeModeBannerDismissed) return null;
        dismissible = true;
        message = l10n.freeModeBannerMsg;
        status = AppStatus.info;
        actionLabel = l10n.enterActivationKeyAction;
        onAction = _openActivationScreen;
      case EntitlementStatus.licenseRevoked:
        if (_freeModeBannerDismissed) return null;
        dismissible = true;
        message = l10n.freeModeBannerMsg;
        status = AppStatus.warning;
        isWarning = true;
        actionLabel = l10n.enterActivationKeyAction;
        onAction = _openActivationScreen;
    }

    if (message == null) return null;

    final bgColor = AppStatusColors.bg(context, status);
    final textColor = AppStatusColors.fg(context, status);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(
            isWarning ? Icons.warning_amber_rounded : Icons.info_outline,
            size: 18,
            color: textColor,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 13,
                color: textColor,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (onAction != null && actionLabel != null) ...[
            const SizedBox(width: 4),
            InkWell(
              onTap: onAction,
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Text(
                  actionLabel,
                  style: TextStyle(
                    fontSize: 12,
                    color: textColor,
                    fontWeight: FontWeight.bold,
                    decoration: TextDecoration.underline,
                  ),
                ),
              ),
            ),
          ],
          if (dismissible) ...[
            const SizedBox(width: 4),
            InkWell(
              onTap: () => setState(() => _freeModeBannerDismissed = true),
              borderRadius: BorderRadius.circular(16),
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(Icons.close, size: 18, color: textColor),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _dateChip(
    String label,
    DateRangePreset preset,
    AppLocalizations l10n,
  ) {
    final selected = _dateRange.preset == preset;
    return FilterChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) {
        final newRange = switch (preset) {
          DateRangePreset.today => DateRangeFilter.today(),
          DateRangePreset.yesterday => DateRangeFilter.yesterday(),
          DateRangePreset.thisWeek => DateRangeFilter.thisWeek(),
          DateRangePreset.last7Days => DateRangeFilter.last7Days(),
          DateRangePreset.thisMonth => DateRangeFilter.thisMonth(),
          DateRangePreset.lastMonth => DateRangeFilter.lastMonth(),
          DateRangePreset.previousMonth => DateRangeFilter.previousMonth(),
          DateRangePreset.thisYear => DateRangeFilter.thisYear(),
          DateRangePreset.custom => _dateRange,
        };
        setState(() => _dateRange = newRange);
        _load();
      },
    );
  }

  Widget _statCard(
    String title,
    String value, {
    Key? key,
    required IconData icon,
    required Color color,
    String? subtitle,
  }) {
    return AppMetricCard(
      key: key,
      title: title,
      value: value,
      icon: icon,
      color: color,
      subtitle: subtitle,
      compact: true,
    );
  }

  /// Two KPI cards side by side; stacked on narrow phones with large
  /// text (UX-1 X-02) so amounts keep their full width.
  Widget _metricPair(Widget a, Widget b) {
    final mq = MediaQuery.of(context);
    final stack = mq.size.width < 400 && mq.textScaler.scale(14) / 14 > 1.15;
    if (stack) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          a,
          const SizedBox(height: _gap),
          b,
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: a),
        const SizedBox(width: _gap),
        Expanded(child: b),
      ],
    );
  }

  /// UX-1: one spacing constant between home blocks.
  static const double _gap = AppDesignTokens.space16;

  /// Extended FAB height (56) + its margin (16) + one gap.
  static const double _fabClearance = 88;

  /// Same rule as [PermissionGate]: everything is allowed in single-user
  /// mode.
  static bool get _canAnyOtherDocument =>
      _can(PermissionRegistry.purchasesCreate) ||
      _can(PermissionRegistry.vouchersCreate) ||
      _can(PermissionRegistry.salesCreate);

  static bool _can(String permission) =>
      !SessionManager.instance.isMultiUserEnabled ||
      AccessGuard.can(permission);

  /// UX-1: the home card style (same as [AppMetricCard]): radius 16,
  /// outline border, soft shadow, 16 dp padding.
  Widget _homeCard({Key? key, required Widget child, VoidCallback? onTap}) {
    final cs = Theme.of(context).colorScheme;
    final content = Padding(
      padding: const EdgeInsets.all(AppDesignTokens.space16),
      child: child,
    );
    return Container(
      key: key,
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: AppDesignTokens.br16,
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.6)),
        boxShadow: AppDesignTokens.softShadow(context),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: AppDesignTokens.br16,
        child: onTap == null
            ? content
            : InkWell(
                borderRadius: AppDesignTokens.br16,
                onTap: onTap,
                child: content,
              ),
      ),
    );
  }

  /// Icon above label, at least 48 dp tall; the label may wrap to two
  /// lines at large text sizes instead of being cut.
  Widget _shortcutTile(IconData icon, String label, VoidCallback onTap) {
    final cs = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: AppDesignTokens.minTouchTarget,
      ),
      child: Material(
        color: cs.primary.withValues(alpha: 0.06),
        borderRadius: AppDesignTokens.br12,
        child: InkWell(
          borderRadius: AppDesignTokens.br12,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppDesignTokens.space4,
              vertical: AppDesignTokens.space8,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: cs.primary, size: AppDesignTokens.icon24),
                const SizedBox(height: AppDesignTokens.space4),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: cs.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _leadingIcon(IconData icon, Color color) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(AppDesignTokens.space8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.18 : 0.10),
        borderRadius: AppDesignTokens.br8,
      ),
      child: Icon(icon, size: AppDesignTokens.icon20, color: color),
    );
  }

  static TextStyle? _cardTitleStyle(BuildContext context) => Theme.of(
    context,
  ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600);

  Widget _badge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  IconData _iconForType(String type) {
    return switch (type) {
      'invoice' => Icons.receipt_long,
      'purchase' => Icons.shopping_cart_outlined,
      'quotation' => Icons.request_quote,
      'payment_receipt' => Icons.call_received,
      'expense_voucher' => Icons.money_off,
      _ => Icons.description,
    };
  }
}
