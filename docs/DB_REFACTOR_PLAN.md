# Database structure refactor plan (DBPLAN)

Status: PLAN ONLY (no lib/ or test/ change in this branch). Base: `origin/main` @ d000c12, dbVersion 66.
Line numbers refer to that commit. Counts were measured with `rg`/`wc`/a small Python scan. Call-site counts
use the regex `\.<method>\b`, so a same-named method on another class can inflate them (approximate).
`[not verified]` marks anything not checked by reading code or running something.

---

## 0. Summary

- `lib/database/database_helper.dart` is 12,591 lines and holds one class (`DatabaseHelper`, :51 to :12591).
  The library also has `database_helper_schema.dart` (530 lines, `part of`, :1) plus two separate static DAOs:
  `access_dao.dart` (446 lines, `abstract final class AccessDao` :8) and `reference_pricing_dao.dart` (733 lines,
  `ReferencePricingDao` :30).
- About 4,050 lines (32%) are schema work: onCreate, onUpgrade, ensure* helpers, seeds, legacy costing repairs.
  This is the lowest-risk code to move, because it already has the most tests.
- About 5,300 lines (42%) are the document/stock/payment write paths. They are tied together by shared private
  helpers and 44 `transaction(` calls. These must move last, and only as whole transaction units.
- Five guard tests read `database_helper.dart` **by path and by method order** (section 1.6). Moving code
  before fixing them would make them fail loudly, or (worse) pass while checking less code.
- Raw SQL is not only in `DatabaseHelper`. 55 files outside `lib/database` take the raw `Database` through
  `DatabaseHelper.instance.database` (177 sites), including 8 screens (section 1.4). This plan does not move
  service SQL. It only splits `DatabaseHelper` and stops new SQL going into screens.

---

## 1. Inventory (measured)

### 1.1 Method groups in database_helper.dart

| Lines | Domain | Lines | Methods (static / public) | Call sites outside the file: lib (files) / test |
|---|---|---|---|---|
| 51-90 | open/version, `nonReturnPaymentSql` :63, `_initDatabase` :77 | 40 | 2 | `dbVersion` 34 refs |
| 91-315 | `runPostOpenMigrations` :91, payment-method seeds/replace :192-315 | 225 | 5 (5/2) | 0 / 5 |
| 316-825 | `_createTables` (onCreate DDL + ensure* chain :794-822) | 510 | 1 | via `createTablesForTest` :826 (57 test refs incl. upgrade hook) |
| 836-1885 | `_upgradeTables` v2..v66 (65 `if (oldVersion <` blocks) | 1,050 | 1 | via `upgradeTablesForTest` :830 |
| 1886-1946 | installment guard, restamp helpers | 61 | 3 (2/0) | 0 |
| 1947-2739 | `ensure*` + `_upgradeTo*` + `_createDigitalSealsTables` + `backfillCurrencyLockIfNeeded` | 793 | 38 (38/33) | 8 (4) / 60 |
| 2740-2911 | `seedAccounts`, `seedDefaultSettings` | 172 | 2 (2/2) | 2 (1) / 0 |
| 2912-3003 | settings + period lock (`getSetting`, `assertPeriodOpen` ...) | 92 | 8 | 44 (16) / 58 |
| 3004-3054 | currency lock, `normalizeReference`, `_insertDocumentPaymentTxn` | 51 | 4 (4/1) | 1 / 0 |
| 3055-3771 | legacy costing migration/repair (`_migrateLegacyCosting` :3163 ...) | 717 | 6 (5/0) | 0 (onUpgrade only, :1233-1390) |
| 3772-3829 | business | 58 | 4 | 69 (45) / 293 |
| 3830-4091 | digital seals | 262 | 9 | 19 (3) / 0 |
| 4092-4262 | contacts | 171 | 10 | 23 (14) / 150 |
| 4263-4361 | expense categories | 99 | 4 | 3 (2) / 7 |
| 4362-4459 | warehouse + returns-in-reports flags, `warehouseOnHand` :4400 | 98 | 5 | 9 (5) / 8 |
| 4460-4772 | cash shifts | 313 | 8 | 10 (3) / 29 |
| 4773-4975 | credit limits (`_enforceCreditLimitTxn` :4914) | 203 | 6 | 6 (5) / 15 |
| 4976-5351 | products (`_insertProductTxn` :4977 writes opening stock :4995) | 376 | 18 | 51 (20) / 313 |
| 5352-5508 | product units | 157 | 9 | 11 (7) / 31 |
| 5509-5794 | stock: `_assertSaleStockAvailable` :5516, `_insertStockMovement` :5627, `adjustStock` :5737 | 286 | 7 | 5 (3) / 47 |
| 5795-6294 | `insertDocumentWithItems(Txn)` :5801/:5828 | 500 | 2 | 3 (2) / 89 |
| 6295-7079 | returns (`_insertReturnTxn` :6666, `_cancelReturnTxn` :6418) | 785 | 9 | 2 (1) / 0 |
| 7080-7414 | `_applyDocumentEditStockDeltas` | 335 | 1 | 0 |
| 7415-8416 | `updateDocumentWithItems` (one method, about 960 lines) + `_isMetadataOnlyDocumentEdit` | 1,002 | 2 | 1 / 19 |
| 8417-8555 | `deleteDocument` | 139 | 1 | 1 / 9 |
| 8556-8915 | `cancelDocument` | 360 | 1 | 4 (2) / 92 |
| 8916-9163 | refund status, allocations, `_allocateVoucherFifoTxn` | 248 | 4 | 6 (3) / 9 |
| 9164-9672 | customer deposits | 509 | 9 | 12 (3) / 32 |
| 9673-10065 | payments (`_recordPaymentTxn` :9714, FIFO :9932-10009) + `getLedgerData` :10013 | 393 | 6 | 9 (5) / 27 |
| 10066-10216 | payment reads, quotation to invoice | 151 | 3 | 4 (2) / 13 |
| 10217-10601 | `issueDocument` | 385 | 1 | 3 (2) / 18 |
| 10602-10741 | `copyDocumentWithItems` | 140 | 1 | 1 / 6 |
| 10742-10831 | numbering (`notOpeningSql` :10742, `getNextDocumentNumber` :10774) | 90 | 3 | 3 (1) / 2 |
| 10832-11015 | document reads (`getDocumentsPage` :10883 ...) | 184 | 9 | 23 (14) / 243 |
| 11016-11476 | dashboard and reports (`getPeriodSummary` :11023 ... `getPaymentMethodCashFlow` :11414) | 461 | 6 | 10 (6) / 24 |
| 11477-11516 | `logAuditEvent`, `getRecentAuditEvents`, `closeDatabase` :11510 | 40 | 3 | 17 (6) / 263 |
| 11517-11597 | tax profiles | 81 | 7 | 13 (8) / 0 |
| 11598-11810 | payment methods | 213 | 10 | 18 (11) / 6 |
| 11811-11904 | cached notifications | 94 | 6 | 8 (2) / 8 |
| 11905-11974 | diagnostic reports | 70 | 5 | 4 (1) / 0 |
| 11975-12548 | stocktake (`_finalizeStocktakeSession` :12301 calls `StockLedger.record` :12433) | 574 | 15 | 19 (3) / 7 |
| 12549-12591 | `getAuditEvents` | 43 | 1 | 1 / 0 |

