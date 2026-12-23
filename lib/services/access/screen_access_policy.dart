import 'access_error.dart';
import 'access_policy.dart';
import 'permission_registry.dart';
import 'session_manager.dart';

import '../../screens/about_screen.dart';
import '../../screens/feedback_screen.dart';
import '../../screens/activation_screen.dart';
import '../../screens/barcode_scanner_screen.dart';
import '../../screens/business_setup_screen.dart';
import '../../screens/contact_form_screen.dart';
import '../../screens/custom_document_screen.dart';
import '../../screens/create_return_screen.dart';
import '../../screens/customer_detail_screen.dart';
import '../../screens/customers_screen.dart';
import '../../screens/document_detail_screen.dart';
import '../../screens/documents_screen.dart';
import '../../screens/edit_document_screen.dart';
import '../../screens/financial_settings_screen.dart';
import '../../screens/home_screen.dart';
import '../../screens/inventory_screen.dart';
import '../../screens/invoice_screen.dart';
import '../../screens/license_screen.dart';
import '../../screens/locked_feature_screen.dart';
import '../../screens/main_shell.dart';
import '../../screens/payment_methods_screen.dart';
import '../../screens/pdf_customize_screen.dart';
import '../../screens/product_form_screen.dart';
import '../../screens/products_screen.dart';
import '../../screens/purchase_screen.dart';
import '../../screens/quick_sale_screen.dart';
import '../../screens/quotation_screen.dart';
import '../../screens/reports/accounting_screen.dart';
import '../../screens/reports/aging_report_screen.dart';
import '../../screens/reports/customer_report_screen.dart';
import '../../screens/reports/daily_closing_report_screen.dart';
import '../../screens/reports/inventory_report_screen.dart';
import '../../screens/reports/low_stock_report_screen.dart';
import '../../screens/reports/payments_report_screen.dart';
import '../../screens/reports/product_report_screen.dart';
import '../../screens/reports/purchases_report_screen.dart';
import '../../screens/reports/sales_report_screen.dart';
import '../../screens/reports/supplier_report_screen.dart';
import '../../screens/reports/tax_discount_report_screen.dart';
import '../../screens/reports/vat_return_screen.dart';
import '../../screens/reports/cash_flow_screen.dart';
import '../../screens/reports/accountant_export_screen.dart';
import '../../screens/reports/expense_categories_report_screen.dart';
import '../../screens/cash_shift_screen.dart';
import '../../screens/installments_screen.dart';
import '../../screens/cheques_screen.dart';
import '../../screens/chart_of_accounts_screen.dart';
import '../../screens/bank_reconciliation_screen.dart';
import '../../screens/manual_journal_screen.dart';
import '../../screens/opening_balances_screen.dart';
import '../../screens/year_end_closing_screen.dart';
import '../../screens/fixed_assets_screen.dart';
import '../../screens/budgets_screen.dart';
import '../../screens/accounting_tools_screen.dart';
import '../../screens/price_history_screen.dart';
import '../../screens/business_alerts_screen.dart';
import '../../screens/reports/advanced_inventory_analytics_screen.dart';
import '../../screens/reports_screen.dart';
import '../../screens/settings_screen.dart';
import '../../screens/splash_screen.dart';
import '../../screens/tax_profiles_screen.dart';
import '../../screens/transparency_screen.dart';
import '../../screens/voucher_screen.dart';
import '../../screens/notifications_inbox_screen.dart';
import '../../screens/stock_movements_screen.dart';
import '../../screens/stocktake/stocktake_screen.dart';
import '../../screens/stocktake/stocktake_history_screen.dart';
import '../../screens/bulk_pricing_screen.dart';
import '../../screens/csv_import_export_screen.dart';
import '../../screens/audit_history_screen.dart';
import '../../screens/database_diagnostic_screen.dart';
import '../../screens/journal_diff_screen.dart';
import '../../screens/google_drive_backup_screen.dart';
import '../../screens/exchange_rates_screen.dart';
import '../../screens/period_closing_screen.dart';
import '../../screens/access/audit_trail_screen.dart';
import '../../screens/access/multi_user_wizard_screen.dart';
import '../../screens/access/pin_lock_screen.dart';
import '../../screens/access/recovery_screen.dart';
import '../../screens/access/roles_screen.dart';
import '../../screens/access/user_form_screen.dart';
import '../../screens/access/users_list_screen.dart';
import '../../models/app_user.dart';
import '../../screens/warehouses_screen.dart';
import '../../screens/batches_screen.dart';
import '../../screens/fifo_valuation_screen.dart';
import '../../screens/attachments_screen.dart';
import '../../screens/orders_screen.dart';
import '../../screens/insights_screen.dart';
import '../../screens/employees_screen.dart';
import '../../screens/sync/sync_screen.dart';
import '../../screens/sync/link_device_screen.dart';
import '../../screens/sync/join_group_screen.dart';
import '../../screens/sync/sync_diagnostics_screen.dart';
import '../../screens/sync/sync_qr_scan_screen.dart';

