# Waraqatak — Audit Report

Date: 2026-11-29 · Version audited: 1.3.0+31 (dbVersion 34) · Method: static reading + real-SQLite (sqflite FFI) probes/fuzz run on-device.
Everything below is evidence-backed (file:lines + snippet) or explicitly marked **[not verified]**.

## 1. Architecture (15 lines)

1. Flutter, offline-first, single SQLite file `warqatek_free.db`; `lib/database/database_helper.dart` (9 066 lines) owns schema, migrations (v1→v34), and nearly all write paths (god object).
2. Money is stored as `REAL` in `documents/document_items/document_payments`; the journal uses `INTEGER` minor units (`journal_lines.debit_minor/credit_minor`).
3. **Single base currency per install** (`docs/single_currency_design.md`); legacy foreign-currency docs are segregated, never mixed. No FX rates on documents.
4. Document types: `invoice, quotation, purchase, payment_receipt, expense_voucher, custom`. No returns/credit notes/orders/delivery notes.
5. Two ledgers exist: **derived** (`ledger.dart` `LedgerBuilder`, replays documents + movements, used by reports by default) and **persisted** (`journal_entries/journal_lines`, written in the same txn via `JournalWriter`, "shadow" — `journal_reports_enabled` defaults `false`).
6. `PostingService` (pure) builds balanced drafts; `JournalWriter.write` enforces balance + period lock; corrections are append-only reversals (`reverseDocument`).
7. `StockLedger.record` is the intended single writer for `stock_movements`/`products.stock_quantity` (INV-16) — see F-04.
8. Costing: perpetual weighted-average (`inventory_costing_service.dart`); no FIFO/lot costing.
9. Period lock: `app_settings.books_closed_through`, enforced by `assertPeriodOpen` in 12 DB paths + `JournalWriter.write`.
10. Payments: upfront (on document), receipts/vouchers (separate docs linked through `document_payments.receipt_document_id`), FIFO allocation (`payment_allocator.dart`).
11. RBAC: `AccessGuard.require(PermissionRegistry.*)` inside DB/service methods (45 call sites in `database_helper.dart`) + `screen_access_policy.dart`; audit trail in `audit_log` (~20 event kinds).
12. Backup: local (optionally AES, PBKDF2), Google Drive; restore is one transaction (`backup_service.dart:930-1070`) with pre-restore safety backup + parity check.
13. Licensing: key-activation / consumption model (`activation_service.dart`, `license_service.dart`) — **not touched**, not audited in depth.
14. UI: ~45 screens, `widgets/app_*` design tokens, AR/EN l10n in one 4 409-line `app_localizations.dart`, PDFs under `services/pdf/`.
15. Tests: ~190 files; DB tests run on-device via sqflite FFI (verified: they pass in Termux).

## 2. Posting matrix (verified from `posting_service.dart`)

| Event | Entry (source_type) | Debit | Credit | Notes / gaps |
|---|---|---|---|---|
| Invoice issued | `invoice` | 1130 total | 4100 (total−tax), 2120 tax | Discount is netted into revenue (no contra account). Zero/negative net lines skipped |
| Invoice upfront paid | `payment` (key = doc id) | 1110/1120 | 1130 | Any non-`cash` method → 1120 (single bank/wallet account) |
| Invoice COGS | `cogs` | 5100 | 1140 | **Only lines with known `unit_cost`** — oversold/unknown cost lines post nothing (F-05) |
| Purchase | `purchase` | 1140 (stocked), 6100 (non-stocked), 1150 tax | 2110 | Stocked share pro-rated by `it.total/doc.subtotal` |
| Purchase upfront paid | `payment` (key = doc id) | 2110 | 1110/1120 | |
| Receipt, parent active / allocated | `receipt` | cash/bank | 1130 | |
| Receipt, parent cancelled/draft or contact w/o parent | `receipt` | cash/bank | **2130** customer deposits | Unapplied; no UI to apply deposit to an invoice [not verified in UI] |
| Receipt, no contact, no parent | `receipt` | cash/bank | 4900 other income | |
| Voucher, parent active / allocated | `voucher` | 2110 | cash/bank | |
| Voucher, parent cancelled/draft | `voucher` | **1130** (supplier advance parked in receivables) | cash/bank | Mixed semantic on 1130 |
| Voucher, no parent | `voucher` | 6100 | cash/bank | Single expense account, no categories |
| Standalone payment (`DatabaseHelper.recordPayment`, no UI caller) | `payment` (key = **payment row id**) | cash/bank ⇄ 1130 / 2110 | | Different key space from upfront → root cause of F-01 |
| Cancel / hard-delete / edit | `JE-REV` mirror (`reverses_entry_id`), dated at original date | — | — | Append-only ✔. Edit = reverse (without standalone payments) + repost |
| Stock adjustment / stocktake | `stock_adjustment`/`stocktake` | 1140 ⇄ 5200 (3100 for `opening_stock`/`entry_correction`) | | Sign ignored for `count_gain`/`opening_stock` (F-12) |
| Quotation / draft / custom | nothing | | | by design |
| Sales return / purchase return / credit note | **not supported** | | | gap |
| Payment/receipt dated in closed period | blocked (`assertPeriodOpen` + `JournalWriter.write`) | | | ✔ |

