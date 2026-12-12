# Device sync & multi-business — design (S4-10 / S4-11, no code)

Status: design only. Nothing here is implemented; the app stays single-device, single-business. Facts are cited from the code at dbVersion 66.

## 1. Current state (facts)

- One SQLite file per install (`DatabaseHelper`, `lib/database/database_helper.dart`), integer AUTOINCREMENT ids on every table.
- Groundwork columns exist: `created_by`, `updated_by`, `origin_device_id` on documents/payments/movements (`AccessDao.ensureAttributionColumns`, StockLedger writes `origin_device_id`), `recorded_at` on documents/payments (S2-R5).
- Document numbers come from `document_counters` (`getNextDocumentNumber`), one series per type per install.
- The journal is append-only (INV-15) and can be rebuilt from the source tables (`JournalBackfillService`, derived ledger parity INV-18).
- Stock and average cost have one writer (`StockLedger.record`, INV-16); `products.stock_quantity` is a running balance, not a sum.
- Backups are whole-database JSON snapshots (`BackupService`), restore = replace.
- Licensing counts devices (`license_service.dart`, not reviewed here).

## 2. Sync model proposal

1. **Stable ids:** add `uuid TEXT UNIQUE` to every synced table (documents, items, payments, contacts, products, units, movements, manual entries, cheques, plans, attachments rows, order documents, employees). Local integer ids stay as join keys; sync matches on uuid. Backfill uuids once (additive, idempotent).
2. **Change log:** `sync_log(seq, table, uuid, op, payload_json, device_id, recorded_at)` written in the same transaction as the change (triggers or the DB layer). Deletes become tombstones (hard delete already limited to drafts/quotations, S1-02).
3. **Authority per kind:**
   - Documents, payments, manual entries: event-sourced; a document edit is "replace lines" + stock deltas through `_applyDocumentEditStockDeltas`. Conflict on the same document from two devices = second edit rejected and shown for manual merge (never auto-merged: money).
   - Stock: never sync `stock_quantity` or `average_cost`. Sync movements only and recompute on the receiver through `StockLedger` (replay). Negative stock across devices is possible offline; the receiver flags it (same as oversell today, S1-09).
   - Journal: not synced. Each device rebuilds its journal from synced sources (backfill path) and must pass `verifyParity`.
   - Master data (contacts, products, prices): last-writer-wins per field with `updated_at`, price changes keep `price_history`.
4. **Numbering:** per-device series (`INV-<device code>-0001`) or a server-assigned range; required before two devices can issue documents offline.
5. **Period lock / year-end:** lock changes are synced and applied first; a remote document dated inside a locked period is rejected on receipt and reported.
6. **Transport:** none chosen; Google Drive (already used for backups) can carry change-log batches, but needs conflict-safe file naming and a merge step. A server is the safer long-term option.

## 3. Multi-business (S4-10) — BLOCKED

Separation options:

- **A. One database file per business (recommended).** `DatabaseHelper` opens `waraqatak_<businessId>.db`; a small registry file lists businesses; switching closes and reopens. No query changes, no risk of cross-business leakage; backups per file. Needs: business picker at start, per-business secure-storage keys, license rule for several businesses, and testing on device (file paths, Drive backup naming, analytics install id).
- **B. `business_id` on every table.** Touches every query (hundreds in `database_helper.dart`) and every report; one missed filter leaks data between businesses. Rejected.

Why blocked here: option A changes app start-up, backup/restore file naming and licensing (off-limits in this run) and must be tested on a real device; none of it can be verified from this phone without device runs. No partial code was shipped.

## 4. Order of work when resumed

uuid backfill → change log → per-device numbering → receive path (validate, period lock, StockLedger replay, journal rebuild + parity) → conflict UI → transport. Multi-business (option A) is independent of sync and can go first.
