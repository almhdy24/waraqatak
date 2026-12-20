# Changelog

All notable changes to the Waraqatak (ورقتك) project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.6.2] - 2026-12-20

- The app now runs on the new Elmahdi Cloud platform (SDK 2.3.0) and the new console.
- Activation messages are clearer: what happened, what you can do, and support from the About page.
- Support replies to feedback appear inside the app, in the Announcements and notifications screen.
- The Announcements and notifications screen has no category badges.
- Usage statistics are an optional setting, off by default, sent through the new SDK as fixed event names only.
- Licenses already active on the device are unchanged.

## [1.6.1] - 2026-12-16

- Get started with clearer setup steps and an optional offline tour.
- Exchange rates keep their decimal values when reopened for editing.
- Leaving setup without saving preserves the original business logo.
- Daily closing omits the cash comparison when outflows are unavailable.
- Large amounts fit better on small screens, and product searches avoid duplicate requests.

## [1.6.0] - 2026-12-14

- **Wording:** clearer Arabic wording across the app.
- **Home screen:** redesigned, with a new-invoice button, quick tiles and an alerts badge.
- **Less typing:** default/last payment method, customer picker with recents and inline add, receive payment from the customer page, half-amount chip, remembered filters, date on invoices.
- **Tablets:** master-detail layouts from 840 dp, side-by-side reconciliation, two-pane POS.
- **Accounting clarity:** one-line accounting effect on documents; safer cancel and year-end confirmations.
- **Share:** always produces a PDF.
- **Privacy:** anonymous usage statistics are optional and off until the user agrees.
- **Fixes:** amounts no longer cut off on cards; cart sheet scrolls on phones.

## [1.5.0] - 2026-12-12

Database schema v38 → v66 (steps v39–v66, each additive and idempotent). New options that change behaviour are **off by default**: warehouses, FIFO valuation view, blocking at the credit limit (default warns), required cash shift for quick sales, stocktake approval, returns netted in reports.

### Stage 4 review fixes (S4-R)
- **Attachments:** a stored file path that does not lie inside the document's attachments folder (for example a row from a restored backup) is never deleted or shared.
- **Contacts import:** CSV files saved by Arabic Excel (Windows-1256) are read correctly, and cells exported by the app with a protective `'` prefix are read back as written.
- **Orders:** the orders list shows only the order types the user may view (sales or purchases).
- **Wording:** account-code range message reads "1000–1999 …" instead of "1xxx".

### Stage 4 — scale
- **Faster documents list (S4-01):** the documents screen loads 50 at a time and searches/filters in the database, so large histories open quickly.
- **Code structure (S4-02):** large source files split (no visible change).
- **Warehouses & branches (S4-03):** add warehouses, see stock per warehouse and transfer stock between them (Inventory > warehouses). Off by default; when on, sales check stock in their warehouse. Existing stock stays in the main warehouse; totals and accounts are unchanged.
- **Batches & expiry (S4-04):** label received stock with batch numbers and expiry dates and see what expires soon (Inventory menu).
- **FIFO valuation (S4-05):** optional view comparing first-in-first-out stock value with the book (average) value; the books are not changed.
- **Variants and bundles (S4-06, groundwork):** variant and bundle definitions are stored by the app; there is no screen for them yet and selling a bundle does not yet deduct its components.
- **Attachments (S4-07):** attach photos or files to any document (document menu > Attachments).
- **Orders (S4-08):** sales orders, delivery notes, purchase orders and goods receipts (Documents > orders); they change nothing until converted into a draft invoice or purchase.
- **Employees (S4-09):** keep a list of employees and record salaries, advances and commissions as expense vouchers (Accounting tools).
- **Import contacts (S4-12):** import customers and suppliers from a CSV file; duplicates are skipped.
- **Labels, getting started and forecast (S4-13):** print barcode labels, see a getting-started checklist and how many days of stock are left (Inventory menu).
- **Year-end closing (S3-R3):** closing a year now always locks the books through the year end.

