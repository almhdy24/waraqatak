# Waraqatak — ERP Gap Analysis (mobile ERP for Sudanese/Arabic SMEs)

Date: 2026-11-29 · Baseline: 1.3.0+31, dbVersion 34. ✅ complete · 🟡 partial · ❌ missing.
Evidence = file/screen found by reading code, or "not found" (grep over `lib/`). Priority Must/Should/Nice · Effort S/M/L.
Design constraint already decided in the repo: **one base currency per install** (`docs/single_currency_design.md`), so multi-currency is ❌ *by design*, not a bug.

## 1. Capability table

### Sales
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| Quotations → invoice | ✅ | `quotation_screen.dart`, `convertQuotationToInvoice` (`database_helper.dart:6991`) | — | — |
| Sales orders | ❌ | not found | Should | M |
| Delivery notes | ❌ | not found | Nice | M |
| Invoices (issue/edit/cancel, tax, discount, upfront pay) | ✅ | `invoice_screen.dart`, `document_service.dart` | — | — |
| Sales returns / credit notes | ❌ | no doc type, no posting (`posting_service.dart` switch has 4 types) | **Must** | M |
| Recurring invoices | ❌ | not found | Nice | M |
| Customer price lists | 🟡 | `contacts.pricing_category` retail/wholesale; `bulk_pricing_screen.dart` | Should | M |
| Installments | ❌ | not found | Should (credit sales are core in SD) | M |
| POS + shifts/cash drawer | 🟡 | `quick_sale_screen.dart`, `daily_closing_report_screen.dart`; no open/close shift | Should | M |
| Receipt printing | 🟡 | PDF 80 mm (`PaperSize.thermal80mm`, `quick_sale_screen.dart:1206`); no Bluetooth/ESC-POS | Should | M |

### Purchases
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| Purchase orders / goods receipt | ❌ | not found | Nice | M |
| Supplier bills | ✅ | `purchase_screen.dart` | — | — |
| Purchase returns / debit notes | ❌ | not found | **Must** | M |
| Supplier payments (FIFO) & statements | 🟡 | vouchers + `payment_allocator.dart`; statements built for customers (`customer_statement_service.dart`), `supplier_report_screen.dart` | Should | S |
| Landed costs | ❌ | not found | Nice | M |

### Inventory
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| Multi-warehouse / branch / transfers | ❌ | only `businesses.branch` text (`database_helper.dart:304`) | Should | L |
| Batch / lot / expiry | ❌ | `expiry_loss` is only an adjustment reason | Should (pharmacy/food) | L |
| Serial numbers | ❌ | not found | Nice | M |
| Reorder points & suggestions | 🟡 | `min_stock`, `low_stock_report_screen.dart`, `advanced_inventory_analytics_screen.dart` (reorderSuggestion) | — | S |
| Stock valuation report | ✅ | `inventory_report_screen.dart` (valuation, at cost) | — | — |
| Stocktake with approval | 🟡 | `stocktake_screen.dart`, `stocktakeFinalize` permission; no maker/checker | Should | S |
| Units / packaging | ✅ | `product_units`, wholesale min-qty | — | — |
| Variants / bundles | ❌ | not found | Nice | L |
| Costing | 🟡 | weighted average only; no FIFO/lots | Should | L |

### Accounting
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| Editable chart of accounts | ❌ | `Accounts` const list (`ledger.dart:27-50`); "chart of accounts" tab is read-only | Should | M |
| Manual journal entries UI | ❌ | not found (journal written only by `PostingService`) | **Must** for accountants | M |
| General ledger (per-account drill-down) | 🟡 | trial balance/IS/BS tabs (`accounting_screen.dart:500-503`); no per-account ledger view found | Must | S |
| Trial balance / income statement / balance sheet | ✅ | `AccountingReports` | — | — |
| Cash-flow statement | 🟡 | `getPaymentMethodCashFlow`, daily closing; no statement of cash flows | Should | M |
| Expenses with categories | 🟡 | `expense_voucher` → single 6100 account | **Must** | M |
| Bank / cash / mobile-money accounts + reconciliation | 🟡 | payment methods (Bankak, Fawry, O-Cash) all map to 1120 (`ledger.dart:63`); no reconciliation | **Must** | M |
| Owner equity / drawings | ❌ | only 3100 opening equity | Must | S |
| Fixed assets & depreciation | ❌ | not found | Nice | M |
| Budgets | ❌ | not found | Nice | M |
| VAT return | 🟡 | `tax_discount_report_screen.dart`; no return filing view | Should | S |
| Year-end closing | ❌ | period lock only (`period_closing_screen.dart`), no closing entries/retained earnings | Must | M |
| Opening-balances wizard (AR/AP/cash/bank) | 🟡 | opening *stock* only (`opening_stock` reason) | Must | M |
| Customer deposits (2130) applied to invoices | 🟡 | posted (`posting_service.dart:386-393`); no apply flow found | Should | M |

### Contacts / CRM
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| Customers + suppliers unified | ✅ | `contacts.type` | — | — |
| Credit limits | ❌ | `credit_limit` not found | **Must** | S |
| Payment reminders (WhatsApp/SMS) | 🟡 | WhatsApp one-tap from aging report (CHANGELOG 1.3.0); no scheduled/SMS | Should | S |
| Statements sharing | ✅ | `customer_statement_dialog.dart`, PDF builder | — | — |
| Customer groups | 🟡 | pricing_category only | Nice | S |