Rolled up by domain:

| Domain | Lines | Share |
|---|---|---|
| schema/migrations/seeds/legacy repair | ~3,970 | 32% |
| documents write (insert/update/delete/cancel/issue/copy/returns/edit deltas) | ~3,650 | 29% |
| payments/deposits/allocations/refunds | ~1,300 | 10% |
| reads + reports | ~690 | 5% |
| other domains (business, seals, contacts, products, units, cash shifts, credit limit, stocktake, settings, tax, payment methods, notifications, diagnostics) | ~2,900 | 23% |

Static vs instance: every schema helper is `static` and takes a `DatabaseExecutor` (:1947-2911). That is what
lets `BackupService` restore (`DatabaseHelper.ensureChartOfAccounts(txn)` backup_service.dart:1278) and tests
call them directly. The exceptions are `_migrateLegacyCosting` (:3163, an instance method) and
`_upgradeTables`/`_createTables` (instance methods, reached through the `*ForTest` hooks).

Every domain method is an instance method that uses `await database`. There are 68 `AccessGuard.require`
checks inside the file, so authorization lives in the DB layer.

Dead in `lib`: `getAllDocuments` :10832, `getDocumentsByType` :10838 and `searchDocuments` :10849 have 0 lib
call sites. Tests may still use them [not verified per test].

### 1.2 Dependencies and cycles

`database_helper.dart` imports 13 service files (:25-47). Six of them import `database_helper.dart` back:
`journal_writer`, `stock_ledger`, `inventory_costing_service`, `audit_service`, `price_history_service` and
`session_manager` (measured by grep).

Uses inside the helper: `AccessGuard.require` 68, `AuditService.instance` 21, `JournalWriter.*` 12,
`InventoryCostingService.*` 11, `CatalogEvents.notifyPricesChanged` 6, `StockLedger.record` 2 (:5647, :12433),
`PriceHistoryService.withContext` 2, `SessionManager.instance` 1 (:12335), `SharedPreferences` 1 (the v11
migration, :1068).

Dart allows import cycles, so these cycles are not a defect. They are, however, the reason the domains cannot
yet move to independent libraries. Each write method posts the journal and stock inside the caller's
transaction. That keeps INV-14/16/17 atomic, and the cycle is the price of it.

### 1.3 Transaction boundaries that must stay atomic

There are 44 `.transaction(` calls in the file. The units that must move whole, with the transaction they
open, are:

- **Document create:** `insertDocumentWithItemsTxn` :5828. Inside one transaction it runs
  `_assertSaleStockAvailable` (INV-1), `_insertStockMovement` and then `StockLedger.record` (INV-16), journal
  posting, credit limit (:4914) and the period lock (INV-17).
  - It is also called with an outside transaction by `OpeningBalanceService` (1 site).
- **Document edit and edit deltas:** `updateDocumentWithItems` :7415 calls `_applyDocumentEditStockDeltas`
  :7080 (an INV hard rule).
