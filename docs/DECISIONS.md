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
- Waraqatak checkpoint made on new branch feat/analytics-sdk (tree was dirty on main) — keeps main untouched.
- Waraqatak checkpoint made on new branch feat/analytics-sdk (tree was dirty on main) — keeps main untouched.
- Analytics was already integrated (consent-gated, allowlisted); review result: kept architecture, upgraded vendored SDK to 1.3.0, added first_open+Play referrer, trial_started, feature_used, feature_gate_shown (neutral name; paywall_viewed kept for compat).
- install_id (analytics installation id) is sent on activation/trial requests ONLY when analytics consent is granted and initialized — no id without consent.
- Play Install Referrer: official com.android.installreferrer:2.2 behind a MethodChannel in MainActivity; every failure resolves to null so first_open still fires.
- Existing Settings toggle (diagnosticsConsent, Arabic strings) is the opt-out; no second toggle added.
