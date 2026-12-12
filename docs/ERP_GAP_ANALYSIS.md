# Waraqatak — ERP Gap Analysis (mobile ERP for Sudanese/Arabic SMEs)

Date: 2026-11-29 (statuses updated after Stage 4, 2026-12) · Baseline: 1.3.0+31, dbVersion 34. ✅ complete · 🟡 partial · ❌ missing.
Evidence = file/screen found by reading code, or "not found" (grep over `lib/`). Priority Must/Should/Nice · Effort S/M/L.
Design constraint already decided in the repo: **one base currency per install** (`docs/single_currency_design.md`), so multi-currency is ❌ *by design*, not a bug.

## 1. Capability table

### Sales
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| Quotations → invoice | ✅ | `quotation_screen.dart`, `convertQuotationToInvoice` (`database_helper.dart:6991`) | — | — |
| Sales orders | ✅ S4-08 | `order_document_service.dart` (convert to draft invoice) | — | — |
| Delivery notes | ✅ S4-08 | non-posting, from sales order | — | — |
| Invoices (issue/edit/cancel, tax, discount, upfront pay) | ✅ | `invoice_screen.dart`, `document_service.dart` | — | — |
| Sales returns / credit notes | ✅ | S2-01..03 (`sales_return`, posting, UI) | — | — |
| Recurring invoices | ❌ | not found | Nice | M |
| Customer price lists | 🟡 | `contacts.pricing_category` retail/wholesale; `bulk_pricing_screen.dart` | Should | M |
| Installments | ✅ | S2-12 `installment_service.dart` (schedule, derived paid, overdue alert) | — | — |
| POS + shifts/cash drawer | ✅ | S2-08 `cash_shift_screen.dart` | — | — |
| Receipt printing | 🟡 | PDF 80 mm + ESC/POS 58/80 mm raw file (S2-11); Bluetooth transport missing (no plugin) | Should | S |

### Purchases
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| Purchase orders / goods receipt | ✅ S4-08 | non-posting, convert to draft purchase | — | — |
| Supplier bills | ✅ | `purchase_screen.dart` | — | — |
| Purchase returns / debit notes | ✅ | S2-01..03 (`purchase_return`) | — | — |
| Supplier payments (FIFO) & statements | ✅ | S2-07 supplier statements | — | — |
| Landed costs | ❌ | not found | Nice | M |

### Inventory
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| Multi-warehouse / branch / transfers | 🟡 S4-03 | `warehouse_service.dart`, flag OFF; no picker on document screens yet | Should | M |
| Batch / lot / expiry | 🟡 S4-04 | `batch_service.dart` labels + derived FEFO; no batch on sale lines | Should | M |
| Serial numbers | ❌ | not found | Nice | M |
| Reorder points & suggestions | 🟡 | `min_stock`, `low_stock_report_screen.dart`, `advanced_inventory_analytics_screen.dart` (reorderSuggestion) | — | S |
| Stock valuation report | ✅ | `inventory_report_screen.dart` (valuation, at cost) | — | — |
| Stocktake with approval | ✅ | S2-09 maker/checker (opt-in) | — | — |
| Units / packaging | ✅ | `product_units`, wholesale min-qty | — | — |
| Variants / bundles | 🟡 S4-06 | `variant_bundle_service.dart` definitions; no component deduction, no UI | Nice | M |
| Costing | 🟡 S4-05 | weighted average books + FIFO valuation view (flag OFF) | Should | L |