- **Lifecycle:** `cancelDocument` :8556, `issueDocument` :10217, `deleteDocument` :8417.
- **Returns:** `_insertReturnTxn` :6666 and `_cancelReturnTxn` :6418.
- **Payments:** `_recordPaymentTxn` :9714, `recordPaymentInTxn` :9696 and `recordFifoPaymentInTxn` :9959.
  `ChequeService` calls the last two with its own transaction.
- **Deposits:** `applyCustomerDeposit` :9335 and `_cancelDepositApplicationTxn` :9478.
- **Stock and stocktake:** `adjustStock` :5737, `_finalizeStocktakeSession` :12301 and `closeCashShift` :4654.
- **Settings and the period lock:** `setBooksClosedThrough` :2958 writes the setting and the audit row in one
  transaction (S1-03).
- **Read snapshot:** `getLedgerData` :10013 reads 5 tables inside one read transaction for a consistent view.
- **Schema:** sqflite runs `onCreate`/`onUpgrade` inside one transaction [sqflite documented behaviour, not
  re-verified on 2.3.x]. A failed migration rolls back to the old version.

Rule for the refactor: a moved body keeps taking `Transaction`/`DatabaseExecutor txn` from its caller and never
opens its own transaction (sqflite has no nested transactions). The `*Txn`/`*InTxn` signatures stay public
where services already depend on them.

### 1.4 SQL outside lib/database

Files with the most raw-SQL calls outside `lib/database`:

- `backup_service` 120
- `database_diagnostic_service` 44
- `access_admin_service` 28
- `bank_reconciliation_service` 22
- `business_reporting_service` 18
- `recovery_service` 17
- `database_repair_service` 16
- `journal_backfill_service` 16

Screens that open the raw DB, which goes against the AGENTS.md "no DB from UI" rule:

- `stocktake/stocktake_screen.dart`
- `bulk_pricing_screen.dart`
- `quick_sale_screen.dart`
- `settings_screen.dart`
- `reports/advanced_inventory_analytics_screen.dart`
- `access/audit_trail_screen.dart`
- `access/pin_lock_screen.dart`
- `database_diagnostic_screen.dart`

These are out of scope for the split. A guard against new screen SQL is proposed in PR-11.

### 1.5 Schema facts

- 55 distinct tables are created across `lib/` (`CREATE TABLE` grep).
- The only connection PRAGMA is `foreign_keys = ON` (:82). There is no `journal_mode`, `synchronous` or
  `busy_timeout`.
- `PRAGMA integrity_check` runs only after a restore (backup_service.dart:1402).
- No file copy of `warqatek_free.db` is made anywhere (the path is only at :78), so there is no
  backup-before-migration. Backups and safety backups are JSON exports
  (`jsonEncode` backup_service.dart:1733; docs/database.md).
- onCreate is "legacy DDL plus the same ensure* chain" (:794-822). Upgrade is 65 blocks.
  - Blocks v2..v16 (:854-1290) test only `oldVersion < N`.
  - Blocks v17..v66 (:1291-1883) also test `newVersion >= N`.
  - Tests call partial upgrades such as `upgradeTablesForTest(txn, 14, 17)` (historical_costing_regression_test.dart:791).
  - A registry must keep this asymmetry exactly.
- Fresh-install vs upgrade equivalence is **not tested**. No test upgrades from v1 to v66 and compares the
  schemas. The oldest real fixtures are v24/v25/v28 (journal_migration_test:80, migration_26_28_test:90,
  migration_29_test:109). Two tests build a `version: 1` DB for other purposes
  (database_diagnostic_service_test:1082).
- Append-only triggers:
  - `audit_log`: no UPDATE or DELETE (access_dao.dart:418-430).
  - `price_history`: no UPDATE, and no DELETE outside a restore context (database_helper_schema.dart:301-316).
  - The journal is append-only by rule (INV-15).
  - So no retention or pruning is possible for these without a decision change.

### 1.6 Guard tests that read the source (must be fixed before any move)

| Test | What it reads | Breaks how when code moves |
|---|---|---|
| single_stock_writer_guard_test.dart:23-45 | `database_helper.dart` substring from `Future<void> _insertStockMovement(` to `Future<List<StockMovement>> getStockMovements(`, must contain `StockLedger.record(` | Relies on **method order**. Moving either method fails loudly (indexOf -1). If a stub stays, the body check passes on a stub only if the stub happens to contain the text. |
| single_stock_writer_guard_test.dart:104-135 | all of `lib/`; `database_helper.dart` allow-listed for `INTO stock_movements` (legacy :3122) | A new `migrations/*.dart` containing :3122 fails (good). The tempting fix of allow-listing `lib/database/` would **silently** allow new writers. |
| single_stock_writer_guard_test.dart:141-178 | all of `lib/`: no `stock_quantity` write outside StockLedger | Safe (whole tree). |
| document_edit_guard_test.dart:7-75 | `database_helper.dart` from `Future<void> updateDocumentWithItems(` to `Future<int> deleteDocument(`: must call `_applyDocumentEditStockDeltas(`, and `_insertStockMovement(` only under `if (!oldWasIssued && newIsIssued)` | Relies on **order and single file**. If the body is split into helpers in a part file, the helpers are **not scanned** (silent weakening). |
| document_edit_guard_test.dart:78-103 | `lib/`, allow-list keyed on path `lib/database/database_helper.dart` | A new part file with `INSERT INTO stock_movements` fails (good); a widened allow-list would be silent. |
| architecture_guards_test.dart:96-140 (guard c) | `lib/`, allow-list `lib/database/database_helper.dart` for availability comparisons | Moving `_assertSaleStockAvailable` to a part file makes it fail loudly. A widened allow-list is silent. |
| analytics_guards_test.dart:39-70 | all of `lib/database/` recursively plus `database_helper.dart` | Safe (recursive). |
| swallowed_catch_guard_test.dart:13-37 | only `lib/services/accounting` | `lib/database/` is **not covered** today. `database_helper.dart` has 6 empty catches out of 17 catches (measured). |
| invariants tests (units_wholesale, accounting_backbone, cancel_paid_invoice) | runtime only, no source reading (grep) | Unaffected by moves, so they are the behavioural safety net. |

