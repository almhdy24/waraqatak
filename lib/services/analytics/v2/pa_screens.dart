
import '../../../screens/about_screen.dart';
import '../../../screens/feedback_screen.dart';
import '../../../screens/activation_screen.dart';
import '../../../screens/barcode_scanner_screen.dart';
import '../../../screens/business_setup_screen.dart';
import '../../../screens/contact_form_screen.dart';
import '../../../screens/custom_document_screen.dart';
import '../../../screens/create_return_screen.dart';
import '../../../screens/customer_detail_screen.dart';
import '../../../screens/customers_screen.dart';
import '../../../screens/document_detail_screen.dart';
import '../../../screens/documents_screen.dart';
import '../../../screens/edit_document_screen.dart';
import '../../../screens/financial_settings_screen.dart';
import '../../../screens/home_screen.dart';
import '../../../screens/inventory_screen.dart';
import '../../../screens/invoice_screen.dart';
import '../../../screens/license_screen.dart';
import '../../../screens/locked_feature_screen.dart';
import '../../../screens/main_shell.dart';
import '../../../screens/payment_methods_screen.dart';
import '../../../screens/pdf_customize_screen.dart';
import '../../../screens/product_form_screen.dart';
import '../../../screens/products_screen.dart';
import '../../../screens/purchase_screen.dart';
import '../../../screens/quick_sale_screen.dart';
import '../../../screens/quotation_screen.dart';
import '../../../screens/reports/accounting_screen.dart';
import '../../../screens/reports/aging_report_screen.dart';
import '../../../screens/reports/customer_report_screen.dart';
import '../../../screens/reports/daily_closing_report_screen.dart';
import '../../../screens/reports/inventory_report_screen.dart';
import '../../../screens/reports/low_stock_report_screen.dart';
import '../../../screens/reports/payments_report_screen.dart';
import '../../../screens/reports/product_report_screen.dart';
import '../../../screens/reports/purchases_report_screen.dart';
import '../../../screens/reports/sales_report_screen.dart';
import '../../../screens/reports/supplier_report_screen.dart';
import '../../../screens/reports/tax_discount_report_screen.dart';
import '../../../screens/reports/vat_return_screen.dart';
import '../../../screens/reports/cash_flow_screen.dart';
import '../../../screens/reports/accountant_export_screen.dart';
import '../../../screens/reports/expense_categories_report_screen.dart';
import '../../../screens/cash_shift_screen.dart';
import '../../../screens/installments_screen.dart';
import '../../../screens/cheques_screen.dart';
import '../../../screens/chart_of_accounts_screen.dart';
import '../../../screens/bank_reconciliation_screen.dart';
import '../../../screens/manual_journal_screen.dart';
import '../../../screens/opening_balances_screen.dart';
import '../../../screens/year_end_closing_screen.dart';
import '../../../screens/fixed_assets_screen.dart';
import '../../../screens/budgets_screen.dart';
import '../../../screens/accounting_tools_screen.dart';
import '../../../screens/price_history_screen.dart';
import '../../../screens/business_alerts_screen.dart';
import '../../../screens/reports/advanced_inventory_analytics_screen.dart';
import '../../../screens/reports_screen.dart';
import '../../../screens/settings_screen.dart';
import '../../../screens/splash_screen.dart';
import '../../../screens/tax_profiles_screen.dart';
import '../../../screens/transparency_screen.dart';
import '../../../screens/voucher_screen.dart';
import '../../../screens/notifications_inbox_screen.dart';
import '../../../screens/stock_movements_screen.dart';
import '../../../screens/stocktake/stocktake_screen.dart';
import '../../../screens/stocktake/stocktake_history_screen.dart';
import '../../../screens/bulk_pricing_screen.dart';
import '../../../screens/csv_import_export_screen.dart';
import '../../../screens/audit_history_screen.dart';
import '../../../screens/database_diagnostic_screen.dart';
import '../../../screens/journal_diff_screen.dart';
import '../../../screens/google_drive_backup_screen.dart';
import '../../../screens/exchange_rates_screen.dart';
import '../../../screens/period_closing_screen.dart';
import '../../../screens/access/audit_trail_screen.dart';
import '../../../screens/access/multi_user_wizard_screen.dart';
import '../../../screens/access/pin_lock_screen.dart';
import '../../../screens/access/recovery_screen.dart';
import '../../../screens/access/roles_screen.dart';
import '../../../screens/access/user_form_screen.dart';
import '../../../screens/access/users_list_screen.dart';
import '../../../screens/warehouses_screen.dart';
import '../../../screens/batches_screen.dart';
import '../../../screens/fifo_valuation_screen.dart';
import '../../../screens/attachments_screen.dart';
import '../../../screens/orders_screen.dart';
import '../../../screens/insights_screen.dart';
import '../../../screens/employees_screen.dart';
import '../../../screens/sync/sync_screen.dart';
import '../../../screens/sync/link_device_screen.dart';
import '../../../screens/sync/join_group_screen.dart';
import '../../../screens/sync/sync_diagnostics_screen.dart';
import '../../../screens/sync/sync_qr_scan_screen.dart';