Missing / duplicate / orphan entries found: **F-01** (wrong document's entry reversed) and **F-01b** (upfront settlement entry dropped on re-post after edit). After both fixes, a 10-seed × 120-op randomised run (create/pay/cancel-receipt/cancel-doc/adjust/edit, strict stock) showed no divergence on 1110/1120/1130/2110/2120/4100/1150/2130, no stock≠movements, no paid≠Σpayments. Before the fixes, seeds 2, 3 and 8 failed on cash/payables/receivables.

## 3. Findings

Severity: P0 wrong money / data loss · P1 wrong behaviour · P2 polish. Effort S/M/L.
Counts: **P0 = 2 · P1 = 11 · P2 = 11** (24 total). Both P0 are fixed.

### P0

| ID | Area | File:lines | Problem | Evidence | Proposed fix | Effort | Status |
|---|---|---|---|---|---|---|---|
| F-01 | Accounting | `lib/services/accounting/journal_writer.dart` `reverseDocument` (was L362-376) | Reversal matched `source_type='payment' AND source_id = <doc id>` **and** `source_id IN (payment row ids of doc)`. `payment` entries are keyed by doc id (upfront) *or* by payment-row id (standalone), so cancelling doc A reversed another doc's upfront settlement when ids coincide. Reachable from the UI: invoice#1 unpaid → invoice#2 paid upfront → receipt on #1 → cancel receipt → cancel #1 ⇒ journal cash 0 instead of 5 000, receivables wrong; invoice#2 still `paid`. | Old SQL: `OR (e.source_type = 'payment' AND e.source_id IN (SELECT id FROM document_payments WHERE document_id = ?))`. Repro test failed pre-fix: `Expected <5000> Actual <0>` | Match by ownership (doc-keyed types by doc id; upfront by doc id + `Settlement for %`/`legacy_backfill`; standalone by payment-row id + `Payment on %`) and find existing reversals through `reverses_entry_id` | S | **FIXED** (test `test/regression/audit_p0_journal_reverse_collision_test.dart`) |
| F-01b | Accounting | `journal_writer.dart` `postDocumentIssued`, effective-upfront query (was L219-233) | The query that derives the upfront-paid amount (`doc.paid − linked receipts`) excluded `reversal` rows, so **cancelled receipts/vouchers were still subtracted** from `paid`. After any edit of an invoice/purchase that had an upfront payment *and* a cancelled receipt/voucher, the journal reversed the old settlement (`JE-PAY`) and re-posted the document but **not** the settlement → cash/receivables (or payables) wrong in the persisted journal. Reachable from the UI: create with upfront 100 → record 50 → cancel receipt → edit item qty. Reports default to the derived ledger (unaffected); journal-based reports, diagnostics/reconciliation and INV-18 are. | Fuzz seed 3 step 90 (purchase #5, paid 97.35, 4 cancelled vouchers = 340.92): re-post emitted `purchase` entry only; `Dr 2110 9735 / Cr 1110 9735` missing → `['1110:9735','2110:9735']` drift. Regression tests failed pre-fix | Keep reversal rows in `linked_amount` so cancelled receipts net to zero (`standalone_amount` still skips them) | S | **FIXED** (same test file, invoice + purchase cases; plus `test/accounting/journal_fuzz_parity_test.dart`) |

### P1

| ID | Area | File:lines | Problem | Evidence | Proposed fix | Effort |
|---|---|---|---|---|---|---|
| F-02 | Accounting | `journal_writer.dart:118-175` | Shadow-posting failures are swallowed when `journal_reports_enabled=false` (default): the business document commits with **no/partial journal**; only a settings flag + audit row record it. | `if (reportsEnabled) { rethrow; } return fallback;` | Fail the txn (or queue a repair job + visible banner) instead of silent fallback; surface `journal_parity_failed_at` in UI | M |
| F-03 | Reports vs ledger | `ledger.dart:467-690` (`_inventory`, replay at L626) | Reports (derived ledger) **recompute** COGS/inventory at running-average in date order instead of using recorded costs; after a purchase edit derived ≠ journal ≠ physical valuation. INV-18 only checks 1110/1120/1130/2110/2120/4100/1150 so the drift is invisible. | Run-time probe (seed 1, after a purchase edit): Σ(stock×avg_cost)=2 238.39; journal 1140=2 238.41; **derived 1140=2 229.15**; COGS journal 752.04 vs derived 763.73; 5200 76.24 vs 73.81. In the final 10-seed run, 1140/5100 differed between journal and derived in **all 10 seeds** (up to ≈105 SDG, e.g. seed 3: 1140 −104.88 / 5200 +17.48) | Decide one source of truth; extend parity to 1140/5100/5200/3100 and add the fuzz as a test; flip reports to journal once green | L |
| F-04 | Inventory | `database_helper.dart:4185,4284,4503,4562,4662,4693,5243,5342,5743,5771,5791,6035,6103,6130,7222,7328` | INV-16 ("all stock writes via `StockLedger`") is violated by 16 direct `UPDATE products SET stock_quantity` sites; `StockLedger.record(skipProductUpdate:true)` only inserts the movement. The guard test allow-lists the whole file. | `'UPDATE products SET stock_quantity = stock_quantity + ? WHERE id = ?'` (cancelDocument 6103/6130) | Route through `StockLedger` with `newStockQuantity`; tighten guard to forbid `stock_quantity` SQL outside `stock_ledger.dart` | L |
| F-05 | Costing | `posting_service.dart:~210-240`; `database_helper.dart` non-strict sale path | In non-strict mode an oversold line gets `unit_cost = NULL`; journal posts **no COGS** for it while the derived ledger charges average cost ⇒ profit overstated in journal. | Fuzz (non-strict): journal 5100=974.88 vs derived 1 173.43 (= 5 × 39.71 oversold units) | Cost oversold units at last known average (flag as provisional) or block non-strict sales for costed products | M |
| F-06 | Data integrity | `database_helper.dart:5539-5835` (`deleteDocument`) | Issued unpaid invoices/purchases can be **hard-deleted** (document, items and its `stock_movements` removed) → gap in sequential numbering, lost audit trail. | `await txn.delete('stock_movements', where: 'reference_document_id = ?' …)`; `return txn.delete('documents', …)` | Allow hard delete for drafts only; issued docs → cancel | S |
| F-07 | Accounting control | `database_helper.dart:1995-2004`, `period_closing_screen.dart:81,102` | Period lock can be set, moved backwards or cleared with **no audit-log event**. | `setBooksClosedThrough` → `setSetting(...)` only; no `logAuditEvent` | Log `period_lock_changed` (old/new/user) inside the same call | S |
| F-08 | Validation | `document_service.dart:781-796`, `money_utils.dart:14,23`, `number_input.dart:46-52` | `NaN` passes `_validateItems` (`<=0`/`<0` are false); `MoneyUtils.round/toMinorUnits` silently map NaN/∞ → 0; `NumberInput.parse` turns a 400-digit string into `Infinity`. Verified by execution: `double.tryParse('9'*400)=Infinity`, `MoneyUtils.round(NaN)=0.0`, `round(∞)=0.0`, `NaN<=0` and `NaN<0` are false. Downstream storage of the bad value was **not** executed. | `if (item.quantity <= 0)…if (item.price < 0)…` (no `isFinite`) | Reject non-finite + cap magnitude in `_validateItems`, discount, paid, payment amounts | S |
| F-09 | Accounting | `ledger.dart:63` | Every non-cash method (Bankak, Fawry, O-Cash, cards) posts to one account 1120 → no per-wallet balance/reconciliation. | `method == null \|\| method == 'cash' ? cash : bank` | Account-per-payment-method mapping (see R3) | M |
| F-10 | Performance | `documents_screen.dart:67`, `database_helper.dart:7635`; `ledger_service.dart` `buildDerived` | Whole `documents` table loaded for the list; every report loads all docs/items/movements/payments into memory (isolate) — O(n) per open. | `docs = await db.getAllDocuments();` | Paginate list (LIMIT/OFFSET + date index); SQL aggregates for reports; journal-backed reports | M |
| F-11 | RBAC | `database_helper.dart:4076,4729` | `createDocument`/`updateDocument` insert a new contact without `contactsManage`. | `contactId = contact.id ?? await txn.insert('contacts', contact.toMap());` | `AccessGuard.require(contactsManage)` when inserting | S |
| F-12 | Accounting | `posting_service.dart:640-700` | `count_gain`/`opening_stock` ignore the sign: `adjustStock(delta:-3, reason:'count_gain')` posts a **debit** to inventory while stock falls. UI constrains reasons (`inventory_screen.dart:186-192`), DB API does not. | `case 'count_gain': lines = [Dr inventory …]` (no `isGain` check) | Validate reason vs sign in `adjustStock`/`postStockAdjusted` | S |

### P2

| ID | Area | File:lines | Problem | Evidence |
|---|---|---|---|---|
| F-13 | Money | `database_helper.dart:453-492` | Money columns are `REAL`; correctness depends on rounding at each boundary. Derived ledger sums doubles unrounded → 1-minor-unit drift on 1140 (fuzz: journal 266773 vs derived 266772 after one invoice). |
| F-14 | Backfill | `journal_backfill_service.dart:200-240` | Backfilled lines lack `contact_id`; any rounding diff is plugged into the first credit line silently. |
| F-15 | Numbering | `database_helper.dart:7579-7600` | Fixed prefixes, never reset/format per year; no gap detection after hard delete (F-06). |
| F-16 | Errors | 127 `catch (_) {}` / `catch (e) {}` in `lib/` (e.g. `database_helper.dart:165,172,2584,2786`, `product_form_screen.dart:179,218,230,239,246,628`) | Failures swallowed silently. |
| F-17 | L10n | `document_detail_screen.dart:699`, `customer_statement_dialog.dart:341`, `database_diagnostic_screen.dart:311` | Hard-coded Arabic user strings (bypass l10n; English UI shows Arabic). `customer_detail_screen.dart:169`, `sales_report_screen.dart:427` hard-code `'ج.س'` fallback. |
| F-18 | Number format | `financial_settings_screen.dart:583-604`, 18 `toStringAsFixed` in screens/widgets | Bypasses `FormatUtils`/digit-system setting → Latin digits inside Arabic-digit UI. |
| F-19 | UI consistency | 29 files use raw `AlertDialog(`; 51 raw `Color(0x…)`/`Colors.*` in screens/widgets | Not using `app_confirm_dialog` / design tokens (dark-mode risk). |
| F-20 | UI perf | 36 `ListView(children:` in `lib/screens` | Non-lazy lists on possibly long data [partially verified: count only]. |
| F-21 | IA | `settings_screen.dart` (1 143 lines, flat list) | Financial settings, period lock, wholesale toggle, PDF, backup, licence, users in one flat list; accounting features split between Reports→Accounting and Settings. |
| F-22 | Maintainability | `database_helper.dart` 9 066 lines; `quick_sale_screen.dart` 2 635; `app_localizations.dart` 4 409 | God objects, high regression risk. |
| F-23 | Edge | `database_helper.dart:6534-6626` | `recordPayment` (standalone, no UI caller) writes `document_payments.payment_origin='receipt'` without a receipt doc; cancel/delete guards only look at linked receipts, so such payments don't block cancel. Dead public API — remove or test. |

## 4. Reconciliation mismatches (reports ↔ ledger)

| Pair | Result | Evidence |
|---|---|---|
| Persisted journal ↔ derived ledger, base accounts (1110/1120/1130/2110/2120/4100/1150/2130) | ✘ before F-01/F-01b fixes (seeds 2,3,8); ✔ after, 10 seeds × 120 ops | `test/accounting/journal_fuzz_parity_test.dart` (seeds 2,3,8 committed) |
| Journal 1140/5100/5200/3100 ↔ derived | ✘ in 10/10 fuzz seeds (F-03) and on oversold sales (F-05) | numbers in F-03/F-05 (probe runs; not committed as assertions because they would fail) |
| Journal 1140 ↔ Σ(stock×avg_cost) | ✔ within 0.02 | F-03 |
| `products.stock_quantity` ↔ Σ `stock_movements` | ✔ all ops, strict stock | fuzz check |
| `documents.paid` ↔ Σ `document_payments` | ✔ | fuzz check |
| Contact outstanding (`SUM(documents.remaining)`, `database_helper.dart:3230`) ↔ journal 1130 by contact | Same source for live data; **legacy backfilled** entries have no `contact_id` (F-14) so per-contact journal balances cannot reconcile | |
| Customer advances (2130) in contact/statement balances | Statements read receipts directly (`customer_statement_service.dart:54,300,335`); no netting against invoices in `getContactOutstanding` | [partially verified] |

## 5. Test gaps

Existing (verified present): journal writer/parity/backfill/reconciliation, period lock, payment lifecycle & cancellation, FIFO allocation, costing/historical costing, invariants (units/wholesale, backbone, cancel-paid), guards (architecture, edit, single stock writer, access, snackbar, single currency), backup/restore/encryption, migrations v25–29 + product image + journal, licence, RBAC/privilege escalation.

Missing:
- Reverse/cancel with **colliding ids** and edit-after-cancelled-receipt (added now: F-01, F-01b).
- Randomised op-sequence parity (added now: 3 seeds, strict base accounts). Still missing: assertion on cost accounts 1140/5100/5200/3100 (blocked by F-03 decision) and a non-strict (oversell) variant (F-05).
- Parity for 1140/5100/5200/3100 (excluded from INV-18).
- Non-finite input validation (F-08); reason-vs-sign adjustment (F-12).
- Migrations v30 (security triggers) and v31: no dedicated test found.
- Audit-log assertion for period-lock changes (F-07); RBAC on contact auto-creation (F-11).
- Hard-delete of issued documents (F-06 behaviour is untested/undefined).
- UI: no widget tests for invoice/purchase/voucher happy paths with Arabic digits; `test_live/` contains only `activation_live_test.dart`.

## 6. Remaining risks after the P0 fixes

- **Existing installs may already carry a drifted journal** from F-01/F-01b (fixes are forward-only; no data repair was written). `JournalReconciliationService`/`verifyParity` should flag it; a re-derive-from-documents repair (backfill) is the safe remedy but was **not** built or run here. Reports are unaffected unless `journal_reports_enabled` is on.
- The fix relies on memo prefixes (`Settlement for …`, `Payment on …`) to tell upfront from standalone payment entries; they have been unchanged since the journal was introduced (git `6b044d4`), but a future memo change would break reversal. A dedicated `source_type`/column is the durable fix (R1).
- Open P1s F-02…F-12 are untouched; F-03/F-05 mean journal-based reports would differ from today's reports on cost of sales.
- Full test suite was **not** run (device limits); only the files listed in the final run below, one at a time.

## 7. Not audited / limits

Licensing/activation internals, Google Drive flow, PDF rendering, CSV import details, analytics, and screen-level layout were **not** exercised (static skim only, no app run by design). UI findings are from reading code, not from rendering.


## 8. Status after Stage 1 (updated 2026-12)

| ID | Status | Where |
|---|---|---|
| F-01, F-01b | FIXED | journal_writer.dart (ownership rules, upfront re-post), tests audit_p0_* + journal_fuzz_parity |
| F-02 | FIXED | any journal posting failure aborts the transaction (S1-01) |
| F-03 | FIXED | journal is the source of truth for COGS/inventory; derived ledger uses recorded costs; fuzz asserts all accounts (S1-10/11/15) |
| F-04 | FIXED | every stock_quantity write goes through StockLedger; guard test (S1-08). average_cost-only write in the purchase price-change branch remains direct |
| F-05 | FIXED (partly) | oversold lines costed provisionally (provisional_unit_cost, v36); stock-inflation bug on cancel/edit of oversold invoices fixed. NOT done: re-costing when the next purchase arrives |
| F-06 | FIXED | hard delete only for drafts/quotations/custom (S1-02) |
| F-07 | FIXED | period_lock_changed audit event (S1-03) |
| F-08 | FIXED | MoneyUtils.requireValid at every boundary (S1-04) |
| F-09 | OPEN | single 1120 account for wallets (roadmap S3-03) |
| F-10 | OPEN | pagination/performance (roadmap S4-01) |
| F-11 | FIXED | contactsManage on auto-created contacts (S1-05) |
| F-12 | FIXED | adjustStock reason/sign validation (S1-06) |
| F-13 | FIXED | zero minor-unit drift on all accounts in fuzz (S1-15) |
| F-14 | FIXED | backfill keeps contact_id; explicit 5900 rounding account (S1-12) |
| F-15 | OPEN | numbering format/reset |
| F-16 | FIXED (money/journal/backup paths) | S1-17; remaining empty catches are best-effort cleanup (listed in PROGRESS.md) |
| F-17, F-18 | FIXED | l10n + FormatUtils + guard test (S1-18) |
| F-19, F-20, F-22 | OPEN | UI consistency, lazy lists, god objects (roadmap S4-01, S4-02) |
| F-21 | FIXED | accounting tools hub (S3-15) |
| F-23 | FIXED | standalone recordPayment removed; settlement_kind marker (S1-07) |
| New | FIXED | journal repair tool (S1-13); derived-vs-journal diff report + switch prompt (S1-14); payment reference (S1-16) |

Independent agent reviews of the Stage 1 work found and led to fixes of: 1 P0 (repair tool vs legacy standalone payments), several P1/P2 (see PROGRESS.md S1-R1/S1-R2).

## 9. Status after Stage 2 (updated 2026-12)

Schema v39 → v48, all additive and idempotent, each with a seeded-old-DB migration test. Details per task in `docs/PROGRESS.md` and `docs/DECISIONS.md` (D-S2-xx).

| Capability | Status | Notes |
|---|---|---|
| Sales/purchase returns, credit/debit notes (S2-01..03, R1..R3) | DONE | posting + derived ledger + repair + fuzz (zero drift) |
| Credit limits (S2-04) | DONE | warn/block + audited override |
| Expense categories (S2-05) | DONE | reporting only (6100) |
| Customer deposits applied to invoices (S2-06, R4) | DONE | Dr 2130 / Cr 1130, timeline check |
| Supplier statements (S2-07) | DONE | gap: unallocated supplier payment shown as payment (6100) |
| Cash shifts (S2-08) | DONE | gap: back-dated documents outside the window (S2-R5) |
| Stocktake maker/checker (S2-09) | DONE | opt-in |
| Business alerts (S2-10) | DONE | local, no notifications; + overdue installments, due cheques |
| Thermal printing (S2-11) | PARTIAL | ESC/POS encoder + share raw file; Bluetooth transport BLOCKED (no plugin, needs device test) |
| Installments (S2-12) | DONE | schedule only; paid derived from invoice balance |
| Price/cost history (S2-13) | DONE | DB triggers, append-only |
| Post-dated cheques (S2-14) | DONE | clearing = normal payment flow |
| Net-of-returns reports (S2-15) | DONE behind flag | `returns_in_reports_enabled`, default OFF |

Feature flags / settings after Stage 2 (app_settings): `credit_limit_block` OFF, `require_open_shift` OFF, `stocktake_approval_required` OFF, `stocktake_self_approval` OFF, `returns_in_reports_enabled` OFF, `alert_<type>_enabled` ON (each), `alert_overdue_days` 30, `journal_reports_enabled` ON for fresh installs only (S1-14).

Guards run at every Stage 2 commit: units/wholesale + accounting backbone invariants, architecture, document-edit, single-stock-writer, swallowed-catch, hardcoded-text, screen-policy guards, journal fuzz parity (10 seeds). Not verified: real devices, printers, full test suite.

## 10. Status after Stage 3 (updated 2026-12)

Schema v50 → v60, all additive and idempotent, each with a seeded-old-DB test. Details in `docs/PROGRESS.md` and `docs/DECISIONS.md` (D-S3-xx).

| Capability | Status | Notes |
|---|---|---|
| Table-driven, editable chart of accounts (S3-01/02) | DONE | user accounts by code range; system rows locked |
| Account per payment method (S3-03) | DONE | effective-dated by record time |
| Bank/wallet reconciliation (S3-04, R2) | DONE | never writes the journal; changed items re-offered |
| General ledger drill-down (S3-05) | DONE | |
| Manual journal entries (S3-06, R2) | DONE | append-only reversal; rebuild-safe links |
| Owner drawings/contributions (S3-07) | DONE | 3200/3300 |
| Opening balances wizard (S3-08) | DONE | AR/AP as opening documents, money as one manual entry |
| Year-end closing (S3-09) | DONE | 3400 retained earnings; reverse latest only |
| VAT return (S3-10) | DONE | returns netted with the S2-15 flag |
| Statement of cash flows (S3-11) | DONE | direct method + indirect-lite |
| Fixed assets (S3-12) | DONE | straight line, monthly |
| Budgets (S3-13) | DONE | planning data only |
| Accountant export pack (S3-14) | DONE | CSV set |
| Settings IA (S3-15) | DONE | accounting tools hub |

New permissions (least privilege, granted once to roles holding a related permission): accounts.manage, accounts.reconcile, journal.manual, equity.record, accounts.opening_balances, accounting.year_end, assets.manage, budgets.manage. Settings: `system_account_conflicts` (diagnostic only).

Guards run at every Stage 3 commit: accounting backbone invariants, architecture, document-edit, single-stock-writer, swallowed-catch, hardcoded-text, screen-policy; journal fuzz parity (10 seeds, zero drift on all accounts, now with opening balances, a year-end closing and a fixed asset) at every posting change. Not verified: real devices, full test suite, PDF output of the new reports on device.

## 11. Status after Stage 4 (updated 2026-12)

Schema v61 → v66, all additive and idempotent with old-DB tests. Details in `docs/PROGRESS.md` and `docs/DECISIONS.md` (D-S4-xx); review fixes for the Stage 3 tail in D-S3-R3 (year-end closing now always locks the books).

| Capability | Status | Notes |
|---|---|---|
| Warehouses / transfers (S4-03) | DONE, flag OFF | default warehouse holds legacy stock; transfers net zero, no journal; availability per warehouse when ON |
| Batch / expiry (S4-04) | DONE (labels) | remaining derived FEFO; no batch choice on sale lines |
| FIFO costing (S4-05) | VIEW ONLY, flag OFF | books stay weighted average; FIFO COGS posting BLOCKED |
| Variants / bundles (S4-06) | DONE (definitions) | bundle sale does not deduct components (BLOCKED) |
| Attachments (S4-07) | DONE | files not in backups |
| Orders / DN / PO / GRN (S4-08) | DONE | separate table, convert to draft |
| Employees light (S4-09) | DONE | payments = expense vouchers |
| Multi-business (S4-10) | BLOCKED | design in `docs/SYNC_DESIGN.md` |
| Sync (S4-11) | DESIGN ONLY | `docs/SYNC_DESIGN.md` |
| Import helpers (S4-12) | DONE | contacts CSV |
| Labels / onboarding / forecast (S4-13) | DONE | |

New permissions: warehouses.manage (v61 grant from stock.adjust), employees.manage (sensitive, v66 grant from vouchers.create). New settings (default OFF): warehouses_enabled, fifo_costing_enabled.

Invariants: StockLedger remains the only stock writer (batches/bundles/FIFO never write stock; transfers go through it); journal untouched by every Stage 4 feature except employee payments, which use the standard voucher path. Guards (architecture, document-edit, single-stock-writer, swallowed-catch, hardcoded-text, screen-policy, units/wholesale and accounting-backbone invariants) and the journal fuzz parity (10 seeds) were run green during the stage. Not verified: real devices (none of the new screens were opened), full test suite, printing/attachments/file picker on device.