Required guard change (PR-1): add `test/guards/_db_sources.dart` with two helpers:

1. `dbLibraryFiles()`: returns `database_helper.dart` plus every file named in its `part '...'` directives
   (parsed, not hard-coded), plus everything under `lib/database/**`.
2. `methodBody(name)`: finds the **single** definition of `name` across those files and returns its
   brace-balanced body. It fails if there are 0 or more than 1 definitions.

Then rewrite the order-based extractions to use `methodBody`, and extend the document-edit check transitively
to every private helper that `updateDocumentWithItems` calls in the database library. Also add these
meta-guards:

- (a) Allow-lists may only contain file paths, never directories.
- (b) Every `.dart` file under `lib/database/` is scanned by the stock-writer and edit guards.
- (c) `_assertSaleStockAvailable`, `_applyDocumentEditStockDeltas`, `_insertStockMovement` and
  `StockLedger.record` each have exactly one definition.
- (d) `swallowed_catch` covers `lib/database/**` with the current count (6) frozen.

---

## 2. Target architecture

```
lib/database/
  database_helper.dart        facade: singleton, open/close, PRAGMAs, dbVersion, *ForTest hooks,
                              delegating public methods (same names/signatures), part directives
  schema/
    schema_ddl.dart           part: DDL string constants (CREATE TABLE/INDEX/TRIGGER) used by onCreate and ensure*
    database_helper_schema.dart (existing ensure* bodies, moved here)
  migrations/
    migration_registry.dart   part: ordered list of steps {version, legacyNoTargetCheck, run(db, ctx)}
    v002_v016_legacy.dart     part: blocks :854-1290 verbatim (legacyNoTargetCheck = true)
    v017_v028.dart ... v061_v066.dart  part: grouped by stage, each block verbatim
    legacy_costing.dart       part: :3055-3771 (_migrateLegacyCosting etc.)
    post_open.dart            part: runPostOpenMigrations + payment-method seeds
  dao/  (part files first; independent libraries later only where no private access is needed)
    settings_dao.dart  business_dao.dart  seals_dao.dart  contacts_dao.dart  products_dao.dart
    stock_dao.dart (availability + _insertStockMovement -> StockLedger only)
    documents_dao.dart  returns_dao.dart  payments_dao.dart  deposits_dao.dart  cash_shifts_dao.dart
    stocktake_dao.dart  tax_payment_methods_dao.dart  notifications_diag_dao.dart  audit_dao.dart
  queries/
    report_queries.dart       read-only aggregates (:11016-11476, getLedgerData)
    document_queries.dart     paged/list reads (:10832-11015)
  access_dao.dart, reference_pricing_dao.dart (unchanged)
```

Mechanics, chosen to keep behaviour and guards identical:

1. **Strangler facade.** The `DatabaseHelper` class keeps every public member, with the same name,
   signature, `static`-ness and default values. Its body becomes a one-line delegation such as
   `=> _documentsUpdate(this, ...)`, following the S4-02 pattern (D-S4-02).
   - Call sites (121 lib files with 511 `DatabaseHelper.instance` refs, plus 170 test files) do not change.
   - Do not use extensions for the public API. Extension methods are statically dispatched, change
     tear-off semantics and import visibility, and add nothing here.
2. **`part` first.** A Dart class cannot span files. Moved bodies become library-private top-level functions,
   or private classes with static methods, in `part` files that take the `DatabaseHelper self`
   (or `DatabaseExecutor txn`). Library privacy lets them keep calling `self._insertStockMovement`,
   `self._assertSaleStockAvailable` and the rest, so the INV names in CLAUDE.md stay the same.
3. **Separate libraries later.** A domain moves to a real library (`import`, not `part`) only when it needs
   no private member. Candidates are tax profiles, payment methods, notifications, diagnostic reports,
   digital seals, read-only reports and settings. Write paths stay `part`s.
