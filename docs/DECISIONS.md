# Decisions

## D-S1-10 — The persisted journal is the single source of truth for COGS and inventory (2026-11-30)

**Decision.** Cost of goods sold and inventory valuation are defined by the costs *recorded at the time of each event* (document line `unit_cost`, stock-movement `unit_cost`, provisional cost for oversold lines), exactly the figures `PostingService` writes to the persisted journal. The derived ledger (`LedgerBuilder`) no longer replays running-average costs for sales/adjustments; it uses the recorded cost and only falls back to the running average for events that carry none (legacy data).

**Why.** Replaying averages made reports change retroactively after purchase edits/cancellations and disagree with the journal (audit F-03: 1140/5100/5200 differed in 10/10 fuzz seeds).

**Consequences.**
- Fuzz test `test/accounting/journal_fuzz_parity_test.dart` now asserts journal == derived on 1140/5100/5200/3100 (and all base accounts) with zero minor-unit tolerance, 10 seeds, strict and non-strict.
- Oversold lines: journal and derived both cost them at the product average at sale time, stored in `document_items.provisional_unit_cost` (v36, additive). The line's `unit_cost/total_cost` stay NULL so reports still flag the profit as unreliable. Units sold beyond stock are not "unexplained opening stock" in the derived ledger when the document was movement-tracked.
- A fully oversold invoice now records a zero-quantity `sales_invoice_oversold` marker movement so cancelling it can never take the legacy "restore item quantities" path (which used to inflate physical stock; fixed here).
- Not done: re-costing provisional lines when the next purchase arrives (estimate stands; book inventory may be below physical until the purchase is recorded).
- `JournalBackfillService.verifyParity` already compares every account; INV-18 documentation now lists all of them.

## D-S1-01 — Journal posting failures abort the transaction
A document never commits without its journal entries. A posting bug blocks the sale instead of silently skipping it.

## D-S1-04 — Validation at boundaries
`MoneyUtils.round/toMinorUnits` stay total (NaN/∞ → 0); `MoneyUtils.requireValid` (finite, |x| ≤ 1e12) is called at every money/quantity boundary.

## D-S2-01 — Returns foundation: no journal posting until S2-02 (2026-12-06)

**Decision.** `sales_return` / `purchase_return` are separate document types linked by the new additive `documents.original_document_id` and `document_items.original_item_id` (v39; `related_document_id` is NOT reused because receipts/quotations already overload it). Created only issued and unpaid (`paid = remaining = 0`) via `DocumentService.createReturn` → `DatabaseHelper.insertDocumentWithItems` → `_insertReturnTxn`. `PostingService` has an explicit no-op case for both types (no drafts); `LedgerBuilder` posts nothing either but counts return movements as explained stock (never "unexplained opening stock"), so journal == derived holds with zero drift.

**Why.** Posting rules (revenue/AR/AP/tax/COGS reversal and settlement) are S2-02; partial posting now would have to be re-done. No UI exists before S2-03, so no user can create a return in between.

**Consequences / gaps until S2-02/S2-03.**
- Stock moves via `StockLedger` at the original line cost (sales: line `unit_cost` → `provisional_unit_cost` → original sale movement cost; purchase: line unit cost per base unit) and updates the weighted average; book inventory (1140) does not reflect returns until S2-02.
- Return totals: proportional share of the original's discount/tax/total; the return that completes all lines takes the exact remainder.
- Cancel/edit/copy of a return and cancel/edit of an original with active returns are refused (`ReturnDocumentException`, localized via `AppLocalizations.returnErrorMessage`).
- Reports filter by explicit types, so returns are excluded from sales/purchase totals, aging and balances until S2-02/S2-03 net them.
- New permissions `sales.return` / `purchases.return` (sensitive); v39 grants them to every role already holding `sales.cancel` / `purchases.cancel`.

## D-S2-R1 — Return amounts and costs (review fixes, 2026-12-06)

- **Amounts:** each line's and the header's cumulative returned share is `round(original × returned / original)` in minor units (clamped to [0, original]); a return takes the difference to what earlier returns took. The header total keeps the original's identity (exclusive: sub − disc + tax; inclusive: sub − disc); legacy headers matching neither are shared proportionally. Amounts are never negative and the completing return lands exactly on the original.
- **Costs in:** a sales return enters through the same rule as a purchase (`_resolveIncomingAverage`, shared with the purchase path); at unknown cost it flags the product `cost_status = unknown`. The original sale cost comes from the line, else its provisional cost, else the sale movement paired with the line by insertion order (`ORDER BY id`).
- **Costs out:** a purchase return removes exactly the units the purchase added (`quantity`, as the purchase branch does) at the original unit cost; if that would leave a negative stock value the product cost is flagged unknown (average kept) rather than silently trusted.

## D-S2-02 — Returns posting rules (2026-12-06, supersedes the "no posting" part of D-S2-01)

- **Sales return** (`sales_return` entry): Dr 4100 net, Dr 2120 tax, Cr 1130 total; stock back (`return_cogs`): Dr 1140 / Cr 5100 per line at the cost recorded on the return line (original sale cost incl. provisional). Uncosted lines post no cost (explained quantity only in the derived ledger).
- **Purchase return** (`purchase_return` entry): Dr 2110 total, Cr 1140 / 6100 with the same stocked/expensed split as purchases (`_purchaseSplit`), Cr 1150 tax.
- **Settlement:** the return first reduces the original's open balance through a `return_credit` payment row on the original (receipt_document_id = return; original paid/remaining/status updated) — so AR/AP still equal open invoices/purchases. Any excess (original already paid) is refunded in money: return `paid` = refund, `payment_method` = refund method (default: the original's); posted as a `payment` entry with `settlement_kind = 'upfront'` keyed by the return id.
- **Derived ledger** mirrors all of this (returns count as linked settlements; their credit rows are never "own payments"), zero drift on every account (fuzz now interleaves returns/cancellations).
- **Cancel a return:** stock re-reversed via `StockLedger` (sales return cancel needs the stock on hand), `reversal` payment rows restore the original, journal reversed append-only (`reverseDocument`/repair ownership include `sales_return`, `purchase_return`, `return_cogs`). Cancelling/editing an original with active returns stays refused; editing/copying a return stays refused (S2-03).
- **Average on stock out at a specific cost** (purchase return, cancelled sales return): if the remaining value would go negative, the units leave at the current average (average unchanged, still known). Supersedes the D-S2-R1 "flag unknown" rule: flagging made every later sale uncosted, and for products with unknown cost the live journal (no COGS) and the derived ledger (average replay) already disagree (pre-existing gap, not changed here to avoid drifting historical backfilled journals).

## D-S2-04 — Credit limits (2026-12-06)

- `contacts.credit_limit` NULL = no limit, base currency (documents are single-currency). Open balance = SUM(remaining) of issued, non-cancelled invoices of the contact; returns already reduce it via `return_credit` rows. Unapplied advance receipts/deposits are NOT netted (conservative; S2-06).
- Checked in the DB transaction on the credit an invoice ADDS (new: remaining; edit: new − old remaining; draft issue: remaining), so edits adding no credit are never refused even when already over. Comparison in minor units.
- Default warn (allowed, audit `credit_limit_exceeded_warning`); block when `app_settings.credit_limit_block = 'true'`: `CreditLimitExceededException` unless `overrideCreditLimit` and `sales.override_credit_limit` (audit `credit_limit_override` with doc/limit/balance). No journal or stock effect.
- The limit is written only by `setContactCreditLimit` (`contacts.set_credit_limit`, audited); `Contact.toMap` omits it so ordinary contact saves cannot clear it. New permissions are not auto-granted by migration (owner/manager template only).

## D-S2-05 — Expense categories (2026-12-06)

- Category is reporting metadata on standalone expense vouchers (no supplier); supplier payments settle payables and are not expenses. Journal unchanged (Dr 6100); per-category accounts deferred to S3 chart of accounts.
- Seeds have stable `code`s; user categories have NULL code; hidden (inactive) categories stay in history and reports.

## D-S2-R3 — Returns UI review (2026-12-06)

- Cancelling a sales return after the product average fell below the return cost stays refused (posting a cost adjustment would need a new append-only entry type in posting, derived ledger, backfill and repair ownership); the refusal now has its own localized code telling the user to issue a new invoice instead. Shortfalls below half a minor unit are tolerated.
- `ScreenPolicy.requireAny` added for type-dependent screens.

## D-S2-R2 — Returns posting review fixes (2026-12-06)

