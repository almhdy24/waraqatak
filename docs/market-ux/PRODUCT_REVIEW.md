# Merchant walkthrough · 1.6.0+34

Static walkthrough of screens and services, before changes. 1 means obvious on first use and 5 means an easy costly mistake. Impact / implementation risk are estimates. Five minutes is a test target. No timings or merchant interviews. Sudan, intermittent power and connectivity, limited hardware, UAE sourcing, large SDG amounts and WhatsApp are the owner's scenarios. Actual phones, data costs, languages, margins, rounding practices and transaction volumes — verify with the owner.

| Job and friction | Current path and difficulty | Proposed improvement | Impact / risk |
|---|---|---|---|
| Setup 4 | Home → business setup → shop, owner, phone, address → currency → save and confirm. Long form, required fields discovered late, lock easy to miss. | Show essentials and short optional offline tour, Next keys, scroll on small screens. | High / low |
| Cash 2 | Home → quick sale → tap product → review cart and cash → complete. A first-time seller can start with an empty catalog. | Point to Products first and make shortcuts large. | High / low |
| Credit and statement 4 | Quick sale → partial or credit → choose customer → complete. Customers → name → statement (advanced reports), initially month to date. Opening debt can predate visible transactions. | Explain customer requirement and date range, offer retry on load failure. | High / low |
| Collection 3 | Customers → customer → receive payment → voucher, method, amount and allocation → save. A second entry can double count. | Teach one route, check remaining balance before repeating. | High / low |
| Purchase and pricing 4 | Other document → purchase → supplier, products, quantities, costs and paid amount → save. Products → edit selling price. Confusing reference and base currencies risks a bad quote. | Explain SDG base, review converted price before issue. Automated repricing needs a decision. | High / medium |
| Stock 2 | Products → search → tracked quantity, inventory for detail. Search and actual empty catalog need different advice. | Distinguish clear filters from adding a product. | Medium / low |
| Day end 4 | Home → reports → daily closing → choose day, compare expected cash with drawer. Net sales include credit. Period locking is separate. | Explain count and reconciliation, keep lock separate. | High / low |
| Share 3 | Saved document → PDF share or customer → statement → share → system chooser → WhatsApp. Delivery needs connectivity. | Teach checking recipient and pending delivery. | High / low |
| Backup and restore 5 | Settings → local backup → choose protection and file location. Restore from file and confirm. Lost password, replacing data or keeping the only copy on the phone can be costly. | Explain independent copy and pre-restore checks. Keep attachments separately. | High / low |
| User switch 3 | Multi-user lock → switch user → select user → PIN. Settings profile also offers logout. Unsaved work can be lost. | Show save-first sequence and identity check. | Medium / low |
| Reports 3 | Home → reports → report → inspect range. Remembered ranges may hide today. | Teach checking dates and separating sales from receipts. | Medium / low |

## Evidence and scope

Read docs/AUDIT_REPORT (F-17, F-21, stages 1–4), ERP_GAP_ANALYSIS (manual daily closing, statements, backup), REPORTS_REVIEW (ranges and export gaps) against PROGRESS (UX-1, MERGE-1). Earlier gaps are historical. MainShell already creates tabs on demand. HomeScreen already has a new invoice button, QuickSaleScreen has cart back protection, CustomerDetailScreen already offers collection and statement actions. Preserve these and the gates in NewDocumentSheet and CustomerStatementDialog. BusinessSetupScreen._save, SettingsScreen, PinLockScreen, ProductsScreen, PurchaseScreen and DailyClosingReportScreen anchor the other paths. Test interruptions by reopening saved documents before retrying. Avoid background network probes and automatic downloads.