4. **Migration registry.** `_upgradeTables` becomes a loop over `migrationSteps` that preserves:
   - step order;
   - the `oldVersion < N` rule, plus `newVersion >= N` only for N >= 17;
   - the local `columnExists`/`tableExists` closures (:840-852), passed in a context object;
   - the instance call `_migrateLegacyCosting`.

   onCreate keeps its current order: DDL, then the ensure* chain, then the `version >= 29/30/32` blocks
   (:810-822). New schema work keeps the existing rule: an idempotent `ensureX(DatabaseExecutor)` called
   from onCreate, from its upgrade step and, where needed, from restore.
5. **DDL in one place.** The `CREATE TABLE`/`INDEX` strings currently appear twice: onCreate (:316-825) and the
   upgrade blocks (for example `idx_documents_contact` at :529 and :1311). Extract them to `schema_ddl.dart`
   constants **only where the two copies are byte-identical**. Copies that differ are historical schema and
   stay verbatim inside their migration step.
6. **Typed hot reads.** For the hottest read paths (documents page, ledger load, contact balances), add small
   typed row records (Dart records or tiny classes) in `queries/`. Keep `Map` results where callers already
   consume maps. This is a later, optional step.

What NOT to do: no big-bang rewrite and no move mixed with an edit; no ORM or new dependency (drift, floor;
AGENTS.md "Dependencies"); no behaviour change (identical SQL text, argument order, ordering, error types and
messages, audit rows, `AccessGuard` checks); no renames of `ensure*`, `*Txn` or INV-named methods; no move of
`AccessGuard.require` out of the DB layer; no `dbVersion`/schema change inside refactor PRs (section 3 items
are separate versioned PRs); no directory-wide guard allow-lists; no touching service-owned SQL (section 1.4).

---

## 3. SQLite/Flutter performance and robustness

Each item says whether it is a behaviour change and therefore needs its own PR and device test.

**3.1 PRAGMAs (behaviour change, PR-12)**

- `journal_mode=WAL`: readers do not block the writer during long report reads. It is safe here because no
  code copies the DB file (section 1.5). Set it in `onConfigure` with `rawQuery`, because the PRAGMA returns a
  row [sqflite Android nuance, not verified on device].
  - Cost: `-wal`/`-shm` side files. Any future file-copy backup must checkpoint first
    (`PRAGMA wal_checkpoint(TRUNCATE)`).
- `synchronous=NORMAL` with WAL. Acceptable durability for a single device: the last transaction may be lost
  on power loss, but there is no corruption [standard SQLite guidance]. Keep `FULL` if the owner prefers
  maximum durability for money data. This is a decision to record.
- `foreign_keys=ON`: already set (:82). Keep it.
- `busy_timeout=5000`: cheap protection against "database is locked" from the isolate paths
  (`JournalWriter.postDraftIsolated` journal_writer.dart:140) [not verified whether they open a second
  connection].
- Verify the effective values with a startup log in debug builds only.

**3.2 Index audit (hot queries, then the index they need)**

| Query (file:line) | Predicate/order | Existing index | Action |
|---|---|---|---|
| `getDocumentsPage` :10883 | `type=?`, `substr(date,1,10) >=/<= ?` (:10925-10930), `ORDER BY date DESC, id DESC LIMIT/OFFSET` | `idx_documents_type_status_date` (:535), `idx_documents_date` (:2133, created by ensureStage2ReviewSchema) | `substr()` prevents index use on `date`. Rewrite as `date >= :day AND date < :nextDay`. This is equivalent for both `YYYY-MM-DD` and ISO rows, but must be proved by a parity test on mixed formats first. Add `(type, date, id)`. Confirm with EXPLAIN QUERY PLAN. |
| ledger persisted load ledger_service.dart:200-217 | full `journal_entries LEFT JOIN journal_lines ORDER BY effective_date, e.id, l.id` | `idx_journal_entries_date`, `idx_journal_lines_entry` | Index is fine; the problem is volume (whole book per report open, 12 `LedgerService.load/buildDerived` sites in 10 files). See 3.3. |
| `getLedgerData` :10013-10064 | 5 full-table reads | n/a | Same as above. |
| `getStockMovements(productId)` :5669 | `product_id=? ORDER BY date DESC, id DESC`, **no LIMIT** | `idx_stock_movements_product` (:488) | Add `(product_id, date, id)` (also serves the per-product average-cost replay). Paginate. |
| `getAllStockMovements` :5685 | filters + `LIMIT 100 OFFSET` | product/date/ref indexes | OK. |
| `getContactOutstanding` :4213, `getContactBalances` :11267 | `contact_id, type, status, currency_code` | `idx_documents_contact` (:529) | Probably fine. Check the plan for `GROUP BY` on contacts [not verified]. |
| `getPeriodSummary` :11023 | `status NOT IN`, `date BETWEEN` | `idx_documents_date` | OK if the planner picks it [not verified]. |
| `getLatestDocumentRefundStatus` :8946 (`entity_type/entity_id/action`, :8953), `getAuditEvents` :12549 | audit by entity | `idx_audit_log_action`, `idx_audit_log_timestamp` (:719-722) | Add `(entity_type, entity_id)`. |
| `warehouseOnHand` :4400 | `warehouse_id, product_id` | `idx_stock_movements_warehouse` (schema:395) | OK. |
| document/product search (`LIKE '%..%'` with Arabic normalisation, :10856/:10901) | no index possible | n/a | Bounded by paging. Consider FTS5 only if measured slow (FTS5 availability on Android SQLite builds [not verified]). |