/// Access specification for a screen or route.
class ScreenPolicy {
  final bool isPublic;
  final bool isOwnerOnly;
  final String? requiredPermission;

  /// S2-R3: entry allowed when ANY of these is held (type-dependent screens
  /// that enforce the exact permission inside, e.g. sales vs purchase
  /// returns).
  final List<String>? anyOfPermissions;

  const ScreenPolicy.public()
    : isPublic = true,
      isOwnerOnly = false,
      requiredPermission = null,
      anyOfPermissions = null;

  const ScreenPolicy.ownerOnly()
    : isPublic = false,
      isOwnerOnly = true,
      requiredPermission = null,
      anyOfPermissions = null;

  const ScreenPolicy.require(String permission)
    : isPublic = false,
      isOwnerOnly = false,
      requiredPermission = permission,
      anyOfPermissions = null;

  const ScreenPolicy.requireAny(List<String> permissions)
    : isPublic = false,
      isOwnerOnly = false,
      requiredPermission = null,
      anyOfPermissions = permissions;
}

/// Authoritative manifest declaring security policies for every screen in the app.
///
/// Implements Deny-By-Default (H5): any screen not explicitly registered in [manifest]
/// is refused entry automatically.
abstract final class ScreenAccessPolicy {
  static final Map<Type, ScreenPolicy> manifest = {
    // 1. Shell & Public / Auth
    HomeScreen: const ScreenPolicy.public(),
    MainShell: const ScreenPolicy.public(),
    SplashScreen: const ScreenPolicy.public(),
    AboutScreen: const ScreenPolicy.public(),
    FeedbackScreen: const ScreenPolicy.public(),
    TransparencyScreen: const ScreenPolicy.public(),
    BarcodeScannerScreen: const ScreenPolicy.public(),
    NotificationsInboxScreen: const ScreenPolicy.public(),
    LockedFeatureScreen: const ScreenPolicy.public(),
    PinLockScreen: const ScreenPolicy.public(),
    RecoveryScreen: const ScreenPolicy.public(),
    ReportsScreen: const ScreenPolicy.public(),
    SettingsScreen: const ScreenPolicy.public(),

    // 2. OWNER_ONLY Screens (H1)
    MultiUserWizardScreen: const ScreenPolicy.ownerOnly(),
    LicenseScreen: const ScreenPolicy.ownerOnly(),
    ActivationScreen: const ScreenPolicy.ownerOnly(),
    DatabaseDiagnosticScreen: const ScreenPolicy.ownerOnly(),
    // Device sync: linking and unlinking devices is the owner's decision.
    SyncScreen: const ScreenPolicy.ownerOnly(),
    LinkDeviceScreen: const ScreenPolicy.ownerOnly(),
    JoinGroupScreen: const ScreenPolicy.ownerOnly(),
    SyncConflictsScreen: const ScreenPolicy.ownerOnly(),
    SyncDiagnosticsScreen: const ScreenPolicy.ownerOnly(),
    SyncQrScanScreen: const ScreenPolicy.ownerOnly(),
    JournalDiffScreen: const ScreenPolicy.ownerOnly(),
    GoogleDriveBackupScreen: const ScreenPolicy.ownerOnly(),

    // 3. Admin & Audit
    UsersListScreen: const ScreenPolicy.require(PermissionRegistry.usersManage),
    UserFormScreen: const ScreenPolicy.require(PermissionRegistry.usersManage),
    RolesScreen: const ScreenPolicy.require(PermissionRegistry.rolesManage),
    AuditTrailScreen: const ScreenPolicy.require(PermissionRegistry.auditView),
    AuditHistoryScreen: const ScreenPolicy.require(
      PermissionRegistry.auditView,
    ),

    // 4. Settings & Setup
    BusinessSetupScreen: const ScreenPolicy.require(
      PermissionRegistry.settingsManage,
    ),
    FinancialSettingsScreen: const ScreenPolicy.require(
      PermissionRegistry.settingsManage,
    ),
    ExchangeRatesScreen: const ScreenPolicy.require(
      PermissionRegistry.pricingRates,
    ),
    PaymentMethodsScreen: const ScreenPolicy.require(
      PermissionRegistry.paymentMethodsManage,
    ),
    TaxProfilesScreen: const ScreenPolicy.require(
      PermissionRegistry.taxProfilesManage,
    ),
    PdfCustomizeScreen: const ScreenPolicy.require(
      PermissionRegistry.settingsManage,
    ),
    PeriodClosingScreen: const ScreenPolicy.require(
      PermissionRegistry.accountingPeriodLock,
    ),

    // 5. Products & Inventory
    ProductsScreen: const ScreenPolicy.require(PermissionRegistry.productsView),
    ProductFormScreen: const ScreenPolicy.require(
      PermissionRegistry.productsManage,
    ),
    BulkPricingScreen: const ScreenPolicy.require(
      PermissionRegistry.pricingManage,
    ),
    InventoryScreen: const ScreenPolicy.require(
      PermissionRegistry.productsView,
    ),
    StockMovementsScreen: const ScreenPolicy.require(
      PermissionRegistry.productsView,
    ),
    // S4-07: per document type permission checked in AttachmentService
    AttachmentsScreen: const ScreenPolicy.public(),
    // S4-08: create/convert gated per kind in OrderDocumentService
    OrdersScreen: const ScreenPolicy.public(),
    InsightsScreen: const ScreenPolicy.require(
      PermissionRegistry.productsView,
    ), // S4-13
    EmployeesScreen: const ScreenPolicy.require(
      PermissionRegistry.employeesManage,
    ), // S4-09
    FifoValuationScreen: const ScreenPolicy.require(
      PermissionRegistry.stockViewCost,
    ), // S4-05
    BatchesScreen: const ScreenPolicy.require(
      PermissionRegistry.productsView,
    ), // S4-04 (adding: stock.adjust in the service)
    // S4-03 (managing/transfers: warehouses.manage in the service)
    WarehousesScreen: const ScreenPolicy.require(
      PermissionRegistry.productsView,
    ),
    StocktakeScreen: const ScreenPolicy.require(
      PermissionRegistry.stocktakeManage,
    ),
    StocktakeHistoryScreen: const ScreenPolicy.require(
      PermissionRegistry.stocktakeManage,
    ),
    CsvImportExportScreen: const ScreenPolicy.require(
      PermissionRegistry.dataImportCsv,
    ),

    // 6. Contacts
    CustomersScreen: const ScreenPolicy.require(
      PermissionRegistry.contactsView,
    ),
    CustomerDetailScreen: const ScreenPolicy.require(
      PermissionRegistry.contactsView,
    ),
    ContactFormScreen: const ScreenPolicy.require(
      PermissionRegistry.contactsManage,
    ),

    // 7. Documents & Transactions
    DocumentsScreen: const ScreenPolicy.require(PermissionRegistry.salesView),
    DocumentDetailScreen: const ScreenPolicy.require(
      PermissionRegistry.salesView,
    ),
    // S2-03/S2-R3: either return permission enters; the screen requires
    // the original's type permission + its view permission, the service
    // the return permission.
    CreateReturnScreen: const ScreenPolicy.requireAny([
      PermissionRegistry.salesReturn,
      PermissionRegistry.purchasesReturn,
    ]),
    InvoiceScreen: const ScreenPolicy.require(PermissionRegistry.salesCreate),
    QuickSaleScreen: const ScreenPolicy.require(PermissionRegistry.salesCreate),
    QuotationScreen: const ScreenPolicy.require(PermissionRegistry.salesCreate),
    EditDocumentScreen: const ScreenPolicy.require(
      PermissionRegistry.salesEdit,
    ),
    PurchaseScreen: const ScreenPolicy.require(
      PermissionRegistry.purchasesCreate,
    ),
    CustomDocumentScreen: const ScreenPolicy.require(
      PermissionRegistry.salesCreate,
    ),
    VoucherScreen: const ScreenPolicy.require(
      PermissionRegistry.vouchersCreate,
    ),

    // 8. Financial & Analytical Reports
    AccountingScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewFinancials,
    ),
    AccountLedgerScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewFinancials,
    ),
    SalesReportScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewSales,
    ),
    DailyClosingReportScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewSales,
    ),
    PurchasesReportScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewPurchases,
    ),
    InventoryReportScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewInventoryCost,
    ),
    LowStockReportScreen: const ScreenPolicy.require(
      PermissionRegistry.productsView,
    ),
    PaymentsReportScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewFinancials,
    ),
    CustomerReportScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewReceivables,
    ),
    SupplierReportScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewReceivables,
    ),
    AgingReportScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewReceivables,
    ),
    ProductReportScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewSales,
    ),
    TaxDiscountReportScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewFinancials,
    ),
    VatReturnScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewFinancials,
    ), // S3-10
    CashFlowScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewFinancials,
    ), // S3-11
    AccountantExportScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewFinancials,
    ), // S3-14 (+ data.export_csv in the service)
    ExpenseCategoriesReportScreen: const ScreenPolicy.require(
      PermissionRegistry.expensesView,
    ),
    // S2-10: content is filtered per alert permission.
    BusinessAlertsScreen: const ScreenPolicy.public(),
    ChequesScreen: const ScreenPolicy.require(PermissionRegistry.chequesManage),
    ChartOfAccountsScreen: const ScreenPolicy.require(
      PermissionRegistry.accountsManage,
    ), // S3-02
    BankReconciliationScreen: const ScreenPolicy.require(
      PermissionRegistry.accountsReconcile,
    ), // S3-04
    ReconciliationSessionScreen: const ScreenPolicy.require(
      PermissionRegistry.accountsReconcile,
    ),
    ManualJournalScreen: const ScreenPolicy.require(
      PermissionRegistry.journalManual,
    ), // S3-06
    ManualEntryFormScreen: const ScreenPolicy.require(
      PermissionRegistry.journalManual,
    ),
    OpeningBalancesScreen: const ScreenPolicy.require(
      PermissionRegistry.accountsOpeningBalances,
    ), // S3-08
    YearEndClosingScreen: const ScreenPolicy.require(
      PermissionRegistry.accountingYearEnd,
    ), // S3-09
    FixedAssetsScreen: const ScreenPolicy.require(
      PermissionRegistry.assetsManage,
    ), // S3-12
    BudgetsScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewFinancials,
    ), // S3-13 (editing: budgets.manage in the service)
    // S3-15: hub; each entry is filtered by its own permission.
    AccountingToolsScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewFinancials,
    ),
    PriceHistoryScreen: const ScreenPolicy.require(
      PermissionRegistry.productsView,
    ),
    InstallmentsScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewReceivables,
    ),
    CashShiftScreen: const ScreenPolicy.requireAny([
      PermissionRegistry.shiftsOpen,
      PermissionRegistry.shiftsClose,
      PermissionRegistry.shiftsViewAll,
    ]),
    AdvancedInventoryAnalyticsScreen: const ScreenPolicy.require(
      PermissionRegistry.reportsViewInventoryCost,
    ),
  };

  /// Evaluates whether the current actor is permitted to enter [screenType].
  static PolicyResult evaluate(
    Type screenType, {
    AppUser? actor,
    Set<String>? permissions,
  }) {
    // 1. Single-user mode: full access to all screens
    if (!SessionManager.instance.isMultiUserEnabled) {
      return const PolicyResult.allow();
    }

    // 2. Deny by default if screen has no declared policy
    final policy = manifest[screenType];
    if (policy == null) {
      return PolicyResult.deny(
        AccessErrorCode.undeclaredScreen,
        'Access denied: Undeclared screen security policy for $screenType',
      );
    }

    // 3. Public screens allowed for anyone
    if (policy.isPublic) {
      return const PolicyResult.allow();
    }

    final effectiveActor = actor ?? SessionManager.instance.currentUser;
    // 4. Unauthenticated or locked session cannot access protected screens
    if (effectiveActor == null) {
      return const PolicyResult.deny(
        AccessErrorCode.unauthenticated,
        'Authentication required to access this screen',
      );
    }
    if (SessionManager.instance.isLocked) {
      return const PolicyResult.deny(
        AccessErrorCode.sessionLocked,
        'Session is locked',
      );
    }

    // 5. System Owner has unconditional access to all declared screens
    if (effectiveActor.isOwner) {
      return const PolicyResult.allow();
    }

    // 6. OWNER_ONLY screens blocked for delegates
    if (policy.isOwnerOnly) {
      return const PolicyResult.deny(
        AccessErrorCode.ownerOnly,
        'This screen is strictly restricted to the system Owner',
      );
    }

    // 7. Check required permission
    final effectivePerms =
        permissions ?? SessionManager.instance.cachedPermissions;
    if (policy.requiredPermission != null) {
      if (!effectivePerms.contains(policy.requiredPermission)) {
        return PolicyResult.deny(
          AccessErrorCode.missingPermission,
          'Missing required permission: ${policy.requiredPermission}',
          permissionKey: policy.requiredPermission,
        );
      }
    }

    final anyOf = policy.anyOfPermissions;
    if (anyOf != null && !anyOf.any(effectivePerms.contains)) {
      return PolicyResult.deny(
        AccessErrorCode.missingPermission,
        'Missing one of the required permissions: ${anyOf.join(', ')}',
        permissionKey: anyOf.first,
      );
    }

    return const PolicyResult.allow();
  }

  /// Convenience boolean check for [evaluate].
  static bool canAccess(Type screenType) => evaluate(screenType).isAllowed;
}