- **Cash reports:** payment rows of returns (`return_credit` and their reversals, i.e. `receipt_document_id` = a return) are settlements, not money; every payments sum (period summary, payments report, cash flow by method, daily closing) excludes them via `DatabaseHelper.nonReturnPaymentSql`. Refunds are money: `sales_return.paid` is cash out and `purchase_return.paid` cash in, by the return's method. Credit rows and their reversals carry no method and no notes (no hardcoded English), so by-method totals net to zero on cancel.
- **Inventory vs stock value:** a purchase return whose units leave at the current average (removing them at original cost would leave a negative value, including when the last units leave) records that actual cost on the movement and the line; the journal credits 1140 only with that value and the rest of the line's allocated net to 5100 (the cost already went through cost of sales). Derived ledger mirrors (`PostingService.purchaseReturnCostBack`). Cancelling a sales return when the average fell below the return cost is refused (the journal reversal would take more out of 1140 than leaves stock) — adjust stock instead. Fuzz asserts 1140 ≥ 0 in strict seeds.
- **Refunds:** paying a refund requires `payments.record`; the default refund method is explicit cash (the UI always sends the chosen method).
- **Amounts after a cancelled return:** the header share follows the line totals actually taken (stored + this return), so `total = sub − disc (+ tax)` holds per return and the series still completes exactly.
- **Pre-S2-02 returns** (created by S2-01 code, no posting, no `return_credit` row): impossible in the field (no UI before S2-03, never released). Should one exist, repair would post it while the original's balance stays open (AR/AP reconciliation then flags it); handled manually. Not auto-migrated.
- **Net-of-returns sales/VAT/dashboard totals:** deferred to S2-15 (safer: existing report figures unchanged; returns currently appear in the journal-based statements, profit/VAT via the journal, and as their own documents).
- Customer statements show a return credit as a credit line with the return's number (type label "receipt"); refunds net to zero and are not listed. Cosmetic, left for S2-15.

## D-S2-06 — Applying customer deposits to invoices (2026-12-06)