New indexes go in an idempotent `ensurePerformanceIndexes` step (`CREATE INDEX IF NOT EXISTS`), added to both
onCreate and a new upgrade version. Index builds on large tables happen at upgrade time, so measure them
(section 5).

**3.3 Unbounded loads (S4-01 paged only the documents list)**

| Load | Callers |
|---|---|
| `getAllProducts` :5201 (12 callers, e.g. products_screen.dart:102, quick_sale_screen.dart:359, inventory_screen.dart:555) | Paginate products_screen and inventory_screen with `LIMIT/OFFSET` (or keyset) like S4-01. Quick sale needs a search-as-you-type query instead of a full list. |
| `getAllContacts` :4155 (6 callers, e.g. customers_screen.dart:70, accounting_screen.dart:1257) | Paginate customers_screen; pickers use search. |
| `getDocumentsByContact` (customer_detail_screen.dart:72, customer_statement_service.dart:52) | Paginate the detail list. The statement needs all rows in its range, so add a date-range variant. |
| `getStockMovements(productId)` :5669 | Paginate. |
| `getAllProductUnits` :5353 (csv_service.dart:239, quick_sale_screen.dart:361) | Acceptable (small table) [size not measured]. |
| Reports: whole book per open (`LedgerService.load` and `buildDerived`) | Two options: (a) SQL aggregates for trial balance and account balances (`SUM(debit_minor)-SUM(credit_minor) GROUP BY account_code` with a date range) when journal reports are ON; (b) an in-memory cache keyed by `MAX(journal_entries.id)` plus a settings hash. Both are behaviour-sensitive (INV-18 parity), so they need parity tests against the current builder on the fuzz DB. |
| Paging offset skip (S3-R3 note) | Keyset cursor `(date, id) < (?, ?)` instead of OFFSET. |

**3.4 N+1 patterns found**

| Site | Pattern | Fix |
|---|---|---|
| invoice_screen.dart:284-293 | `getProductById` per line for the low-stock warning | One `WHERE id IN (...)` query |
| document_service.dart:1084-1089 | `getProductById` per product for existence | One `WHERE id IN (...)` query |
| business_alerts_service.dart:207-208 | `checkCreditLimit` per customer (noted in S2-10) | One aggregate query |
| availability check :5552-5597 | Extra warehouse queries per product inside the transaction (noted in S4-R) | Acceptable [not measured] |

Inside write transactions, line inserts could use `txn.batch()`. This is low value and moves error ordering,
so do not do it during the refactor.

**3.5 Background work**

- Ledger build already runs in `Isolate.run` (ledger_service.dart:144), but rows are loaded on the main isolate.
- Backup export builds the full map and runs `jsonEncode` on the main isolate (backup_service.dart:1733). Move
  the encode and encryption into `Isolate.run`/`compute`. The database reads stay on the main isolate, because
  sqflite channels are tied to it [standard sqflite constraint].

**3.6 DB size management**

- Measure first (section 5). Data that cannot be pruned by design:
  - journal (INV-15);
  - `audit_log` (triggers, access_dao.dart:418-430);
  - `price_history` (triggers, schema:301-316).
- Data that can be pruned:
  - `cached_notifications` and `diagnostic_reports` (already have delete APIs :11881-11966);
  - temporary backups (already pruned at startup, main.dart:89).
- Attachments are files outside the DB (D-S4-07) and are not in backups. Report their total size separately.
- VACUUM: do not enable `auto_vacuum` (it needs a full VACUUM to switch and fragments the file). Offer a
  manual "compact database" action in diagnostics only when `freelist_count/page_count` is above 20%. Run it
  after a safety backup, outside any transaction, with an owner confirmation. It needs about 2x free disk
  space [standard SQLite].
- `price_history` grows with every average-cost change that has a writer context (S2-R6). Track its row
  count; any retention would need a decision change.

**3.7 Integrity and migration safety**

- **Backup before migration (behaviour change, PR-13).**
  1. Before `openDatabase`, read `user_version` with a read-only open.
  2. If it is below `dbVersion`, copy `warqatek_free.db` (plus `-wal`/`-shm` if present) to
     `databases/pre_v<old>_to_v<new>.db`.
  3. Keep the last 2.
  4. On migration failure, keep the copy and show a recovery screen instead of a crash. Today main.dart:62
     awaits the open inside `runZonedGuarded`, and a throw blocks startup [behaviour on throw not verified on
     device].
  5. `recordMigrationResult(ok: true)` is only ever sent on success (main.dart:64-69).
- **`PRAGMA quick_check`** after an upgrade and from the diagnostics screen. Use `integrity_check` (slower) only
  on demand.
- **Fresh vs upgrade equivalence test (PR-2).** For each available fixture (v24, v25, v28), upgrade to 66.
  Dump the normalised schema: per table `PRAGMA table_info` (name, type, notnull, pk; defaults compared
  separately), index list and columns, trigger names. Compare with a fresh v66 DB.
  - Expected differences (for example column order after `ALTER TABLE ADD COLUMN`, defaults, or indexes
    onCreate makes without `IF NOT EXISTS`) are written as an explicit allow-list with a reason.
  - Any new difference fails the test.
  - Also add seeded-data parity: identical journal/stock results after one scripted workload on both DBs.