/// One analytics name per screen.
///
/// [id] is the stable local name (snake case, unique). [wire] is the coarse
/// area the screen belongs to. Only the five shell tabs are reported (as
/// `screen_<key>` names, see `UsageEvents`); the rest of the registry keeps the
/// screen inventory complete so the guard test notices a screen without a name.
class PaScreen {
  final String id;
  final String? wire;
  const PaScreen(this.id, {this.wire});
}

/// Registry of every screen in [ScreenAccessPolicy.manifest]. The guard test
/// `test/guards/analytics_screen_registry_guard_test.dart` fails when a
/// screen class exists without an entry here.
abstract final class PaScreens {
  static final Map<Type, PaScreen> registry = {
    HomeScreen: PaScreen('home', wire: 'home'),
    MainShell: PaScreen('main_shell'),
    SplashScreen: PaScreen('splash'),
    AboutScreen: PaScreen('about'),
    FeedbackScreen: PaScreen('feedback'),
    TransparencyScreen: PaScreen('transparency'),
    BarcodeScannerScreen: PaScreen(
      'barcode_scanner',
    ),
    NotificationsInboxScreen: PaScreen('notifications_inbox'),
    LockedFeatureScreen: PaScreen('locked_feature'),
    PinLockScreen: PaScreen('pin_lock'),
    RecoveryScreen: PaScreen('recovery'),
    ReportsScreen: PaScreen('reports', wire: 'reports'),
    SettingsScreen: PaScreen('settings', wire: 'settings'),
    MultiUserWizardScreen: PaScreen('multi_user_wizard'),
    LicenseScreen: PaScreen('license', wire: 'trial'),
    ActivationScreen: PaScreen(
      'activation',
      wire: 'activation',
    ),
    DatabaseDiagnosticScreen: PaScreen('database_diagnostic'),
    SyncScreen: PaScreen('sync'),
    LinkDeviceScreen: PaScreen('sync_link_device'),
    JoinGroupScreen: PaScreen('sync_join'),
    SyncConflictsScreen: PaScreen('sync_conflicts'),
    SyncDiagnosticsScreen: PaScreen('sync_diagnostics'),
    SyncQrScanScreen: PaScreen('sync_qr_scan'),
    JournalDiffScreen: PaScreen('journal_diff'),
    GoogleDriveBackupScreen: PaScreen('google_drive_backup'),
    UsersListScreen: PaScreen('users_list'),
    UserFormScreen: PaScreen('user_form'),
    RolesScreen: PaScreen('roles'),
    AuditTrailScreen: PaScreen('audit_trail'),
    AuditHistoryScreen: PaScreen('audit_history'),
    BusinessSetupScreen: PaScreen(
      'business_setup',
      wire: 'onboarding',
    ),
    FinancialSettingsScreen: PaScreen('financial_settings', wire: 'settings'),
    ExchangeRatesScreen: PaScreen('exchange_rates', wire: 'settings'),
    PaymentMethodsScreen: PaScreen('payment_methods', wire: 'settings'),
    TaxProfilesScreen: PaScreen('tax_profiles', wire: 'settings'),
    PdfCustomizeScreen: PaScreen('pdf_customize', wire: 'settings'),
    PeriodClosingScreen: PaScreen('period_closing'),
    ProductsScreen: PaScreen('products', wire: 'items'),
    ProductFormScreen: PaScreen(
      'product_form',
      wire: 'item_editor',
    ),
    BulkPricingScreen: PaScreen('bulk_pricing'),
    InventoryScreen: PaScreen('inventory', wire: 'items'),
    StockMovementsScreen: PaScreen('stock_movements'),
    AttachmentsScreen: PaScreen('attachments'),
    OrdersScreen: PaScreen('orders'),
    InsightsScreen: PaScreen('insights'),
    EmployeesScreen: PaScreen('employees'),
    FifoValuationScreen: PaScreen('fifo_valuation'),
    BatchesScreen: PaScreen('batches'),
    WarehousesScreen: PaScreen('warehouses'),
    StocktakeScreen: PaScreen('stocktake'),
    StocktakeHistoryScreen: PaScreen('stocktake_history'),
    CsvImportExportScreen: PaScreen(
      'csv_import_export',
    ),
    CustomersScreen: PaScreen('customers', wire: 'customers'),
    CustomerDetailScreen: PaScreen('customer_detail', wire: 'customers'),
    ContactFormScreen: PaScreen(
      'contact_form',
      wire: 'customer_editor',
    ),
    DocumentsScreen: PaScreen('documents', wire: 'documents'),
    DocumentDetailScreen: PaScreen('document_detail', wire: 'documents'),
    CreateReturnScreen: PaScreen('create_return', wire: 'document_editor'),
    InvoiceScreen: PaScreen(
      'invoice',
      wire: 'invoice_editor',
    ),
    QuickSaleScreen: PaScreen(
      'quick_sale',
      wire: 'invoice_editor',
    ),
    QuotationScreen: PaScreen(
      'quotation',
      wire: 'document_editor',
    ),
    EditDocumentScreen: PaScreen('edit_document', wire: 'document_editor'),
    PurchaseScreen: PaScreen(
      'purchase',
      wire: 'document_editor',
    ),
    CustomDocumentScreen: PaScreen(
      'custom_document',
      wire: 'document_editor',
    ),
    VoucherScreen: PaScreen(
      'voucher',
      wire: 'payment_editor',
    ),
    AccountingScreen: PaScreen('accounting', wire: 'reports'),
    AccountLedgerScreen: PaScreen('account_ledger', wire: 'reports'),
    SalesReportScreen: PaScreen('sales_report', wire: 'reports'),
    DailyClosingReportScreen: PaScreen('daily_closing_report', wire: 'reports'),
    PurchasesReportScreen: PaScreen('purchases_report', wire: 'reports'),
    InventoryReportScreen: PaScreen('inventory_report', wire: 'reports'),
    LowStockReportScreen: PaScreen('low_stock_report', wire: 'reports'),
    PaymentsReportScreen: PaScreen('payments_report', wire: 'reports'),
    CustomerReportScreen: PaScreen('customer_report', wire: 'reports'),
    SupplierReportScreen: PaScreen('supplier_report', wire: 'reports'),
    AgingReportScreen: PaScreen('aging_report', wire: 'reports'),
    ProductReportScreen: PaScreen('product_report', wire: 'reports'),
    TaxDiscountReportScreen: PaScreen('tax_discount_report', wire: 'reports'),
    VatReturnScreen: PaScreen('vat_return', wire: 'reports'),
    CashFlowScreen: PaScreen('cash_flow', wire: 'reports'),
    AccountantExportScreen: PaScreen('accountant_export'),
    ExpenseCategoriesReportScreen: PaScreen(
      'expense_categories_report',
      wire: 'reports',
    ),
    BusinessAlertsScreen: PaScreen('business_alerts'),
    ChequesScreen: PaScreen('cheques'),
    ChartOfAccountsScreen: PaScreen('chart_of_accounts'),
    BankReconciliationScreen: PaScreen('bank_reconciliation'),
    ReconciliationSessionScreen: PaScreen('reconciliation_session'),
    ManualJournalScreen: PaScreen('manual_journal'),
    ManualEntryFormScreen: PaScreen('manual_entry_form'),
    OpeningBalancesScreen: PaScreen('opening_balances'),
    YearEndClosingScreen: PaScreen('year_end_closing'),
    FixedAssetsScreen: PaScreen('fixed_assets'),
    BudgetsScreen: PaScreen('budgets'),
    AccountingToolsScreen: PaScreen('accounting_tools'),
    PriceHistoryScreen: PaScreen('price_history'),
    InstallmentsScreen: PaScreen('installments'),
    CashShiftScreen: PaScreen('cash_shift'),
    AdvancedInventoryAnalyticsScreen: PaScreen(
      'advanced_inventory_analytics',
      wire: 'reports',
    ),
  };

  /// Tabs of [MainShell], in index order.
  static const List<Type> shellTabs = [
    HomeScreen,
    DocumentsScreen,
    CustomersScreen,
    ProductsScreen,
    SettingsScreen,
  ];
}