### Accounting
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| Editable chart of accounts | ✅ S3-01/02 | `Accounts` const list (`ledger.dart:27-50`); "chart of accounts" tab is read-only | Should | M |
| Manual journal entries UI | ✅ S3-06 | not found (journal written only by `PostingService`) | **Must** for accountants | M |
| General ledger (per-account drill-down) | ✅ S3-05 | trial balance/IS/BS tabs (`accounting_screen.dart:500-503`); no per-account ledger view found | Must | S |
| Trial balance / income statement / balance sheet | ✅ | `AccountingReports` | — | — |
| Cash-flow statement | ✅ S3-11 | `getPaymentMethodCashFlow`, daily closing; no statement of cash flows | Should | M |
| Expenses with categories | 🟡 | S2-05 categories (reporting); still one 6100 account (S3) | Should | M |
| Bank / cash / mobile-money accounts + reconciliation | ✅ S3-03/04 | payment methods (Bankak, Fawry, O-Cash) all map to 1120 (`ledger.dart:63`); no reconciliation | **Must** | M |
| Owner equity / drawings | ✅ S3-07 | only 3100 opening equity | Must | S |
| Fixed assets & depreciation | ✅ S3-12 | not found | Nice | M |
| Budgets | ✅ S3-13 | not found | Nice | M |
| VAT return | ✅ S3-10 | `tax_discount_report_screen.dart`; no return filing view | Should | S |
| Year-end closing | ✅ S3-09 | period lock only (`period_closing_screen.dart`), no closing entries/retained earnings | Must | M |
| Opening-balances wizard (AR/AP/cash/bank) | ✅ S3-08 | opening *stock* only (`opening_stock` reason) | Must | M |
| Customer deposits (2130) applied to invoices | ✅ | S2-06 apply flow | — | — |

### Contacts / CRM
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| Customers + suppliers unified | ✅ | `contacts.type` | — | — |
| Credit limits | ✅ | S2-04 warn/block | — | — |
| Payment reminders (WhatsApp/SMS) | 🟡 | WhatsApp one-tap from aging report (CHANGELOG 1.3.0); no scheduled/SMS | Should | S |
| Statements sharing | ✅ | `customer_statement_dialog.dart`, PDF builder | — | — |
| Customer groups | 🟡 | pricing_category only | Nice | S |

### HR (light) / Control
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| Employees, salaries/advances, commissions | 🟡 S4-09 | `employee_service.dart` (payments as vouchers) | Nice | S |
| Approval workflows | ❌ | not found | Should | M |
| Per-user cash accounts / till | ❌ | users/roles exist (`lib/screens/access/*`), cash is one account | Should | M |
| Activity / audit log | ✅ | `audit_trail_screen.dart`, `audit_log` | — | — |
| Document attachments | ✅ S4-07 | `attachment_service.dart` | — | — |
| PDF templates / customization (seals, paper) | ✅ | `pdf_customize_screen.dart` | — | — |
| Multi-business / company | ❌ BLOCKED S4-10 | design `docs/SYNC_DESIGN.md` | Nice | L |

### Data / Insights / Platform
| Capability | St | Evidence | Pri | Eff |
|---|---|---|---|---|
| CSV import/export | ✅ | `csv_service.dart` | — | — |
| Backup/restore (local, encrypted, Drive) | ✅ | `backup_service.dart`, `google_drive_backup_service.dart` | — | — |
| Device sync / conflict handling | ❌ design S4-11 | `docs/SYNC_DESIGN.md` | Should (R4) | L |
| Migration from other apps | 🟡 S4-12 | contacts + products CSV import | Nice | S |
| Dashboard KPIs | ✅ | `home_screen.dart`, `getTodaySummary` | — | — |
| Profit by product / customer | ✅ | `product_report_screen.dart`, `customer_report_screen.dart` | — | — |
| Cash position | 🟡 | daily closing | Should | S |
| Aging | ✅ | `aging_report_screen.dart` | — | — |
| Forecasting | 🟡 S4-13 | `forecast_service.dart` days of stock | Nice | S |
| Scheduled daily closing report | 🟡 | manual report only | Nice | S |
| Notifications | 🟡 | S2-10 in-app business alerts; no push/local notifications | Should | S |
| Onboarding / in-app help | 🟡 S4-13 | getting-started checklist; no guided tour | Should | S |
| Multi-currency | ❌ by design | single-currency policy; reference prices only | — | — |
| Multi-language AR/EN, offline | ✅ | `localization/`, offline-first | — | — |

### Essential, not in your list
| Capability | St | Why | Pri | Eff |
|---|---|---|---|---|
| Post-dated cheques register | ✅ | S2-14 `cheque_service.dart` | — | — |
| Payment reference capture (Bankak/transfer ref no.) | ✅ S1-16 | reconciliation & disputes | — | — |
| Price/cost history & price-update tool for inflation | ✅ S2-13 history + bulk pricing reason | SDG volatility | — | — |
| Barcode label printing | ✅ S4-13 | `label_pdf_service.dart` | — | — |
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