- **Startup per-open work.** `runPostOpenMigrations` (:91) runs `ensureSettlementKindMarker` (:2429), which
  runs 3 `UPDATE journal_entries ... WHERE settlement_kind IS NULL` on **every open**. This is cheap when
  nothing matches (index on `source_type`, :758), but measure it. Do not gate it, because restore relies on it
  (S1-07 decision).

**3.8 Small robustness fix**

`_database ??= await _initDatabase()` (:72-73) can start two opens under concurrent first calls. sqflite
`singleInstance` (default true) probably returns the same instance [not verified]. Store the `Future` instead.
This is behaviour-neutral, but put it in its own PR.

---

## 4. Execution plan (ordered PRs)

Rules for every PR: one branch per PR off `main`; moves are pure cut/paste, checked with
`git diff --color-moved=zebra --color-moved-ws=allow-indentation-change` (only delegation stubs and `part`
directives may be non-moved lines). Must run each time: the 5 CLAUDE.md hard tests, swallowed_catch_guard,
analytics_guards, all `test/database/*migration*`, journal_fuzz_parity, `dart analyze lib`. Rollback = `git revert`
of the PR; only PR-12/PR-13 change schema/behaviour, each versioned and revertible (an added index left behind is harmless).

| # | Scope | Files | Size | Risk | Proof of no behaviour change |
|---|---|---|---|---|---|
| PR-1 | Guard hardening (section 1.6): `_db_sources.dart`, order-free `methodBody`, transitive edit scan, meta-guards, swallowed_catch over `lib/database` | test/guards/* only | S | none (tests only) | Mutation check: temporarily inline a fake `INSERT INTO stock_movements` in a part file and a `_insertStockMovement` call in an edit helper; each guard must fail. Revert. |
| PR-2 | Safety-net tests: (a) API-surface snapshot (regex list of public/static `DatabaseHelper` members with full signatures, golden file); (b) fresh-vs-upgrade schema equivalence (section 3.7); (c) EXPLAIN QUERY PLAN harness for the hot queries (snapshot only, no assertions yet) | test/database/*, test/guards/* | M | none | Tests pass on current main. (a) fails if any signature changes in later PRs. |
| PR-3 | Migrations to `migrations/*.dart` parts + registry (`_upgradeTables` loop). Blocks are verbatim; `legacyNoTargetCheck` for v2..v16 | database_helper.dart (-1,050), migrations/* | M | low | Schema equivalence (PR-2b), every migration test, the partial-range calls (14 to 17, 19 to 20, 21 to 22 ...). A test that the registry versions are 2..66 contiguous, in order, with the flag set exactly on 2..16. |
| PR-4 | Legacy costing repair (:3055-3771) + post-open + seeds to parts | database_helper.dart (-1,100) | S | low | historical_costing_regression_test, payment_methods_seeding_test, s1_07 marker test |
| PR-5 | ensure*/`_upgradeTo*` bodies (:1947-2739) join `database_helper_schema.dart` (S4-02 pattern); DDL constants for byte-identical duplicates only | schema/* | M | low | Schema equivalence; static `ensure*` names unchanged (PR-2a); backup restore tests |
| PR-6 | Read-only reports + document reads (:10832-11476, `getLedgerData`) to `queries/` parts | queries/* | S | low | report tests, ledger_db_test, fuzz parity, API snapshot |
| PR-7 | Leaf domains with no stock/journal: tax profiles, payment methods, notifications, diagnostic reports, digital seals, business, settings/period lock, audit reads | dao/* | M | low | Their existing tests; period-lock tests (INV-17) |
| PR-8 | Contacts, products, product units, expense categories, credit limit, cash shifts | dao/* | M | medium (`_insertProductTxn` writes opening stock :4995; credit limit runs inside document transactions) | units_wholesale invariants, s2_04, s2_08 tests, API snapshot |
| PR-9 | Stock: availability + `_insertStockMovement` + `adjustStock` + stocktake into `stock_dao.dart` (part, same private names) | dao/stock_dao.dart | M | medium | Hardened guards (PR-1) now find them by definition, not by order; inventory/stock tests; fuzz |
| PR-10 | Documents write paths, one transaction unit per PR: (a) payments/deposits/allocations, (b) returns, (c) insert + issue + copy + numbering, (d) cancel + delete, (e) update + `_applyDocumentEditStockDeltas` last | dao/documents_*.dart | L (5 PRs) | high | All invariants + fuzz (10 seeds) + document_edit_guard (transitive) + regression s1..s4 suite. No edit of any moved line. |
| PR-11 | Guard: no new `.database`/`rawQuery` in `lib/screens` beyond the current 8 files (frozen list) | test/guards | S | none | Passes now |
| PR-12 | PRAGMAs (WAL, synchronous, busy_timeout) + `ensurePerformanceIndexes` (new dbVersion) + `getDocumentsPage` date predicate rewrite | database_helper.dart, migrations | M | medium (behaviour) | Parity test for the date rewrite on mixed date formats; EXPLAIN snapshot shows index use; device test |
| PR-13 | Pre-migration file backup + quick_check + recovery screen | database_helper.dart, main.dart, a screen | M | medium | Test: a forced failing upgrade on an FFI DB keeps the copy and the original data |
| PR-14 | Pagination (products, contacts, contact documents, movements), N+1 fixes, backup encode in isolate | screens/services | M each | medium (UI) | Widget tests plus the paging no-loss/no-dup test pattern from S4-01 |
| PR-15 | Report aggregates or cache (section 3.3) | services/accounting | L | high (INV-18) | Parity against `LedgerBuilder` on the fuzz DB, both report flags |

Size key: S < 300 changed lines, M 300-1,500 (mostly moved), L > 1,500 or high-risk logic.

**Merge-conflict ordering** (measured with `git diff origin/main...<branch>`):

- `ux/polish`, `ux/accounting-clarity`, `ux/less-typing`, `ux/tablet` add `getSuggestedContacts` (after :4203)
  and `getFrequentProducts` (after :5265) to `database_helper.dart`; ux/polish and accounting-clarity also add
  a `status` filter to `getDocumentsPage` (:10884-10892). So do **PR-6/PR-8 only after these merge** (or
  re-apply the hunks into the new files). ux/polish and ux/home-polish also touch `database_repair_service.dart`
  and `employee_service.dart` (no planned move).
- No overlap: `l10n/arabic-unify` (17 files, touches `database_repair_service.dart`, not `lib/database`);
  `fix/share-pdf` (pdf files + new `share_pdf_guard_test.dart`); `feat/analytics-sdk` (+3 lines in
  `analytics_guards_test.dart`, which PR-1 does not need); `feat/analytics-v2` (0 commits ahead of main).
- PR-1..PR-5 touch :51-3771 plus tests, which no open branch edits, so they can start now.

---

## 5. Measurement plan (described, not implemented)

1. **DB size report** (diagnostics screen, read-only, owner only). Show:
   - `PRAGMA page_size`, `page_count`, `freelist_count`, giving file bytes and the free %;
   - file sizes of the `.db`, `-wal` and `-shm` files;
   - `SELECT COUNT(*)` for the 10 largest tables (documents, document_items, document_payments,
     stock_movements, journal_entries, journal_lines, audit_log, price_history, products, contacts);
   - total size of attachments under app documents.

   The `dbstat` virtual table would give per-table bytes, but may not be compiled into Android's SQLite
   [not verified], so use counts as the fallback. Add a "copy report" button (text) for support.
2. **Query plans.** A debug-only diagnostics section (and the PR-2c FFI test) runs `EXPLAIN QUERY PLAN` for a
   fixed list: the documents page (with and without type/date/search), the ledger load, contact balances,
   `getStockMovements(productId)`, the period summary, audit by entity, and the warehouse on-hand. It flags
   `SCAN <table>` without an index and `USE TEMP B-TREE FOR ORDER BY`. The FFI SQLite version may differ from
   the device's, so device output is authoritative.
3. **Query timings.** In debug/profile builds only, wrap the facade methods of the hot list in `Stopwatch`
   plus `developer.Timeline.startSync/finishSync`, and log anything over 50 ms with row counts. View it in
   DevTools Timeline, or as a "slow queries (last 50)" ring buffer on the diagnostics screen. No timing code
   in release builds.
4. **Startup.** Measure:
   - `main()` start to `openDatabase` resolved (open + migrations + post-open);
   - to the first frame (`addPostFrameCallback`);
   - the deferred backfill time.

   Record them in the diagnostics screen and in the existing analytics `recordMigrationResult` only if the
   allow-list permits (analytics rules). Test on a cold start after an upgrade, and on a warm start.
5. **Large-DB fixture.** A test-only generator (FFI) that builds a DB with 20k documents, 100k items, 50k
   movements and the journal through the real `DocumentService` paths (slow but faithful), saved under the
   scratch directory. It is used for the EXPLAIN snapshots and to time PR-12/PR-15 before and after. It does
   not gate CI.
6. **Device protocol.** Use a mid-range Android phone with a copy of a real (consented) or generated DB. Run
   each scenario 3 times, cold and warm, and record the median, before and after each behaviour PR (12-15).

---

## 6. Verified vs assumed

- **Verified (read/grep):** every file:line above, group sizes/counts, guard mechanics, branch overlaps,
  absence of WAL/busy_timeout/pre-migration backup, missing fresh-vs-upgrade test, append-only triggers.
- **[not verified]:** sqflite onUpgrade transaction semantics, WAL PRAGMA details on Android, `singleInstance`,
  `dbstat`/FTS5 availability, planner choices (no EXPLAIN run yet), real-device table sizes, whether tests
  still use the 3 lib-dead document readers. No tests were run for this plan (docs only).
- **Remaining risks:** behaviour moves hidden in "mechanical" PRs (mitigated by colour-moved diffs, API
  snapshot, hardened guards); merge conflicts with UX branches (ordering above); PR-10 write paths stay high
  risk however careful the move.