### Stage 3 — accounting
- **Accounting tools (S3-15):** one screen groups all accounting tools (setup, daily work, period end, reports), opened from Settings or the accounting screen; you only see what you are allowed to use.
- **Accountant export pack (S3-14):** share a set of CSV files for a period (chart of accounts, journal, trial balance, income statement, balance sheet, customer/supplier balances, VAT return) for your accountant.
- **Budgets (S3-13, schema v60 additive):** set a yearly budget per income or expense account and compare it with actual figures month by month (favourable/unfavourable, profit line, CSV). New permission.
- **Fixed assets (S3-12, schema v59 additive):** register equipment, furniture or vehicles with cost, salvage value and useful life; post monthly straight-line depreciation; sell or scrap with automatic gain/loss; void a registration made by mistake. New permission.
- **Review fixes (S3-R2):** reversing a manual entry after a journal rebuild no longer fails; custom income/expense accounts now appear in the income statement; your own accounts numbered 3200/3300/3400 are no longer taken over by new system accounts; cancelling owner drawings/contributions or opening balances needs the matching permission; clearer messages; daily closing shows owner drawings and contributions; bank reconciliation shows payments changed or cancelled after an earlier reconciliation.
- **Statement of cash flows (S3-11):** new report of cash and bank money in and out by activity (customers, suppliers, expenses, taxes, investing, owner/financing, opening balances), checked against opening and closing cash; share as CSV or PDF.
- **VAT return (S3-10):** new report with output tax, input tax, VAT on returns, other adjustments and net VAT payable for a period, read from the books; share as CSV or PDF.
- **Year-end closing (S3-09, schema v58 additive):** close a financial year into the new Retained earnings account (3400) with a preview first; the closed year's income statement is unchanged, the next year starts from zero; optional period lock; only the latest closing can be reversed. New permission.
- **Opening balances wizard (S3-08, schema v57 additive):** enter what each customer owes, what you owe each supplier and your cash/bank/wallet balances on a start date; posted once against opening equity (audited, closed periods respected). Customer/supplier balances appear in balances, statements, aging and can be paid as usual, but not in sales/purchase/VAT totals. New permission.
- **Review fixes (S3-R1):** changing only the payment method of a paid invoice/purchase now moves its payment too (reports and journal stayed out of step before); accounts used in a payment method's history can no longer be deleted; deleting an unused payment method clears its account mapping; drafts post to the account mapped when they are issued; an unknown mapped account no longer breaks reports.
- **Bank / wallet reconciliation (S3-04, schema v54 additive):** reconcile each cash, bank or wallet account against its statement: type or import (CSV) statement lines, tick the matching book transactions (payment references shown), see cleared balance, difference and book-vs-statement difference, finalize (audited) and reopen the latest one. The books are never changed. New audited permission.
- **General ledger drill-down (S3-05):** tap an account in the trial balance or chart to open its ledger with its own date range, opening and running balance, a customer/supplier filter, a button to open the source document, and CSV/PDF export.
- **Manual journal entries (S3-06, schema v55 additive):** owners and accountants can post balanced manual entries (two or more lines, memo required, any active account except customer/supplier/inventory/deposit control accounts); entries cannot be edited or deleted, only reversed on their original date; closed periods are respected; every action audited. Reports and journal stay identical.
- **Owner drawings and capital contributions (S3-07, schema v56 additive):** new equity accounts 3200/3300; an expense voucher can be marked as an owner drawing and a receipt as a capital contribution, so they no longer count as expenses or other income; the balance sheet shows the period's equity movements. New permission (owner/accountant).
- **Chart of accounts from the database (S3-01, schema v50 additive):** the chart of accounts is now read from the accounts table (parent and active flag added; system accounts re-seeded and locked). Figures unchanged.
- **Manage the chart of accounts (S3-02, schema v51):** add your own accounts (4-digit code in the range of their type), rename, deactivate, or delete them while unused; system accounts are read-only. New audited permission, given once to roles that can close accounting periods.
- **Review fixes (S2-R6, schema v53 additive):** cash shift totals no longer depend on the phone/database clock agreeing; edited payment amounts count in the current shift; cheques can only be linked to open base-currency documents and show clear errors; an invoice with an active installment plan cannot change its total until the plan is cancelled; the VAT report lists credit/debit notes when returns are netted; automatic average-cost changes no longer fill the price history.
- **Account per payment method (S3-03, schema v52 additive):** each payment method (cash, Bankak, Fawry, bank...) can post to its own cash/bank account, chosen in Payment Methods settings. A change applies only to documents recorded afterwards; older entries and closed periods stay as they are. Restoring a backup right after recording no longer drops the record time of the latest documents.

