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