### HR (light) / Control
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| Employees, salaries/advances, commissions | ❌ | not found | Nice | M |
| Approval workflows | ❌ | not found | Should | M |
| Per-user cash accounts / till | ❌ | users/roles exist (`lib/screens/access/*`), cash is one account | Should | M |
| Activity / audit log | ✅ | `audit_trail_screen.dart`, `audit_log` | — | — |
| Document attachments | ❌ | not found (product images only) | Nice | M |
| PDF templates / customization (seals, paper) | ✅ | `pdf_customize_screen.dart` | — | — |
| Multi-business / company | ❌ | single `businesses` row | Nice | L |

### Data / Insights / Platform
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| CSV import/export | ✅ | `csv_service.dart` | — | — |
| Backup/restore (local, encrypted, Drive) | ✅ | `backup_service.dart`, `google_drive_backup_service.dart` | — | — |
| Device sync / conflict handling | ❌ | only groundwork columns `origin_device_id`, `created_by` | Should (R4) | L |
| Migration from other apps | ❌ | not found | Nice | M |
| Dashboard KPIs | ✅ | `home_screen.dart`, `getTodaySummary` | — | — |
| Profit by product / customer | ✅ | `product_report_screen.dart`, `customer_report_screen.dart` | — | — |
| Cash position | 🟡 | daily closing | Should | S |
| Aging | ✅ | `aging_report_screen.dart` | — | — |
| Forecasting | ❌ | not found | Nice | M |
| Scheduled daily closing report | 🟡 | manual report only | Nice | S |
| Notifications | 🟡 | server inbox (`notifications_inbox_screen.dart`) + licence reminders; no business alerts (low stock, overdue) | Should | S |
| Onboarding / in-app help | 🟡 | `business_setup_screen.dart`; no guided tour [not verified] | Should | S |
| Multi-currency | ❌ by design | single-currency policy; reference prices only | — | — |
| Multi-language AR/EN, offline | ✅ | `localization/`, offline-first | — | — |

### Essential, not in your list
| Capability | St | Why | Pri | Eff |
|---|---|---|---|---|
| Post-dated cheques register | ❌ | common SD payment instrument | Should | M |
| Payment reference capture (Bankak/transfer ref no.) | ❌ not found | reconciliation & disputes | Must | S |
| Price/cost history & price-update tool for inflation | 🟡 `bulk_pricing_screen.dart` | SDG volatility | Should | S |
| Barcode label printing | ❌ | scanning exists (`barcode_scanner_screen.dart`), printing not | Nice | S |
| Accountant export (journal CSV / SOCPA-style TB) | 🟡 CSV exists, no journal export | external accountant workflow | Should | S |
| Integrity self-check surfaced to users | 🟡 diagnostic screen exists | trust | Should | S |

## 2. Roadmap

### R1 — Trust the numbers (stabilise; no new features)
- **Scope:** F-02 (no silent journal loss), F-03/F-05 (single source of truth for COGS/inventory; extend parity to 1140/5100/5200/3100; promote randomized parity test), F-04 (all stock writes via `StockLedger`, tighten guard), F-06 (no hard delete of issued docs), F-07 (audit period-lock changes), F-08 (non-finite validation), F-11/F-12, hard-coded strings F-17/F-18; payment-reference field.
- **Dependencies:** decision on journal-vs-derived as report source (F-03).
- **Schema:** none required; optional `document_payments.reference TEXT` (additive).
- **Risks:** flipping reports to the journal changes historical profit figures for existing users → ship behind `journal_reports_enabled` with a one-time diff report; backfill must carry `contact_id` (F-14).

### R2 — Daily-operations completeness
- **Scope:** sales & purchase returns / credit & debit notes (new doc types + `PostingService` rules + stock-in at original cost), credit limits (warn/block), expense categories, apply customer deposits (2130) to invoices, supplier statements, shift open/close + cash count, stocktake approval, Bluetooth thermal printing, business alerts (overdue, low stock).
- **Dependencies:** R1 stock-writer cleanup (returns must go through `StockLedger`); doc-type extension in `getNextDocumentNumber`, ledger derived builder.
- **Schema:** `documents.type` values (no DDL), `contacts.credit_limit`, `expense_categories` + `documents.category_id`, `cash_shifts`; each versioned migration v35+ with tests.
- **Risks:** returns touch INV-1..13 (snapshot fields must be preserved); credit-limit enforcement needs RBAC override permission.

### R3 — Full accounting
- **Scope:** editable chart of accounts (user accounts, `is_system=0`), account-per-payment-method (Bankak/cash/bank) + reconciliation, manual journal UI with period-lock/audit, general-ledger drill-down, owner equity/drawings, opening-balances wizard, year-end closing (closing entries + retained earnings), VAT return, cash-flow statement, fixed assets/depreciation, budgets.
- **Dependencies:** R1 journal as the single source; `Accounts` const list → table-driven.
- **Schema:** `accounts` extended (`parent`, `is_active`), `payment_methods.account_code`, `fixed_assets`, `budgets`; closing-entry source types.
- **Risks:** `Accounts.*` constants are referenced across posting/derived ledger/backfill → migrate carefully; INV-15 (append-only) must hold for manual entries (reversal only).

### R4 — Scale / sync
- **Scope:** warehouses/branches + transfers, batch/expiry, optional device sync with conflict handling, multi-business, attachments, SKU variants/bundles, FIFO/lot costing.
- **Dependencies:** R1–R3; stable ids/uuids on syncable tables (currently autoincrement ints).
- **Schema:** `warehouse_id` on movements, lots table, uuid + `updated_at`/tombstones on all synced tables, `sync_log`.
- **Risks:** biggest — offline conflict semantics for stock and numbering (per-device number series), license model (per-device consumption) must be reviewed before multi-device; do not start before R1 is green.