### Stage 2 — returns
- **Returns foundation (S2-01, schema v39 additive):** new `sales_return` / `purchase_return` documents (SRT-/PRT- numbers) linked to the original invoice/purchase and line; returned quantity capped per line, unit snapshots kept, period lock honoured, stock back in/out at the original cost via `StockLedger`; new `sales.return` / `purchases.return` permissions; audit-logged. UI (S2-03) to follow.
- **Returns review fixes (S2-R1):** return amounts allocated cumulatively in minor units (never negative, sum exactly to the original, header identity kept); cost rules aligned with purchases; deterministic original-cost lookup; purchase returns remove exactly the purchased units; return errors shown localized.
- **Returns review fixes (S2-R2):** return credits no longer counted as cash received/paid in payment, cash-flow and daily-closing reports; refunds counted as money out/in; inventory account no longer goes negative when returned purchase units leave at the current average; refunds need the payments permission.
- **Returns UI (S2-03):** "Return goods" action on issued invoices/purchases (choose lines and quantities, refund method, reason, total preview), linked returns shown on both documents, returns filter in the documents list, returns print as Credit/Debit Notes.
- **Returns UI review (S2-R3):** refund method defaults to cash (not the original's method), refund field shown only when money is refunded and needs the payments permission (also to cancel a refunded return), preview matches the saved amounts and shows credit vs refund, "return all" exact, purchase-only users can open purchase returns, clear message when a return cannot be cancelled after the item's average cost fell, customer statements label return credits as sales returns.
- **Credit limits (S2-04, schema v40 additive):** optional customer credit limit (new permission to set it, audited); issuing/editing credit invoices above the limit warns (default, audited) or is blocked when enabled in Financial Settings, with an audited override permission. Returns reduce the open balance; journal and stock unaffected.
- **Expense categories (S2-05, schema v41 additive):** seeded Arabic/English categories plus user categories (new permission, audited), category picker on expense vouchers without a supplier, "Expenses by category" report. Journal posting unchanged (6100).
- **Customer deposits applied to invoices (S2-06, schema v42 additive):** an unapplied customer deposit (advance receipt, account 2130) can be applied to an issued invoice from the invoice screen or right after saving it (new permission, audited, period lock honoured); it reduces the invoice balance without counting as cash (Dr 2130 / Cr 1130 journal entry). Applications can be cancelled (append-only reversal); cancelling the invoice returns them automatically; a deposit receipt already applied cannot be cancelled until the application is. Credit-limit checks now subtract unapplied deposits.
- **Supplier statements (S2-07):** suppliers get the same account statement as customers (purchases, upfront payments, supplier payments, purchase-return credits labelled as purchase returns, opening and running balance, PDF preview/share in Arabic and English), from the supplier screen and directly from the Suppliers report. The statement screen now reads payment allocations, so applied customer deposits are no longer counted twice and return credits are labelled correctly there too.
- **Cash shifts (S2-08, schema v43 additive):** each user can open one cash shift with an opening float and close it with the counted cash; the app computes the expected cash from the user's cash receipts and payments during the shift (sales, collections, expenses, supplier payments, refunds; return credits and deposit applications excluded) and records the difference (reporting only, no journal entry). New permissions to open, close and view/close all shifts (audited); shifts listed in the daily closing report; optional Financial Settings switch (default off) requiring an open shift for quick sales, which are then linked to it.
- **Stocktake approval (S2-09, schema v44 additive):** optional maker/checker for stock counts (Financial Settings, default off = unchanged): the counter submits the count (counts locked), a user with the finalize permission approves it (stock adjusted through the usual stock ledger path) or sends it back for recount; in multi-user mode the approver must be another user unless self-approval is enabled. All steps audit-logged. Counts can no longer be edited after a session is submitted or completed.
- **Business alerts (S2-10):** the home screen shows a local alerts card (computed on the device, no internet) and an Alerts screen with counts for overdue unpaid invoices (default 30 days, adjustable), low-stock products, customers over their credit limit, cash shifts left open since an earlier day and an unclosed previous month; each alert is visible only to users allowed to see its data, opens the matching report/screen, and can be switched off in the alert settings (audited). No phone notifications (no notification component in the app).
- **Deposit review fixes (S2-R4, schema v45 additive):** a customer deposit can only be applied on or after the date it was received; an invoice's date cannot be moved after a deposit applied to it; receipts can no longer be linked to draft invoices (this used to make reports and the journal disagree once the draft was issued); the apply-deposit window only offers base-currency invoices and its suggested amount never exceeds the balance for 3-decimal currencies. Existing custom roles receive the new Stage 2 permissions matching what they already had (once).
- **Review fixes (S2-R5, schema v49 additive):** cash shifts count money by when it was recorded (back-dated vouchers no longer missed); restoring a backup clears open shifts; whoever counted stock cannot approve the count; Stage 2 permissions granted to existing roles more narrowly; faster alerts.
- **Returns in reports (S2-15):** optional Financial Settings switch (off by default) to show sales, purchases and VAT totals net of credit/debit notes on the dashboard and reports.
- **Post-dated cheques (S2-14, schema v48 additive):** register received and issued cheques (number, bank, amount, due date, optional linked invoice/purchase); clearing one on or after its due date records the payment through the bank as usual; bounced or cancelled cheques change nothing. Due cheques appear in the alerts. New audited permission.
- **Price history (S2-13, schema v47 additive):** every change of a product's sale, wholesale or purchase price and its average cost is recorded automatically (with who/why when known: product edit, bulk update with an optional reason, undo, exchange-rate update) and shown from the product screen. History cannot be edited.
- **Installments (S2-12, schema v46 additive):** the remaining balance of an issued credit invoice can be split into monthly or weekly installments (equal amounts, the last absorbs rounding) from the invoice screen; payments recorded as usual settle the oldest installment first. Overdue installments appear in the alerts and on a new Installments screen. New permission to create/cancel plans (audited); existing roles that can apply deposits receive it once.
- **Thermal receipts (S2-11):** "Thermal receipt (ESC/POS)" on the document screen produces a ready-to-print ESC/POS file for 58 mm or 80 mm printers (Arabic printed as an image of the usual thermal receipt, English as printer text) and shares it, e.g. to a printer app. Direct Bluetooth printing is not available yet.
- **Returns posting (S2-02):** sales/purchase returns post to the journal (revenue/tax/receivable or payable, inventory/COGS at original cost), credit the original's open balance first and refund any excess in money; returns can be cancelled (append-only reversal, stock re-reversed). Derived ledger, backfill, repair and parity checks cover returns.

## [1.4.0] - 2026-12-06

### Accounting fixes (audit 2026-11-29, see `docs/AUDIT_REPORT.md`)
- **Journal reversal ownership (F-01):** `JournalWriter.reverseDocument` matched `payment` journal entries by a bare `source_id` (a document id for upfront settlements, a payment-row id for standalone payments). Cancelling or deleting one document could reverse another document's upfront settlement. Entries are now matched by ownership and existing reversals via `reverses_entry_id`.
- **Upfront settlement lost on edit (F-01b):** editing an invoice/purchase that had an upfront payment and a cancelled receipt/voucher re-posted the document without its settlement entry (cancelled receipts were subtracted from `paid`). Reversal rows now net cancelled receipts to zero.
- Tests: `test/regression/audit_p0_journal_reverse_collision_test.dart`, `test/accounting/journal_fuzz_parity_test.dart`.
- Reports added: `docs/AUDIT_REPORT.md`, `docs/ERP_GAP_ANALYSIS.md`.

### Stage 1 — "trust the numbers" (schema v35 → v38, all additive and idempotent)
- **No silent journal loss:** a journal posting failure now aborts the whole operation; a document never commits without its entries.
- **Issued documents can no longer be hard-deleted** (cancel instead); drafts/quotations still can. Period-lock changes are audit-logged.
- **Validation:** NaN/∞/absurd amounts rejected at UI, service and DB level; stock-adjustment reason must match direction; creating a contact from a document needs `contacts.manage`.
- **Stock:** every stock change goes through `StockLedger`; fixed stock inflation when cancelling/editing invoices sold beyond stock; oversold lines are costed provisionally (v36 `provisional_unit_cost`).
- **Accounting:** reports' derived ledger now uses recorded costs and matches the journal on every account (fuzz-verified); backfill keeps customer/supplier ids and books rounding on new account 5900 (v37); upfront-payment entries get a durable `settlement_kind` marker (v35).
- **New tools:** journal repair (Settings → Diagnostics: preview, then append-only correcting entries), derived-vs-journal comparison with an owner prompt to switch reports to the journal (new installs start on the journal).
- **Payment reference number** on receipts, vouchers and payments (v38): shown in lists, PDFs and statements, searchable.
- Errors in money/journal/backup paths are logged instead of swallowed; hard-coded Arabic strings and `toStringAsFixed` moved to localization/`FormatUtils` (guard tests added).

## [1.3.0] - 2026-11-23

### ما الجديد في الإصدار 1.3.0:
• تقرير الإغلاق اليومي ومطابقة درج النقدية مع فصل مبيعات النقد عن تحصيلات الديون.
• تقرير أعمار الديون والالتزامات مع إرسال تذكيرات مباشرة بالسداد عبر واتساب بنقرة واحدة.
• تقرير ملخص الضرائب والخصومات ومتابعة صافي الالتزام الضريبي.
• تقرير مخصص للمنتجات قاربت على النفاد لتمكين الكاشير من متابعة النواقص بأمان دون كشف التكاليف.
• تصدير البيانات الشامل بصيغة CSV المتوافقة مع Excel والطباعة على طابعات الإيصالات الحرارية (80 مم).
• حفظ نطاق التاريخ المحدد أثناء التنقل بين التقارير وتحديثات شاملة في سرعة الأداء وسلاسة البحث.

### Reports Modernization & Audit Remediation
- **CSV Formula Injection vs Numbers Integrity:** Enhanced `CsvService` to emit real numbers (`val is num`) and numeric strings raw without prepended apostrophe, properly preserving negative balances (`-250`) and contact phone numbers (`+249...`) in Microsoft Excel while strictly neutralizing dangerous spreadsheet formulas (`=`, `+`, `-`, `@`, `\t`, `\r`) and multiline cells according to RFC 4180.
- **Dedicated Low Stock Screen for Cashiers:** Created `LowStockReportScreen` requiring `products.view` so cashiers can monitor inventory replenishment thresholds and shortages without exposing confidential item purchase costs and inventory valuation.
- **Receivables Permission Migration on Database Upgrade:** Added `DatabaseHelper.runPostOpenMigrations` triggered on `onOpen` to idempotently grant `reports.view_receivables` to existing roles and user overrides holding `contacts.view_balances`, ensuring custom roles seamlessly preserve customer/supplier balance visibility.
- **Debt Aging & Daily Closing Calculation Invariants:**
  - Strictly excluded `draft` and `cancelled` documents (`status NOT IN ('draft', 'cancelled')`) from aging and daily closing calculations, and restricted aging to `invoice` and `purchase` documents.
  - Isolated financial aggregations to base currency (`currency_code = ? OR currency_code IS NULL`), adding warning banners for legacy foreign-currency documents.
  - Implemented 4 standard aging delay buckets (0–30, 31–60, 61–90, 90+ days).
- **Export Action Permissions:** Added granular UI permission gates in `ReportExportMenu` requiring `reports.export_pdf` for PDF export/print and `data.export_csv` for CSV export, hiding the export button entirely when user possesses neither.
- **WhatsApp Phone Normalizer & Localized Reminders:** Implemented `normalizeSudanPhone` utility supporting Sudanese mobile prefixes (`09x` Zain/MTN, `01x` Sudani) to launch 1-tap WhatsApp reminders via `https://wa.me/...` with localized reminder text in `AppLocalizations` and seamless fallback to system share sheet.
- **Async Concurrency Guards & Client-Side Search/Sort:** Added `_querySeq` sequence counters to all 16 report screens to prevent out-of-order race conditions when rapidly toggling filters, and integrated debounced search and amount/date sort on Sales and Purchases reports.
- **Universal Date Scope Synchronization:** Connected `AuditHistoryScreen` to session-scoped `ReportsDateNotifier` and `ReportsDateScope`, ensuring complete date filter synchronization across all report screens.
- **N+1 Costing Query Elimination:** Replaced per-document item query loop in `InventoryCostingService.getSalesReportWithCost` with a single batch `IN (...)` chunked query (250 items/chunk), preserving async non-blocking execution while eliminating SQLite variable limit risks.
- **Reports Access Control & Security Hardening:**
  - Wrapped 7 previously unguarded report screens (`AccountingScreen`, `CustomerReportScreen`, `SupplierReportScreen`, `InventoryReportScreen`, `ProductReportScreen`, `PurchasesReportScreen`, `SalesReportScreen`) in `ScreenAccessGate`.
  - Realigned permissions: Gated Customer and Supplier reports by `reports.view_receivables` instead of customer management permissions; corrected Low Stock report permission from `stock.adjust` (write) to `products.view` (read).
  - Fixed Payments Report visibility leak where default Cashier role could view financial payments.
- **Universal Date Range Synchronization:**
  - Introduced session-scoped `ReportsDateNotifier` and `ReportsDateScope` (`InheritedNotifier`) persisting the active date range across all reports without disk I/O.
  - Enlarged quick date filter touch targets to >= 48 dp with `MaterialTapTargetSize.padded`.
- **Universal Data Export:**
  - Implemented standard RFC 4180 CSV export in `CsvService` with UTF-8 BOM for Microsoft Excel compatibility and sanitized formula injection prefixes (`=`, `+`, `-`, `@`, `\t`, `\r`).
  - Added support for 80mm thermal receipt roll format (`PdfPageFormat.roll80`) alongside standard A4 in `PdfReportBuilder` and `PdfService`.
  - Added uniform `ReportExportMenu` (Print, Share PDF, 80mm roll, WhatsApp text summary, CSV export) to every report screen.
- **New Reports & Analytics:**
  - **Daily Closing Report (`DailyClosingReportScreen`):** Daily register summary separating current-invoice cash from debt collection on prior credit sales, breakdown by payment method (Cash vs Bankak), live cash drawer reconciliation with surplus/shortage variance feedback, and PDF/CSV export.
  - **Receivables & Payables Aging Report (`AgingReportScreen`):** Standard 4-bucket aging analysis (0–30, 31–60, 61–90, 90+ days from invoice date) for customer receivables and supplier payables with one-tap WhatsApp payment reminders.
  - **Taxes & Discounts Summary Report (`TaxDiscountReportScreen`):** Comprehensive accounting summary of sales tax collected, purchase tax paid, net tax liability, sales discounts given, and purchase discounts received with complete transaction drilldown.
  - **Payment Methods Cash Flow:** Integrated payment method cash flow chips and `AppPercentageBar` in Payments Report, and enabled click-through drilldown for standalone expense/receipt vouchers.
  - **Sales Report Period Comparison:** Added growth delta indicator (`+X.X% vs previous period`) computed against prior period of equal length.
- **UI/UX Polish & Consistency:**
  - Replaced cramped horizontal summary chips with responsive `AppMetricCard(compact: true)` across Sales, Purchases, Customers, and Suppliers reports.
  - Integrated debounced search (300ms) with sequence counters to prevent race conditions.
  - Added `RefreshIndicator` pull-to-refresh on all report lists.
  - Added direct drilldown navigation to `StockMovementsScreen` from inventory and product performance cards.
  - Replaced all inline language ternaries with localized `AppLocalizations` getters.

## [1.2.1] - 2026-11-22

### ما الجديد في الإصدار 1.2.1:
• تحسينات محاسبية شاملة لدقة التكاليف، والضرائب، وتسجيل الدفعات، وسلامة كشوف الحسابات.
• تحسين تجربة إدخال رمز PIN وتوافق الشاشة في الوضع الأفقي وعلى الشاشات الصغيرة.
• مرونة وسلاسة أكبر في تعديل بيانات العملاء وأسعار المنتجات.
• تحسين توافق الواجهة مع إعدادات تكبير الخط وإمكانية الوصول.
• تنقيح الترجمة العربية والإنجليزية وتحسينات شاملة في الاستقرار وسرعة الأداء.

### Accounting Hardening & Audit Remediation (ACC-01..12)
- **Net Unit Cost for Tax-Inclusive Purchases (ACC-02):** Deduct input VAT before writing stock movement cost so stock ledger reflects true net cost.
- **Customer Deposits Liability for Unallocated Receipts (ACC-09):** Direct unallocated customer payment receipts to Account 2130 (Customer Deposits) instead of payables or revenue.
- **Inventory Opening Equity Entry on Cost Reconciliation (ACC-10):** Post opening equity balanced journal entries for historical inventory discrepancies.
- **Sale Return Cost Restoration (ACC-12):** Restore inventory valuation using exact historical sale line snapshot unit cost on sales item reduction or cancellation.
- **Standalone Voucher Reporting (ACC-03):** Include standalone expense and receipt vouchers in period financial summaries and cash flow reports.
- **Customer Statements Completeness (ACC-05):** Include unallocated customer payment advances on customer statements.
- **Voucher Deletion Safety Guard (ACC-06):** Prohibit hard deletion of allocated payment vouchers with guided cancellation instructions.
- **Multi-Rate Tax Representation (ACC-11):** Prevent misleading single-rate tax display on documents featuring items with differing tax rates.
- **Zero-Total Invoices COGS & Inventory Posting (ACC-04):** Post inventory and cost of goods sold for zero-total 100% discount promotions.
- **Stock Adjustment Currency Decimals (ACC-08):** Ensure stock adjustment valuations use accurate currency minor units.

### User Experience & Interface Refinements (UX-01..16)
- **Landscape PIN Screen (UX-01):** Made PIN lock screen scrollable to eliminate layout overflow in landscape orientation.
- **Customer Details Navigation Lifecycle (UX-02):** Reload customer details in place after edit without popping back to directory.
- **Controller Lifecycle Management (UX-03, UX-07):** Wrap dialogs and bottom sheets in dedicated StatefulWidgets to prevent post-dispose controller use.
- **Bulk Pricing Undo SnackBar (UX-04):** Preserve undo SnackBar throughout batch price modifications.
- **Button Accessibility Font Scaling (UX-05):** Replace rigid fixed button heights with flexible minimum constraints to accommodate larger accessibility font scales.
- **Activation Screen Streamlined Entry (UX-06):** Responsive activation layout with autofocus on key entry.
- **Currency Validation & Localization (UX-08):** Fixed currency validation error messages and localized custom currency symbols.
- **Confirmation Flow Simplification (UX-14):** Eliminate duplicate dialog prompts on sensitive actions with single re-authentication flow.
- **Cancellation Impact Notices (UX-15):** Clear localized explanations of inventory and accounting reversals when cancelling invoices or purchases.
- **Phone Input Keyboard Type (UX-16):** Set `TextInputType.phone` on document recipient phone inputs.

### Localization & Consistency Polish
- Comprehensive Arabic and English translation refinement.
- Strictly aligned PIN validation instructions and error messages to 4-6 digits across all views.

### Fixed
- **Customer & Supplier Name Persistence on Scroll:**
  - Added `AutomaticKeepAliveClientMixin` to `ContactAutocompleteField` to preserve state and text when scrolled offscreen.
  - Added persistent controllers and initial text synchronization across `QuotationScreen`, `InvoiceScreen`, `PurchaseScreen`, and `EditDocumentScreen`.
  - Fixed custom recipient name persistence when saving documents without selecting an existing contact.

### Fixed
- **Quotation & Document Creation/Editing:**
  - Fixed product name input disappearing when typing custom/unlisted items (`ProductAutocompleteField` & `DocumentItemForm` state persistence with `AutomaticKeepAliveClientMixin`, dedicated text controller, and synchronization to item description).
  - Prevented keyboard enter/submission from silently overwriting typed product names with autocomplete suggestions.
  - Added support for separate custom product name and description persistence across quotation, invoice, purchase, and document edit flows.
  - Added stable keys (`ObjectKey`) to item forms across quotation, invoice, purchase, and edit document screens to prevent state corruption when deleting or reordering items.
  - Fixed offer validity date validation with a unified rule (>= 1 calendar day, timezone-safe UTC date difference), interactive calendar date picker with `firstDate` restriction, localized Arabic error messages (`errorValidityMinDays`, `errorValidUntilBeforeDate`), and automatic scroll-to-field on validation failure.
  - Fixed quotation discounts being zeroed out upon save in `DocumentService` (`createDocument` and `updateDocument`).
  - Added audit logging (`document_edited`) for document updates in `DatabaseHelper` and permission checks (`salesEdit`, `purchasesEdit`) on edit document screens.
  - Fixed 32px flex overflow in `AppTotalsCard` and bottom bar amount text overflow on narrow (384px) screens.

## [1.2.0] - 2026-11-16

### ما الجديد في الإصدار 1.2.0:
• خصوصية أقوى: خيار واحد بعنوان "المساهمة في تحسين التطبيق" للتحكم ببيانات التشخيص.
• رسالة موافقة أوضح عند أول تشغيل.
• الختم الرقمي والتوقيع الرقمي أصبحا من مزايا Pro، مع الحفاظ الكامل على إعداداتك وملفاتك.
• واجهة أنعم ودعم أفضل للاتجاه من اليمين إلى اليسار (RTL)، وأداء أكثر ثباتًا.
شكرًا لكل من ساهم في اختبار النسخة التجريبية!

### What's New in 1.2.0:
• Enhanced privacy: Single unified "Contribute to app improvement" toggle for diagnostic data.
• Clearer first-run consent dialog.
• Digital Stamp and Signature are now Pro features, while fully preserving your existing files and settings.
• Smoother UI, improved Right-to-Left (RTL) support, and enhanced stability.
Thank you to everyone who participated in testing the Beta release!

## [1.2.0-beta.4] - 2026-11-16

### ما الجديد في هذا الإصدار (Google Play)
• دمج خيارات التشخيص في خيار موحد "المساهمة في تحسين التطبيق" لتعزيز حماية وخصوصية البيانات.
• رسالة موافقة مبسطة وواضحة عند أول تشغيل.
• توفير ميزتي الختم الرقمي والتوقيع الرقمي حصرياً لباقة برو (Pro) مع الحفاظ التام على إعدادات وملفات المستخدمين.
• تحسينات شاملة في واجهة المستخدم ودعم الاتجاه من اليمين لليسار (RTL) وثبات الأداء.

## [1.2.0-beta.1] - 2026-11-08

> **Note:** This is a pre-release beta build (`1.2.0-beta.1+23`) for testing telemetry, error reporting, and privacy controls prior to production rollout.

### Added
- **AlmHdy Analytics Integration (v1.1.0 SDK):**
  - Offline-first telemetry using the upgraded AlmHdy Analytics Flutter SDK with configurable queue sizing (default: 500 events) and idle flush timer pause/resume.
  - Hard-coded write-only project ingestion key in AnalyticsConfig, removing the `--dart-define` key requirement while keeping the key injectable and empty by default in unit tests.
- **Dual Telemetry Channels & Independent Settings Toggles:**
  - Separated anonymous usage statistics and anonymous error reports into two distinct channels with independent toggles in Settings.
  - Legacy opt-out migration preserving prior opt-outs across both channels.
  - Channel isolation: opting out of either channel clears its enqueued events immediately without affecting the other channel.
  - Permission-gated management under `settings.manage` (hidden or view-only for restricted roles).
- **First-Run Privacy Notice:**
  - One-time non-blocking privacy notice dialog displayed on first launch after multi-user unlock.
  - Clear explanation of anonymous telemetry with direct one-tap navigation to Settings to customize preferences.
  - Notice status is persisted locally and never displayed again across updates.
- **Privacy-Preserving Error Sanitizer:**
  - Comprehensive `ErrorSanitizer` redacting phone numbers, email addresses, financial amounts in all supported currencies, customer identifiers, auth tokens, license keys, and local file system paths.
  - Fingerprint deduplication and session capping (max 20 errors per session).
  - Global error reporting integration hooking `FlutterError.onError`, `PlatformDispatcher.instance.onError`, and `runZonedGuarded` with non-blocking, fail-safe chaining.
- **Strict Invariant Protections:**
  - Multi-user lock-screen suppression (no events or error reports emitted while locked).
  - Silent failure on server rejections without crashing the app or disrupting offline workflows.