- **What is a deposit.** Verified: unallocated customer receipts post Cr 2130 (`posting_service.dart` `_postReceipt`, derived `ledger.dart` `_receipt`); FIFO allocates a new receipt to open invoices all-or-nothing, so deposits exist only when the customer had no open invoices (or the receipt is linked to a cancelled/draft invoice). The unapplied balance per customer (`DatabaseHelper.getCustomerDepositBalance`) mirrors the derived rule minus applications net of reversals, base currency only.
- **Application.** A `document_payments` row `payment_origin = 'deposit_applied'`, `receipt_document_id` NULL, no method, on the invoice (paid/remaining/status updated) and an append-only journal entry `source_type = 'deposit_application'`, `source_id` = the payment row id, dated at the application date (now, or the invoice date if later): Dr 2130 / Cr 1130 with the invoice's contact. Up to min(deposit balance, remaining), in minor units.
- **Cancel.** A `deposit_reversal` row (negative, `reverses_payment_id`, v42 additive column) and `JournalWriter.reverseSourceEntries` (reversal at the original effective date, INV-15). `reverseDocument`/repair ownership deliberately do NOT match `deposit_application` (keyed by payment row id, distinct key space); an invoice edit keeps its applications; invoice upfront re-posting already treats these rows as non-upfront.
- **Invoice cancel** reverses its active applications first (deposit returns to the customer's balance); the refund audit amount excludes them. **Invoice edit** may not change the customer or the paid amount while applications are active. **Receipt cancel/edit and draft-invoice issue** are refused (`CustomerDepositException.depositInUse`) if the customer's deposit balance would go negative.
- **Reports.** Cash/payment reports exclude both origins (`nonReturnPaymentSql`); customer statement lists no line for them (the deposit receipt is already the credit). Credit-limit open balance = open invoices − unapplied deposits (clean: same base currency, same derived rule).
- **Permission** `sales.apply_deposit` (sensitive): accountant template + manager (all); enforced in `DatabaseHelper` and `DocumentService`; audit `customer_deposit_applied` / `customer_deposit_application_cancelled`.
- **Gaps.** Repair does not verify `deposit_application` entries themselves (parity/fuzz does). The cancel-paid-invoice dialog still shows the full paid amount (deposit part returns to the deposit balance, not cash). Supplier advances (receivable from supplier) are not covered.

## D-S2-07 — Supplier statements (2026-12-06)

- One generator for both parties: `CustomerStatementService.generateStatement(isSupplier:)` swaps invoice→purchase, payment_receipt→expense_voucher, sales_return→purchase_return; same model (`CustomerStatement.isSupplier`), dialog and PDF builder with supplier labels (title, party, total purchases, Credit (+)/Debit (−) columns, Purchase/Supplier Payment/Purchase Return rows, supplier signature). Balance = owed to the supplier (equals open purchases' remaining).
- Found while mirroring: the statement dialog called `generateStatement` without payment rows (legacy path), so S2-R3's return label never reached the screen/PDF and an S2-06 applied deposit was counted twice (test shows −100 vs 100). The dialog now loads rows via `CustomerStatementService.loadPayments` (same as `getStatementForContact`).
- Gating unchanged and shared (`CustomerStatementDialog.showGated`): advanced-reports entitlement; entry screens are already permission-gated (CustomerDetailScreen contacts.view, SupplierReportScreen reports.view_receivables).
- Gap: an unallocated supplier payment is shown as a payment (credit) on the statement although the journal books it to 6100 (no supplier-advance account; S3 chart of accounts).

## D-S2-08 — Cash shifts (2026-12-06)

- **Attribution.** A shift belongs to `opened_by` (`AccessContext.currentUserId`; the owner in single-user mode). Expected cash counts only money movements created by that user (`created_by`) whose date falls in `[opened_at, closed_at or now]`, base currency, method `cash` (NULL method treated as cash like the daily closing report). Sources follow `getPeriodSummary`: invoice/purchase payment rows (excluding return credits and deposit applications via `nonReturnPaymentSql`; receipt-cancel reversal rows net out), unlinked receipts/expense vouchers, return refunds (sales out, purchase in); cancelled/draft documents count nothing.
- **No posting.** The difference (counted − expected, rounded to currency digits) is reporting data frozen at close, audited (`cash_shift_closed` with all figures). No journal entry: an over/short account belongs to the S3 chart of accounts; the optional posting setting was deliberately not built.
- **One open shift per user** by service check and a partial unique index (`WHERE closed_at IS NULL`). Closing another user's shift needs `shifts.view_all` (supervisor); listing without it shows own shifts only.
- **POS link** only when `require_open_shift` = 'true' (default off): quick sales (`posSale: true`) without an open shift of the seller are refused inside the insert transaction (nothing written); with one, `documents.shift_id` is set. Other invoice paths are never affected.
- **Gaps.** Documents back-dated outside the shift window are not counted; a cancel by another user of a receipt in the shift books its reversal row to the canceller. Restoring a backup older than v43 keeps the current shifts.

## D-S2-09 — Stocktake maker/checker (2026-12-06)

- **Opt-in.** `app_settings.stocktake_approval_required = 'true'` turns it on (Financial Settings, settings.manage, audited); absent/false keeps the old one-step finalize unchanged.
- **Roles.** Maker = `stocktake.manage` (submit; counts then frozen). Checker = existing `stocktake.finalize` + `stock.adjust` (approve, or reject back to in_progress). No new permission: both are already seeded (inventory template, manager); adding one would have stripped finalize from existing custom roles.
- **Separation.** In multi-user mode the approver must not be `submitted_by` unless `stocktake_self_approval = 'true'`; single-user installs always may (only one user exists).
- **Stock.** Approval runs the same transaction body as finalize (`_finalizeStocktakeSession`): period lock, discrepancy applied onto live stock via `StockLedger.record` (INV-16), plus `approved_by/at` and audit `stocktake_approved`. Submit/reject touch no stock.
- **Also fixed:** `updateStocktakeItemCount` accepted counts for completed/cancelled sessions; now only in_progress/draft (StocktakeApprovalException.notActive).
- **Gap:** the maker can cancel a submitted session (no stock effect).

## D-S2-10 — Business alerts (2026-12-06)

- **Computed, not stored.** `BusinessAlertsService.compute()` queries the live DB each time (home load, alerts screen); nothing persisted but toggles (`alert_<type>_enabled`, default on) and `alert_overdue_days` (default 30), both `settings.manage` + audited.
- **Definitions.** Overdue = issued, non-cancelled invoice with remaining > 0 dated before today − N days (no due-date field exists). Low stock = active stocked product with `min_stock > 0` and stock ≤ min (out-of-stock items without a minimum are not alerted). Credit limit = open balance from `checkCreditLimit` (open invoices − unapplied deposits) above the limit in minor units. Shift left open = open shift opened before today (own; all with `shifts.view_all`). Books not closed = `books_closed_through` before last month's end while non-draft documents exist in the unclosed span up to it.
- **Permissions.** Each alert requires the permission of the data it reveals (receivables, products.view, contacts.view_balances, shifts.open, accounting.period_lock); the screen itself is public and shows only permitted alerts.
- **Notifications.** None: pubspec has no local-notification plugin and adding dependencies was out of scope.

## D-S2-R4 — Deposit application review fixes (2026-12-06)

- **Timeline.** The 2130 balance of a customer must be ≥ 0 at every date: receipts count from their document date, `deposit_applied`/`deposit_reversal` rows from theirs (`_assertDepositTimelineTxn`). Checked after each application (`exceeds_balance`) and inside `_assertDepositBalanceTxn` (receipt cancel/edit, draft issue → `deposit_in_use`). Data that already violates it (pre-fix) makes those later operations refuse until corrected.
- **Invoice date.** Editing an invoice with active applications may not move its date after the earliest application (`invoice_date_after_deposit`).
- **Draft-linked receipts.** Verified real: a receipt with `related_document_id` = a draft invoice is a deposit (journal 2130 and derived), but after issuing the draft the derived ledger treats it as settling the invoice while the journal and the invoice's paid amount do not (probe: 1130 derived 6000 vs journal 10000). No UI creates such receipts; the DB now refuses them and refuses issuing a draft that has one (`draft_invoice_receipt`; cancel the receipt, issue, then record the payment). Not added to the fuzz since the state can no longer be created.
- **Permissions (v45, once).** Existing roles get: `sales.apply_deposit` ← `sales.refund`; `sales.override_credit_limit` ← `sales.delete`; `contacts.set_credit_limit` ← `contacts.delete`; `expenses.manage_categories` ← `vouchers.create`; `shifts.open/close` ← `sales.create`; `shifts.view_all` ← `reports.view_financials` (mirrors the templates; manager role gets all). Not re-run on open, so later revocations stick. S2-09 added no permission.
- **UI.** `ApplyDepositDialog.eligible(invoice, baseCurrency:)`; prefill = min(balance, remaining) floored to the currency's minor units.

## D-S2-11 — Thermal printing via ESC/POS (2026-12-06)

- **No Bluetooth.** `pubspec.yaml` has no Bluetooth/serial plugin; adding an unverifiable native dependency was out of scope. Delivered: encoder + `PrinterTransport` abstraction; the app transport shares the raw `.bin` (`ShareFilePrinterTransport`). A Bluetooth transport only needs to implement `send(bytes)`. BLOCKED until a plugin is chosen and tested on a device.
- **Arabic.** Printer code pages for Arabic (CP864/CP720/vendor 1256) differ per model and none shapes letters, so Arabic receipts are printed as a raster (`GS v 0`) of the existing 80 mm thermal PDF (`PdfDocumentBuilder._buildThermal`, already shapes Arabic) rasterized by `Printing.raster` at the DPI that makes the 80 mm page exactly the paper's dots (576/384); 58 mm gets the 80 mm layout scaled. Receipts whose text is all printable ASCII use text mode (smaller, faster). Unknown characters are never sent raw (`?`).
- **Tested:** byte output of every command, raster packing/banding, threshold, scaling, content from a document, export orchestration with an injected rasterizer. **Not tested:** native rasterization on device, real printer output.

## D-S2-12 — Installment plans (2026-12-06)

- **Schedule, not ledger.** A plan stores only due dates and amounts. Paid per installment is derived: `allocated = clamp(plan.total_amount − invoice.remaining, 0, total)`, applied oldest first (`InstallmentScheduler.allocate`, same rule in SQL `InstallmentService.countOverdue`). Every settlement path already reduces `remaining` (receipts, FIFO, deposit applications, return credits), so no payment code or journal entry changed and nothing can drift. Stored `installments.status` is only `pending`/`cancelled`; paid/partial/overdue are computed.
- **Scope.** Issued, non-cancelled invoices with remaining > 0 in minor units of the document currency; plan total = remaining at creation (earlier payments are not part of it); first due date ≥ invoice date; 1..120 installments, monthly (day kept, clamped to month end) or weekly. One active plan per invoice (service check + partial unique index); cancelling a plan touches no money; a cancelled invoice shows its plan as cancelled and drops out of alerts.
- **No period lock.** Creating/cancelling a schedule changes no financial figure, so `books_closed_through` does not apply.
- **Permission** `installments.manage` (accountant template, manager); viewing follows the invoice screen; overdue list/alert needs `reports.view_receivables`. v46 grants it once to roles and user overrides holding `sales.apply_deposit` (`DatabaseHelper.grantPermissionLike`, also copies deny overrides).
- **Backup.** Exported; restore always clears current plans (they point at the documents being replaced), then inserts the backup's plans if present.
- **Gaps.** Editing the invoice total after a plan does not re-split (allocation clamps; cancel and re-create). No reminders/notifications. No widget test of the dialog/card.

## D-S2-13 — Price/cost history (2026-12-06)

- **Triggers, not call sites.** `products` prices/average cost are written from many places (product form, bulk pricing + UI undo, reference repricing batch, StockLedger, costing/repair services). SQLite AFTER UPDATE triggers (`trg_products_history_<field>`, `WHEN OLD IS NOT NEW`) record each change inside the same transaction, so a rolled-back change leaves no row and no writer can be missed. StockLedger is untouched (INV-16).
- **Context.** `price_history_context` (single row) holds source/reason/user while a known writer runs (`PriceHistoryService.withContext`, nestable, restored in `finally`, always inside the writer's transaction; cleared on open as a safety net). Without context, source is NULL and shown as "Automatic (stock/cost)".
- **Append-only.** UPDATE on `price_history` aborts; DELETE aborts unless the context is `restore` (backup restore replaces products, so it replaces their history). Insert of products records nothing (history starts at the first change).
- **Visibility.** sale/wholesale rows need `products.view`; purchase price and average cost need `products.view_cost` (filtered in the service).
- **Gaps.** Unit (product_units) prices not tracked; automatic rows have no user; list only (no chart).

## D-S2-14 — Post-dated cheques (2026-12-06)

- Pending cheques are memo only. Clearing calls the same payment code as receipts/FIFO (`recordPaymentInTxn` / `recordFifoPaymentInTxn`, no new posting rule) inside the cheque transaction, method `bank` (1120), reference = cheque number; the payment is dated at clearing time and the period lock applies. Clearing before the due date is refused; amounts above the open balance are refused (no unallocated advance).
- Bounce/cancel only from pending. A cheque bouncing after it was cleared is handled by cancelling its receipt/voucher (append-only reversal); ids are stored in `payment_document_ids`.
- Permission `cheques.manage` (sensitive; accountant, manager); clearing also needs `payments.record`. v48 grants it once from `vouchers.create` (roles + user overrides).

## D-S2-15 — Net-of-returns report totals (2026-12-06)

- Flag `returns_in_reports_enabled`, default OFF so existing users see unchanged figures; ON subtracts issued (non-cancelled) returns dated in the period from sales/purchases (dashboard, period summary) and from tax/discount/subtotal in the VAT report. Returns are dated on their own date (not the original invoice's). Product/customer profit reports and journal statements unchanged (the journal already includes returns).
- Flags after Stage 2: see `docs/AUDIT_REPORT.md` section 9.

## D-S2-R5 — Review fixes (2026-12-08)

- Shift window uses the wall-clock insert time (`recorded_at`, set by AFTER INSERT triggers so no writer is missed); pre-v49 rows fall back to the business date. Restore clears all current cash shifts (derived from replaced documents; the safety backup keeps them) and nulls stamps written during the restore.
- `ensureStage2Permissions` narrowed for DBs still below v45; DBs already past v45 keep what they got (automatic revocation could remove deliberate grants) — owners can revoke in the roles screen.
- Credit-limit alert cached 2 min per (db, user, max doc id, max payment id, sum of limits); an invoice edit that changes balances without new rows may show stale within the TTL.

## D-S3-01 — Table-driven chart of accounts (2026-12-09)

- The existing `accounts` table (since v25) is the chart; v50 only adds `parent` and `is_active` and guarantees every `Accounts.all` constant (is_system=1, names never overwritten). `Accounts.*` constants stay the immutable system codes/types; table rows add names and user accounts (`Accounts.setChart`, loaded by `LedgerService.load/buildDerived`). System account names stay the localized constants (l10n), user account names come from the table.
- `Account` equality is by code. Unknown codes in the persisted journal still fall back to 6100 (cannot happen: FK on journal_lines.account_code).

## D-S3-02 — Chart management rules (2026-12-09)

- Only `is_system=0` accounts are editable. Code = 4 digits inside its type's range (asset 1000-1999, liability 2000-2999, equity 3000-3999, revenue 4000-4999, expense 5000-6999); type never changes (bound to the code). Delete only when no journal line, child or payment-method mapping uses it; otherwise deactivate (history and balances unchanged).
- `accounts.manage` (sensitive): accountant + manager templates; v51 grants it to roles/overrides holding `accounting.period_lock` (least privilege).

## D-S3-03 — Account per payment method (2026-12-09)

- Effective-dated by wall-clock record time, not business date: a mapping change applies to documents whose `recorded_at` (S2-R5 insert trigger) is at or after the change; earlier documents (and all pre-v49 rows, NULL stamp) keep the legacy rule (cash 1110, others 1120) or the previous mapping. Posting (live, edit re-post, repair) and the derived ledger (reports, backfill, parity) resolve with the same rule, so no existing entry is rewritten (journal append-only, closed periods untouched) and parity stays exact. Editing an old document keeps its original account.
- Settlements from payment rows without a receipt use the owning document's stamp. Stamps are compared as text in the SQLite `localtime` format of the trigger (`DatabaseHelper.recordedAtNowSql`).
- Eligible accounts: active asset accounts except 1130/1140/1150. Requires `accounts.manage`. Restore replaces the history with the backup's (none in older backups = legacy) and re-syncs `payment_methods.account_code`; restore now clears only trigger-added stamps (by id) instead of everything newer than restore start minus 1 s.

## D-S2-R6 — Review fixes Stage 2 tail (2026-12-09)

- Shift window bounds are stamped with the same SQLite expression as `recorded_at` (`DatabaseHelper.recordedAtNowSql`), so a timezone difference between Dart and SQLite no longer drops or adds rows; display keeps the Dart times.
- A payment row whose amount is edited in place counts in the shift open at edit time (whole new amount); the previous shift is not reopened (its difference stays frozen).
- Installment plans: chose blocking total changes (cancel the plan, edit, re-plan) over automatic rescheduling (no silent change of a customer's agreed schedule).
- Price history: automatic average-cost moves are no longer stored (they happen on every purchase); manual/bulk/undo/rate changes still are. Existing rows kept.


## D-S3-04 — Bank / wallet reconciliation (2026-12-09)

- Reconciliation data lives only in `reconciliation_sessions` / `reconciliation_statement_lines` / `reconciliation_items` (v54); the journal is never written. One open session per account (partial unique index); an item (book transaction) clears once per account (unique key).
- A book transaction = the account's lines of one source (document / payment / manual entry) on one business day, netted (an append-only reversal on the original date cancels it). Key `kind:id:yyyy-mm-dd`, amounts in minor units, read from the same book as reports (journal when the report flag is ON, derived otherwise). Gap: switching the report flag can orphan ticks of legacy standalone payments (keyed by payment row id in the journal, by document in the derived ledger).
- Opening = previous finalized statement balance (first session: typed). Finalize only when statement closing == opening + ticked (exact minor units) and every ticked item still has its ticked amount; book balance and book-vs-statement difference are frozen for information. Reopen only the latest finalized session with no open/newer session. `accounts.reconcile` (sensitive; accountant template; v54 grant from `accounts.manage` holders). Backup/restore replaces the tables.

## D-S3-05 — General ledger drill-down (2026-12-09)

- Reuses `AccountingReports.generalLedger` (opening before the range, running balance) on the parent screen's book; adds a contact filter (persisted loader now reads `journal_lines.contact_id`) and link-through via `JournalEntry.linkedDocumentId` (null for stock adjustments / opening stock / deposit applications / manual entries and for legacy standalone payments, whose `source_id` is a payment row). Amount formatting goes through `FormatUtils` (`formatAmount`). Same permission as accounting reports (`reports.view_financials`).

## D-S3-06 — Manual journal entries (2026-12-09)

- Source of truth = `manual_journal_entries/lines` (v55), like documents for other entries. Posting writes the row and its journal entry (`source_type 'manual'`, `source_id` = row id, `JE-MAN-<id>`) in one transaction through `JournalWriter` (balanced minor units, period lock). The derived ledger appends the same entries (`LedgerInput.manualEntries`, base-currency books), so backfill / rebuild re-create them and parity stays exact; repair ignores them (not a document source). Chosen over "read manual entries from the journal" because a rebuild deletes the journal first.
- Append-only: correction = reversing row (`reverses_manual_id`, unique) dated at the original date, journal `reverses_entry_id` set; a reversal cannot be reversed; closed period refuses both.
- Lines: >= 2, each strictly debit xor credit, accounts active (user accounts allowed); subledger control accounts 1130/1140/2110/2130 refused (their balances must equal documents); VAT/equity/income/expense/cash allowed. Memo required. `journal.manual`: owner + accountant template only (manager template excluded, no grant to custom roles). Found+fixed: `backfillIfNeeded` treated a database holding only manual entries as empty.

## D-S3-07 — Owner equity (2026-12-09)

- System accounts 3200 Owner drawings / 3300 Capital contributions (equity, in `Accounts.all`, seeded v56; an existing user row with those codes is kept with its name and made system, like S3-01). Vouchers stay normal documents: `documents.equity_kind` = 'drawing' on a standalone expense voucher (Dr 3200 / Cr money) or 'contribution' on a standalone receipt (Dr money / Cr 3300); same rule in `PostingService` and `LedgerBuilder`, so parity holds. Only without contact / linked document / category, base currency; `equity.record` (owner + accountant template) on top of `vouchers.create`.
- Correction = cancel (append-only reversal) and re-record; editing an equity voucher is refused. Drawings are excluded from expense-category totals and from "expense vouchers" in the daily closing, but still count as cash out (payments, shifts, disbursements). Balance sheet shows 3200/3300 balances and the period's contributions/drawings.

## D-S3-R1 — Review fixes chart / payment accounts (2026-12-09)

- An account that appears in `payment_method_account_history` cannot be deleted (it still resolves documents recorded while mapped); deactivation stays allowed (resolution ignores the active flag). Deleting an unused custom payment method also deletes its mapping history (audited), so a method re-created with the same key starts on the legacy account. History rows pointing at an unknown account fall back to the method's legacy account with a logged warning (never throw while loading reports or posting).
- A method-only edit of an issued invoice/purchase with exactly one upfront payment row rewrites that row's method in the same transaction (journal re-post and derived ledger then use the same account); with several upfront rows, legacy unclassified rows or a discrepant ledger the method change is refused. Fuzz edits now switch methods (drift reproduced without the fix: seeds 7 and 9).
- A draft gets `recorded_at` re-stamped when it is issued (issue action or edit), before posting, so its money account follows the mapping in force at issue time (and its shift window).
- Checked, unchanged: `setAccount` no-op check already re-syncs `account_code` from the history first (test added); `verifyParity` on an unknown journal account code raises a StateError naming the code, which `checkParityStatus` reports as a mismatch (flag, no crash). Payment-row re-stamps do not move accounts (upfront settlements resolve by the document's stamp). Pre-v53 shifts keep the Dart-time fallback (D-S2-R6).

## D-S3-08 — Opening balances (2026-12-12)

- Customer/supplier opening balances are documents, not journal-only entries: an issued `invoice` (customer) or `purchase` (supplier) with `equity_kind = 'opening'`, no lines/tax/discount/payment, numbered OB-C-/OB-S- (invoice/purchase sequences untouched). `PostingService` and `LedgerBuilder` post them Dr 1130 / Cr 3100 and Dr 3100 / Cr 2110, so parity holds and contact balances, statements, aging, FIFO/linked payments, the 1130/2110 reconciliation and credit limits treat them as open items. Journal-only was rejected: 1130/2110 must equal open documents and aging/statements read documents. Sales, purchase, daily-closing and VAT totals exclude them (`DatabaseHelper.notOpeningSql`); credit limit is not enforced on them (the debt already exists).
- Cash/bank/wallet balances: one manual entry `kind = 'opening'` (Dr each money account, credit balances allowed, net to 3100) written through the S3-06 mechanism (derived ledger/backfill include it). Opening inventory stays the existing per-product opening stock (wizard shows count/value).
- One transaction for the whole wizard; once per contact / money account while active (correction = cancel the document or reverse the entry, append-only); period lock on the opening date; `accounts.opening_balances` (accountant template, v57 grant from `accounting.period_lock`), audited `opening_balances_posted`.

## D-S3-09 — Year-end closing (2026-12-12)

- New system account 3400 Retained earnings (v58). A closing is one manual-journal row `kind = 'closing'` (journal `source_type 'closing'`, `JE-CLS-<id>`, `EntrySource.yearEndClosing`) dated at the fiscal year end: every revenue/expense account with a balance up to the end of that day (by account type, user accounts included, read from the reports' book) is brought to zero against 3400. Being a manual-entry row, the derived ledger, backfill and rebuild re-create it, so parity holds.
- `AccountingReports.incomeStatement` ignores closing entries, so the closed year still shows its profit; later periods start at zero and the balance sheet shows the result in 3400 (retained earnings line = unclosed result only).
- A new closing must be dated after the latest active closing; only the latest active closing can be reversed (flipped entry, same date, refused when locked). "Lock books" sets `books_closed_through` in the same transaction (needs `accounting.period_lock` too). `accounting.year_end`: accountant template, v58 grant from `accounting.period_lock`. Closing rows are hidden from the manual-journal screen and cannot be reversed there.

## D-S3-10 — VAT return (2026-12-12)

- Built from the same book as the accounting reports (journal when switched, derived otherwise) on 2120/1150, classified by entry source: invoices = output, purchases = input, credit/debit notes = return adjustments, anything else (manual entries such as a VAT payment, repairs) = other adjustments. Returns are always listed but netted into the payable only when `returns_in_reports_enabled` is ON (same rule as the VAT report); the book movement line always includes them, so the difference is visible. Gate: `reports.view_financials` like the tax report.

## D-S3-11 — Statement of cash flows (2026-12-12)

- Direct method from the reports' book. Cash accounts = 1110, 1120 and every account a payment method maps or mapped to (history included). Only entries with a cash line count; each is split over its non-cash lines (credit - debit = cash brought in): 1130/2130/revenue = customers, 2110/1140 = suppliers, expense accounts = expenses, 2120/1150 = taxes, other assets = investing, equity and other liabilities = financing, 3100 = opening balances entered (own line). Entries made only of cash lines (transfers) are skipped. Opening cash + net change = closing cash is checked exactly (warning shown otherwise). Indirect-lite: net profit and "non-cash items and working capital" = operating cash - net profit.

## D-S3-R2 — Review fixes manual journal / equity / reconciliation (2026-12-12)

- Manual/closing reversals find the original's journal entry by its stable key (`source_type` manual/closing + `source_id`, not reversing), never by the stored id; a journal rebuild re-links rebuilt reversals and refreshes `manual_journal_entries.journal_entry_id`.
- Income statement: user revenue accounts count as other income, user expense accounts as operating expenses (net profit = balance-sheet earnings). Persisted loader keeps unknown account codes with their range type instead of folding them into 6100.
- System codes added after user accounts existed (3200/3300/3400) never take over a user's row (name, user status, active flag kept); the clash is stored in `app_settings.system_account_conflicts`. Postings to that code still land on it (same type), so the user should rename their account to make its purpose clear. Dev DBs that already ran v56 keep the earlier takeover (unreleased build).
- Cancelling an owner drawing/contribution needs `equity.record`, an opening balance `accounts.opening_balances` (DB layer). Equity/opening document errors are coded (`EquityDocumentException`, a StateError) and localized; their Edit action is hidden. Reversal memos keep the original memo (the list labels reversals). Daily closing shows drawings/contributions on their own lines.
- Reconciliation: an item edited or cancelled after it was cleared in a finalized session is offered again for the difference (key `base~<current amount>`, cancelled = `base~0`); a manual entry and its reversal net to nothing (keyed by the original id).

## D-S3-12 — Fixed assets (2026-12-12)

- Register tables `fixed_assets` / `fixed_asset_depreciation` (v59); every posting is a manual-journal row (`kind asset_purchase/asset_depreciation/asset_disposal/asset_void`) written through `ManualJournalService.writeInTxn`, so JournalWriter enforces balance/period lock and the derived ledger/backfill/rebuild include them (parity). These entries cannot be reversed from the manual-journal screen (the register would diverge); correction = void (before any depreciation) or disposal.
- Straight line, full-month convention (acquisition month counts), monthly share floor(D*(i+1)/L) - floor(D*i/L) minor units (exact total), dated at month end; a month in a closed period is caught up on the first open day. Disposal catches up through its date, then Dr proceeds / Dr 1590 / Cr 1500, gain to 4900, loss to 6300. Accounts 1500/1590/6300 seeded INSERT OR IGNORE (a user's own row with those codes is kept, D-S3-R2). `assets.manage` (accountant; v59 grant from `journal.manual`). Cash flow: an entry touching a non-cash asset is investing as a whole.

## D-S3-13 — Budgets (2026-12-12)

- `budget_lines` (year, account, month, minor units; unique) for revenue/expense accounts; planning data, editable, never posted; each change audited with old/new totals. Actuals come from the reports' book without year-end closing entries (as the income statement). `budgets.manage` (accountant + manager templates; v60 grant from `accounts.manage`); viewing needs `reports.view_financials`. Restore replaces budgets with the backup's.

## D-S3-14 — Accountant export pack (2026-12-12)

- Eight CSV files (chart, journal lines, trial balance, income statement, balance sheet, customer/supplier balances, VAT return) from the reports' book for a period, shared together with SharePlus (no archive package in pubspec, so no zip). Amounts are raw numbers (dot decimal, no grouping) for import into spreadsheets/accounting software; labels localized. Needs `reports.view_financials` and `data.export_csv`; audited `accountant_export`.

## D-S3-15 — Accounting tools hub (2026-12-12)

- F-21: the accounting tools that were spread over Settings and the accounting tab are grouped in one hub (Setup / Daily work / Period end / Reports & export), reachable from Settings and the accounting accounts tab. Entries are filtered by their own permission; screens keep their own gates and service checks. The period-lock entry in Settings stays (frequent use).

## D-S4-01 — Documents list pagination (2026-12-12)

- `DatabaseHelper.getDocumentsPage` applies type, search (same rules as `searchDocuments`), unpaid-only and date range in SQL, ordered `date DESC, id DESC` (stable across pages), 50 rows per page; the list fetches the next page when its end is shown. The old whole-table loaders stay for other callers. Reports still build the whole book per open (journal/derived) — left for a later step (needs SQL aggregates or a cached book).

## D-S4-02 — Splitting large files (2026-12-12)

- Only moves with zero behaviour change: `part` files keep library privacy. Stage 3 strings live in `extension AccountingStrings on AppLocalizations` (same call sites, `_t` private); self-contained schema steps live as private top-level functions in `database_helper_schema.dart` with `DatabaseHelper.ensure*` delegating (tests and migrations keep calling the same names). Further slices (documents/payments/stock sections of DatabaseHelper, quick_sale_screen) need their own reviewed steps.

## D-S4-03 — Warehouses / branches (2026-12-12)

- One stock total per product stays authoritative (`products.stock_quantity`, journal untouched). Location is a tag: `stock_movements.warehouse_id` (NULL = default warehouse id 1, so all existing data is in it). Non-default on-hand = sum of its movements; default on-hand = total - all other warehouses. StockLedger tags each movement (explicit id, else the referenced document's `warehouse_id`).
- Transfer = two `transfer` movements (-q source, +q target) at the current average, one txn, period lock, `warehouses.manage`, audited, row in `stock_transfers`; ignored by the derived ledger and the average-cost replay (net zero).
- `warehouses_enabled` (default OFF, settings.manage, audited): ON = invoices / issuing drafts / edits / purchase returns / cancel of sales returns check availability in the document's warehouse (inside `_assertSaleStockAvailable`, INV-1). The warehouse of an issued document cannot change; returns copy the original's.

## D-S3-R3 — Review fixes Stage 3 tail (2026-12-12)

- Year-end closing always sets `books_closed_through` to the year end in the same transaction (needs `accounting.period_lock` as well; the year-end grant came from that permission). Every existing period-lock check (documents, payments, manual entries, asset catch-up) therefore refuses postings into a closed year. Reversing a closing needs the period reopened first (audited lock change). Chosen over a second "closed year" check at every posting site (one lock, one rule).
- Accountant export VAT file carries raw numbers like the other CSVs (`VatReturnService.rawRows`); the screen keeps formatted figures.
- Restore re-runs `ensureFixedAssets` (older backups lack 1500/1590/6300); opening money balances refuse 1500/1590 (register accounts); the documents page filters dates by calendar day (`substr(date,1,10)`).

## D-S4-04 — Batches / expiry (2026-12-12)

- Batches are labels on received quantities (`stock_batches`, optional per product, `stock.adjust`, audited, void instead of delete). StockLedger stays the only stock writer: no per-batch movements. Remaining per batch is derived: on-hand is spread from the latest-expiring batch backwards (stock is assumed to leave unlabelled first, then earliest expiry first); batches without expiry are kept longest. Picking a batch on a sale line is a later step (it needs per-batch movements through StockLedger and edit deltas).

## D-S4-05 — FIFO costing option (2026-12-12)

- Weighted average remains the costing method of the books. `fifo_costing_enabled` (default OFF, settings.manage, audited) only shows a FIFO valuation rebuilt from `stock_movements` (ordered by business date then id, recorded unit costs, outflows consume oldest layers, transfers skipped) next to the book value; rows are flagged unreliable when a cost is missing, stock went negative on the way, or movements do not add up to the book quantity (legacy). Parity story: the journal and the derived ledger never see FIFO, so INV-18 is unaffected by construction. FIFO COGS posting is BLOCKED (needs per-sale layer consumption at posting, mirrored in the derived ledger/backfill/repair, and device testing).

## D-S4-06 — Variants and bundles (2026-12-12)

- A variant is an ordinary product (own price, stock, barcode) with `parent_product_id` + `variant_label` (one level), so every stock/price/posting rule applies unchanged. A bundle is a product with a component list (`product_bundle_items`, stocked components, no nesting); availability = min(component stock / quantity). Selling a bundle does not deduct components yet: that needs component movements through StockLedger, COGS of components and edit-delta handling (blocked for device testing).

## D-S4-07 — Document attachments (2026-12-12)

- Files are copied into the app documents folder per document (sanitized name, 10 MB cap, file removed if the row cannot be written); rows in `document_attachments`; list needs the document type's view permission, add/remove its create permission; removal is a soft delete (row + audit kept, file deleted). Attachments never change figures, so the period lock does not apply. Backups carry rows only; files stay on the device (gap).

## D-S4-08 — Order documents (2026-12-12)

- Sales orders, delivery notes, purchase orders and goods receipts live in `order_documents`/`order_document_items`, never in `documents`, so no stock, journal, report or invariant path can see them. SO -> DN and PO -> GRN copy the lines; conversion creates a DRAFT invoice/purchase through `DocumentService.createDocument` with the stored snapshots (unit, factor, base quantity, pricing category); stock, pricing checks and posting happen only when the user issues that draft. Order number goes to the draft's notes (reference is reserved for financial documents).

## D-S4-09 — Employees (2026-12-12)

- Employee payments are standard expense vouchers (cash out, 6100, period lock, shifts, parity unchanged) plus an `employee_payments` link; totals exclude cancelled vouchers. Advances are expensed (no employee receivable account). `employees.manage` is sensitive (salaries), accountant template, v66 grant from `vouchers.create`.

## D-S4-10/11 — Multi-business and sync (2026-12-12)

- Design only (`docs/SYNC_DESIGN.md`). Multi-business BLOCKED: the safe option (one database file per business) changes start-up, backup naming and licensing and needs device testing.

## D-S4-12/13 — Import helpers, labels, onboarding, forecast (2026-12-12)

- Contacts import never overwrites: duplicates (name or phone, per type, against the file and the database) are skipped and counted; balances stay with the opening-balances wizard. Labels: one PDF page per label (50 x 30 mm, Code 128), printed through the system print dialog. Checklist steps are derived from data (no stored state). Forecast = net invoice sales (minus cancellations and sales returns) over the last 30 days; read-only.

## D-L10N-AR — Arabic language unification (2026-12-12)

- Reference: `docs/GLOSSARY_AR.md` (one term per concept, AR + EN). Text-only changes: no key renames, no logic, no DB seeds (chart-of-accounts names and seeded expense categories/payment methods stay as stored; their display getters in l10n keep the accounting names).
- Cancelled status is written «ملغى» (correct form of مُلغًى), not «ملغي»; feminine/plural «ملغاة» unchanged.
- Money in = «إيصال دفع» everywhere (was mixed with «سند قبض»); money out = «سند مصروف» (was mixed with «سند صرف»).
- Status of payment = «مدفوع / مدفوع جزئياً / غير مدفوع» (installment and report labels used «مسدد»).
- Receivable/payable outside the chart of accounts: «المستحق لك» / «المستحق عليك» (replaces «مديونية»، «ديون … (مستحقات/التزامات)»). Chart-of-accounts names (ذمم مدينة/دائنة) kept: accountants expect them and they mirror DB rows.
- Inactive state = «غير نشط»; action = «تعطيل/تفعيل» (replaces «موقوف/إيقاف»).
- Business alerts screen renamed «تنبيهات العمل» so it no longer shares the title «التنبيهات» with the announcements inbox.
- Counted nouns: where a string took a bare count before a singular noun («5 فاتورة») it now uses either `_plural` or the label form «النص: 5». No new helper.
- Pro subscription/price strings and the activation/compliance copy are left untouched (Play compliance).

## D-UX-1 — UX implementation batches (2026-12-12)

- Base: `ux/home-polish` branches off `origin/l10n/arabic-unify` (new strings follow docs/GLOSSARY_AR.md and avoid l10n conflicts), then `git merge --no-ff origin/ux/review` brings in the UX docs. Later batches stack: `ux/less-typing` off `ux/home-polish`, and so on. Nothing is merged to main.
- New UX strings live in a separate part file `lib/localization/app_localizations_ux.dart` (extension `UxStrings`), so batches do not churn the 5k-line main file.
- Phase 0.2, system memos: stored journal memos stay in English for every entry, new and old. Reason: they are not pure display text: SQL in journal_writer / journal_repair_service matches `memo LIKE 'Settlement for %'` / `'Payment on %'`, and reversals copy the original memo. Localizing at write time would make the stored text depend on the phone language and break those matches. Instead `AppLocalizations.systemMemo(raw)` translates the known English templates at display time (manual-journal list: opening balances, year-end closing, fixed asset register/depreciation/disposal, reversals; deposit and payment-reversal templates are mapped too though not shown on any screen today). Unknown text (user memos) is shown as typed. No DB rewrite; no journal hashing exists (checked). A test pins each template to its writer source so a wording change there fails CI.
- Employee payment voucher notes are document notes (pure display, shown on detail and PDF; `employee_payments.kind` keeps the key): new payments store the kind in the app language (`kindLabel` from the screen); old rows whose notes are exactly `salary|advance|commission [YYYY-MM]` are translated at display on expense vouchers only.
- Phase 1 (home): «فاتورة جديدة» became an extended FAB (gated by `sales.create`, same `InvoiceScreen` route) and the scroll view keeps 88 dp bottom room so it never covers the last card; the old tonal invoice button left the top row, which now holds Quick sale + Other document side by side (one row less). The empty-state "new invoice" action follows the same gate.
- Phase 1 (home): the app-bar bell stays the announcements inbox (unread count, D-L10N-AR keeps the two apart); the business-alerts count moved onto the bell icon of the «تنبيهات العمل» card (Badge), replacing the trailing count bubble.
- Phase 1 (home): «صادر» status chip uses the theme primary colour instead of the fixed info blue (StatusBadge, so every list changes the same way).
- Phase 1 (home): counts in the inventory card use `_plural`; the 100+ form uses the label form «منتجات تتم متابعة مخزونها: 120» because the glossary guard rejects «100 منتج» (no guard change). Low/out-of-stock badges use the label form «نفد المخزون: 3».
- Widget tests that touch SQLite inside `testWidgets` must wrap DB calls in `tester.runAsync` (otherwise the test hangs at "loading"); they do run locally in this worktree once build/native_assets and .dart_tool/native_assets are copied from waraqatak-main.
- Batch 1 X-01: the initial payment method is last-used-on-this-screen (per user, SharedPreferences key `ux_last_payment_method.<screen>.<userId>`) → method marked default → first enabled. Last-used wins over the default because it is the user's own explicit choice on that screen; it is stored only after the save succeeded and ignored once that method is disabled. Posting is unchanged (the chosen key goes through the same DocumentService calls). purchase_screen.dart is not dart-formatted at base; the change was written in its style to avoid churn.
- Batch 1 X-04: inline add lives in the shared ContactAutocompleteField, so every form using it (invoice, purchase, quotation, voucher, custom doc, edit document, POS) gets it; the row shows only with `contacts.manage` and when no contact has exactly the typed name. The minimal dialog stores name + phone only (type from the field); full details stay in the contact form. Suggestions exclude inactive contacts and cancelled documents.
- Batch 1 P-02: POS search autofocus/refocus-after-sale only on wide screens (>= 600 dp, scanner counters); on phones the keyboard would cover the product grid, so focus is kept only after a submitted code. The "keep keyboard closed" (TextInputType.none) setting was not added.
- 2026-12-13 stack housekeeping: the ux_contact_picker_test CI-wait fix stays only on ux/accounting-clarity (the stack is linear; cherry-picking onto ux/less-typing/ux/tablet would fork history and those heads are already CI-green). Remaining less-typing items are commits on the stack head tagged `(less-typing)`.
- Batch 1 C-03: reminder uses the base-currency balance only (legacy foreign-currency balances stay in the statement); same text as the aging report.
- Batch 1 PR-02: digits-only text of 6+ characters is treated as a barcode, anything else as the product name. The item picker's add row is shown only when the search returns nothing (exact-name duplicates are left to the product form's own checks).
- Batch 1 PR-01: quick add hides fields rather than removing them; hidden fields keep the defaults a user who never touched them would have saved, so the saved product is the same. «حفظ وإضافة آخر» replaces the route (the first id is returned to the caller, e.g. POS adds the first product).
- Batch 2 D-02: master-detail from 840 dp of body width (Breakpoints.masterDetail), not 600: the detail pane needs ~460 dp beside a 380 dp list; between 600 and 840 the list is pushed as on phones (POS two-pane stays at 600, its cart is narrower). Products are not master-detail: a product tap opens the edit form, which pops its route on save/delete; putting it in a pane would need those flows rewired (left for later).
- Batch 2 AC-04: Undo after deleting a statement line re-adds a line with the same date, amount and reference (new id). Statement lines are user-entered bank data, not journal rows, and the session must still be open (service enforces it), so no ledger effect.
- Batch 3 X-06: the effect line reads the persisted journal with JournalWriter.reverseDocument's ownership rules and includes reversal entries, so it is the document's current net effect (a cancelled document shows no line). Read-only; amounts in base currency.
- Batch 3 X-07: plain wording is display-only on the statements tabs; PDF/CSV exports keep the textbook titles (they go to accountants). Default: terms shown only for the accountant template role; a per-user toggle on the screen.
- Batch 3 X-08: inline errors keep the old save-time checks as a safety net; the invoice also scrolls to the customer field.
- 2026-12-13 ux/polish: branch off the accounting-clarity head; remaining accounting-clarity items land on ux/polish as commits tagged `(accounting-clarity)` to keep one linear stack (same rule as the less-typing leftovers).
- X-09: the backup alert needs at least one document (a fresh install is not nagged) and uses BackupService.getLastBackupTime (local or Drive backup timestamp); 7 days like the Settings tile.
- U-02: the role summary reads three permissions only (sales.create; payments.record or vouchers.create; reports.view_financials) — a hint, not the full list (the overrides sheet has that).
- Files reformatted when touched (dart format): customers_screen, user_form_screen, stocktake_history_screen (formatter churn only).

## D-FIX-SHARE — Share always sends a PDF (2026-12-12)

- Root cause: the S2-11 overflow item "إيصال للطابعة الحرارية" opened the paper-width dialog and pushed raw ESC/POS bytes (`<NO>_escpos_mm80.bin`) through the system share sheet, so to the user it was indistinguishable from Share. The Share icon itself already built a PDF, but via in-memory `XFile.fromData` + name override.
- Every PDF share (documents of all types, quick-sale receipt, customer statement, reports) now goes through `PdfService._sharePdfBytes` -> `PdfShareFile.write`: writes `<temp>/shared_pdf/<DOC-NUMBER>.pdf`, shares `XFile(path, mimeType: application/pdf)`. `PdfShareFile.assertSharable` rejects any name that is not `.pdf`, contains `escpos`/`.bin`, or bytes without the `%PDF` header (runtime guard); `test/guards/share_pdf_guard_test.dart` is the source guard.
- Share keeps the existing page size rule (explicit size, else the user's default print size, default A4); the quick-sale receipt keeps its 80 mm receipt-style PDF. No paper-width dialog on Share.
- The ESC/POS item stays as an explicit overflow action, relabelled "ملف خام للطابعة الحرارية" / "Thermal printer file (ESC/POS)"; its dialog title is «عرض الورق» / "Paper width" (GLOSSARY_AR.md is not on main). Print (system print dialog) is unchanged.
- Merge note (2026-12-13, release/merge-all): GLOSSARY_AR.md is now on main; it has no printer-file term and reserves «إيصال» for «إيصال دفع», so the new labels («ملف خام للطابعة الحرارية», «عرض الورق») stand and agree with it.
- Backup and attachment shares use real file paths whose extension gives share_plus the MIME type; left unchanged.

## D-CI-1 CI runs tests only (2026-12-14)
Owner decision: push/PR CI (`ci.yml`) runs analyze + tests only. The APK/AAB build job runs only on manual dispatch; official builds stay in `release.yml` (tag `v*`). Merges to main wait for "Analyze & Test" only. Also: DB work split — Codex (cx2) may do guard fixes, safety-net tests, verbatim migration moves, read-only query extraction; Claude does all document/payment/stock/journal write-path work and reviews every Codex diff.

## D-DBPLAN-1 — Freeze the database boundary before moving code (2026-12-14)

Use the corrected sequence in DB_REFACTOR_PLAN_REVIEW.md. The baseline is cd59fa7, schema 66. The guard reader follows resolved parts and also scans independent database files. It tracks issuance and delta context separately for each delegate. Keep exemptions at individual calls for legacy writes and at enclosing method plus source fingerprint for empty catches. The existing average-cost writes in migration, costing and edit code remain visible as exceptions. A future cleanup needs a separate accounting review. The reader is a structural source check and cannot resolve arbitrary dynamic dispatch or generated SQL.

The historical fixtures come from running the creation and seed methods extracted from lib/database/database_helper.dart at 28b4ccb (v24), c60ddc4 (v25) and bcf5142 (v28) in isolated FFI databases. The dumps preserve user_version, sqlite_master DDL in creation order and seed rows. The test adds the same synthetic contact, product and opening movement before upgrade on each path. Only fresh v66 uses the current creator. Keep the older partial migration tests for their original scopes.

The schema golden stores a fresh baseline, exact overrides common to the three upgrades, then exact overrides per starting version. ALTER TABLE appends columns and changes physical column IDs in index metadata. Historical journal and reference table DDL also has different formatting and column placement. Column definitions, key order and constraints are checked. The v57 and v58 grants copied from accounting.period_lock give role-template-manager two additional permissions on all three upgrades, accounts.opening_balances and accounting.year_end. Fresh v66 lacks both. Freeze this discrepancy for refactor detection. Review permission policy separately before changing either path. The post-open settings snapshot includes the receivables migration marker.

Keep SQL and bound values strict. Capture actual reads through sqflite's logging factory and report planner differences with SQLite versions. These small synthetic cases establish query shape only. Device performance requires separate measurement.

## D-DBPLAN-2 — Assert index names, not planner text (2026-12-14)
EXPLAIN QUERY PLAN wording varies by SQLite release, for example bloom filters, temp b-trees, subquery numbering and COVERING. The query-plan golden still pins SQL, bindings and case coverage exactly. A required index list for the heaviest reads is asserted on every build. Other planner differences are reported for review. Upgrade overrides in the schema golden must also pass a semantic parity check against fresh v66, so a frozen override cannot hide a real divergence.
- Waraqatak checkpoint made on new branch feat/analytics-sdk (tree was dirty on main) — keeps main untouched.
- Waraqatak checkpoint made on new branch feat/analytics-sdk (tree was dirty on main) — keeps main untouched.
- Analytics was already integrated (consent-gated, allowlisted); review result: kept architecture, upgraded vendored SDK to 1.3.0, added first_open+Play referrer, trial_started, feature_used, feature_gate_shown (neutral name; paywall_viewed kept for compat).
- install_id (analytics installation id) is sent on activation/trial requests ONLY when analytics consent is granted and initialized — no id without consent.
- Play Install Referrer: official com.android.installreferrer:2.2 behind a MethodChannel in MainActivity; every failure resolves to null so first_open still fires.
- Existing Settings toggle (diagnosticsConsent, Arabic strings) is the opt-out; no second toggle added.

## D-AN2 Analytics v2 (app side, branch feat/analytics-v2)
- D-AN2-0a: license_service.dart change in 0c88a01 reviewed line by line: one import + a guarded `track(trialStarted)` when the trial claim returns `eligible` (same condition already used for the "trial started" notification). No change to stored keys, entitlement, trial dates or activation; kept. Note: activation_service.dart in the same commit sends the legacy SDK installation id to the licensing server (consent-gated); that joins analytics with a license key, so the v2 install_id is a SEPARATE random UUID and is never sent to licensing (recommend removing the legacy join later; licensing left unchanged here as instructed).
- D-AN2-0b: ad796e9 (subscription labels computed from SubscriptionPlan instead of fixed strings) cherry-picked: tool/check_play_compliance.sh OK, subscription_landing_screen_test and hardcoded-text guard green. It adds no new pricing surface (activation screen/subscription_plan already show prices and are on the guard's whitelist); it fixes the WhatsApp message claiming "Save 60,000" from a featured flag.
- D-AN2-0b addendum: the cherry-picked label used «شهريًا، يُدفع سنويًا»; localization_lint (tanween after alif) failed on CI, changed to «شهرياً، يُدفع سنوياً» (+ subscription test expectation).
- D-AN2-1 Separate v2 client in the app (`lib/services/analytics/v2/`), not a change to the vendored SDK: the v2 payload, identifiers and per-event outcomes differ from the legacy endpoint; the legacy stream stays untouched (both behind the same consent). Recommend retiring legacy `error_report`/raw-referrer first_open once v2 is live.
- D-AN2-2 Consent: reuse the existing single toggle `diagnosticsConsent` (default off until the first-run notice is accepted) instead of a second toggle; opt-out also clears the v2 queue, pending session, milestones and install id (a later opt-in is a new install, by design: unlinkable). Description text now says so (AR uses «تعطيل» per GLOSSARY_AR).
- D-AN2-3 Ingest key via `--dart-define=PA_INGEST_KEY` (no key = v2 off; nothing queued). The dedicated v2 project/key must be provisioned server-side and added to release.yml before v2 collects anything.
- D-AN2-4 Screen names: `PaScreens.registry` mirrors ScreenAccessPolicy (guard test both ways). Server has only 16 screen labels, so screens map to the closest label or to none (known, not sent, still ends the previous dwell). Chosen mapping: products/inventory=items, product form=item_editor, customers list+detail=customers, contact form=customer_editor, documents list+detail=documents, quotation/purchase/custom/edit/return=document_editor, invoice+POS=invoice_editor, voucher=payment_editor, reports hub + every report screen=reports, settings + its sub-screens=settings, business setup=onboarding, license=trial, activation=activation. Everything else (accounting tools, stock, shifts, cheques, users, backup…) unsent until labels exist.
- D-AN2-5 Screen detection: one NavigatorObserver finds the first registered widget in the route subtree after the frame (bounded walk, 400 elements); dialogs/sheets ignored; MainShell tabs via one call in `_select`. No per-screen code.
- D-AN2-6 Sessions: foreground time; background < 5 min resumes the same session/view (share sheet, camera, print dialog); longer = session_end dated when the app left + new session. Pending session persisted on pause so a kill in background still ends it at next start.
- D-AN2-7 Flows end as `abandoned` when the route is popped or the session ends; step `save` if a validation error was recorded, else `start`. Completion comes from the existing legacy call sites through `PaLegacyBridge` (document/product/contact/payment saved), so no second call at those sites.
- D-AN2-8 Uploader: drop accepted/duplicate/rejected, keep deferred and un-acked (max 8 attempts), 429 Retry-After honoured and persisted (cap 26 h), 413/400/422 halve the batch then drop a single poison event, 401/403/415 stop until restart, others exponential backoff. Queue: 1000 events / 400 KB, drop-oldest, 30-day max age. ts sent as recorded (server clamps/flags skew).
- D-AN2-9 os_version: Android `Build.VERSION.RELEASE` added to the existing device channel map (`getDeviceInfo`, unused elsewhere); unparsable -> "0". locale = app language only (no region).
- D-AN2-10 CI: `.github/workflows/ci.yml` had a duplicate `workflow_dispatch:` key since b7d86b7, so every push run failed in 0 s ("workflow file issue"), on main too. Fixed on this branch; main needs the same one-line fix when merged.
- D-AN2-11 (review P1-a): the legacy analytics installation id is no longer sent as `install_id` on license activation or trial claim (`installIdForJoin` removed; activation_service.dart is byte-identical to main again). Server check (api.almhdy24.com 1502ee6, read-only): `LicensesController`/`TrialController` read `$data['install_id'] ?? null` and `MarketingService::linkInstall` is best effort, so the field is optional and nothing in licensing depends on it. Consequence: the server's install->trial->activation attribution join gets no rows from Waraqatak (accepted: privacy over attribution). Guard 6 in analytics_guards_test forbids reintroducing it.
- D-AN2-12 (review P1-b): legacy `AnalyticsService` initializes the SDK with `autoFirstOpen: false` (as main never sent first_open). Reason: the SDK's first_open carries the raw Play install referrer (may contain gclid/campaign ids) and would fire once for every already-consented install on update, inflating installs. v2 owns first_open and sends only locally mapped source/medium/campaign labels. The native referrer channel stays (v2 reads it).
- D-AN2-13 (review P1-c): server check, read-only. Legacy ingest (api.almhdy24.com `AnalyticsIngestionService` at c94b1cc, before e7eb212) and 1502ee6 (unchanged in ~/projects/api-analytics, which only adds v2 routes): event names are checked only by regex `^[a-zA-Z0-9_.:-]{1,64}$` (no allowlist), unknown envelope keys are ignored (pre-e7eb212) or parsed (1502ee6: sent_at, locale, tz_offset_min, device_class, debug), and 400/413 only come from empty/malformed/over-64 KB bodies. So the new name/fields would be accepted. Still took the conservative choice so the legacy stream is wire-identical to main: (1) `pro_upgrade_sheet` tracks `paywall_viewed` again (`feature_gate_shown` removed; keeps the dashboard series continuous); (2) SDK 1.3.0 gains `initialize(envelopeExtras:)` (default true for other apps) and the app passes false, so no sent_at/locale/tz_offset_min/device_class/debug. Kept from 1.3.0: atomic queue, backoff, 400/413/422 drop (safe now that the payload equals main's), 7-day max age, flush on background. New legacy events kept: `trial_started` (feeds the v2 bridge; any name is accepted); `feature_used` exists but has no call site.
- D-AN2-14 (review P2): v2 queue saves/clears are serialized (no shared .tmp; a write finishing after opt-out deletes the file again); the `product_analytics` folder is created only on the first write; a v2 start re-checks its epoch after the referrer read (no second first_open after opt-out/opt-in); opting back in restarts v2 in the same session; legacy-bridged events and error codes are not forwarded to v2 while the multi-user session is locked (same rule as legacy). v2 session/screen events themselves are not lock-gated (login screen is not a registered screen; gating session_start would break sessions for multi-user installs).

### Play Data Safety notes (v2 + legacy)
- Data collected: "App activity > App interactions" (screens, features, flows) and "App info and performance > Crash logs / Diagnostics" (legacy error reports; v2 error codes). "Device or other IDs": yes, because of the random install id (and legacy installation id) — declare as collected, not shared, optional (user can turn off), processed ephemerally: no. Not collected: location, personal info, financial info, contacts, messages, files, purchase history.
- Wording (EN): "Waraqatak collects anonymous usage data (screens opened, features used, app version, device type) and crash diagnostics to improve the app, only if you agree. It never collects amounts, names, phone numbers, invoices or customer data. You can turn it off in Settings; unsent data is then deleted."
- Wording (AR): «يجمع ورقتك بيانات استخدام مجهولة (الشاشات المفتوحة والميزات المستخدمة وإصدار التطبيق ونوع الجهاز) وتقارير أعطال لتحسين التطبيق، وذلك بموافقتك فقط. لا يجمع أي مبالغ أو أسماء أو أرقام هواتف أو فواتير أو بيانات عملاء. يمكنك تعطيل ذلك من الإعدادات، وعندها تُحذف البيانات غير المرسلة.»
- Encryption in transit: yes (HTTPS). Deletion: opt-out deletes local data; server retention 90 days raw / 210 days aggregates (server doc).
