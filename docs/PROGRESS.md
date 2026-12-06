# PROGRESS

| TaskID | Title | Status | Commit | Notes |
|---|---|---|---|---|
| S1-01 | No silent journal loss (F-02) | DONE | b77918e | Always rethrow; test journal_writer_test (trigger) fails pre-fix |
| S1-02 | Hard delete only for drafts/quotations (F-06) | DONE | afbf685 | deleteDocument guard (draft/quotation/custom only); UI canDelete; 3 existing tests adapted to cancel (not weakened: still assert stock restored) |
| S1-03 | Audit event period_lock_changed (F-07) | DONE | d49a126 | setBooksClosedThrough wraps setting+audit in one txn; test fails pre-fix |
| S1-04 | Non-finite/magnitude validation (F-08) | DONE | 18d948d | MoneyUtils.maxAmount=1e12 + requireValid; applied in _validateItems, discount, paid, payments (service+DB), adjustStock; NumberInput.parse returns null for out-of-range |
| S1-05 | contactsManage guard on auto-insert contact (F-11) | DONE | d6c0077 | guard at both insert sites; sec01 test adapted (supplier pre-created; payment assertions untouched). Salesperson template already has contactsManage |
| S1-06 | adjustStock reason vs sign (F-12) | DONE | 1876e6c | check in DatabaseHelper.adjustStock; entry_correction/other stay neutral |
| S1-07 | Remove standalone recordPayment + durable payment marker (F-23) | DONE | b3b17bd | dbVersion 35: journal_entries.settlement_kind (additive) + idempotent ensureSettlementKindMarker (migration, onOpen); removed DatabaseHelper.recordPayment + postPaymentRecorded; reverseDocument uses marker (memo fallback only for unstamped NULL rows). Pre-existing: backup_restore_db_test 'safety-backup filename uniqueness' times out (30s) on this phone, also fails on baseline |
| S1-08 | Route stock_quantity writes through StockLedger (F-04) | DONE | f80a190 | 13 direct sites now call _insertStockMovement(applyToProduct:true,...) -> StockLedger; dead stock-revert block in deleteDocument removed; guard test forbids stock_quantity SQL/map writes outside stock_ledger.dart (+backup restore). Note: average_cost-only writes (price-change branch) still direct, not covered by guard |
| S1-09 | Oversold lines costed provisionally (F-05) | DONE | c7941ec | PostingService costs uncosted stocked lines at product average (known cost) and memo-marks the COGS entry '(provisional cost)'. document_items stay uncosted so reports keep flagging them unreliable. Fuzz now includes 2 non-strict seeds. NOT done: re-costing on next purchase (see Decisions) |
| S1-10 | Journal single source of truth for COGS/inventory (F-03a) | DONE | 7c2b22b | docs/DECISIONS.md D-S1-10; derived ledger uses recorded costs; v36 document_items.provisional_unit_cost (additive, idempotent, migration test); FOUND+FIXED real bug: cancelling a fully oversold invoice inflated stock (legacy restore branch) -> zero-qty marker movement. Committed together with S1-11 (inseparable) |
| S1-11 | Parity on 1140/5100/5200/3100 + fuzz (F-03b) | DONE | 7c2b22b | fuzz asserts cost accounts, 10 seeds x 100 ops (5 strict, 5 non-strict), ~60s; verifyParity already covered all accounts; INV-18 doc updated. Same commit as S1-10 |
| S1-12 | Backfill carries contact_id, explicit rounding line (F-14) | DONE | bc85b98 | derived lines carry contactId; backfill adds explicit 5900 'Rounding differences' line (new system account, dbVersion 37, idempotent ensureRoundingDifferenceAccount + migration test), audit details rounding_entries/net; verifyParity skips 5900; IS reports 5900 under operating expenses; account-count tests 14->15 |
| S1-R3 | Review C fixes (S1-14..S1-18) | DONE | ef111e0 | C-01/02/03 insertDocumentWithItems dropped Document.reference (vouchers lost it) + regression test; C-07 switch disabled until backfill done; C-09 diff text via FormatUtils; C-12 guard regex covers comments/named catches. Open P2: C-04 dead updateDocument(reference) param, C-05 reference search not Arabic-normalised, C-06 setup retry edge, C-08 prompt computes full diff at every start until dismissed, C-10 intl rounding [not verified] |
| S1-R2 | Review B fixes (S1-12..S1-14) | DONE | c43b6c5 | R1 (P0) repair no longer counts legacy standalone payment entries (would have undone real payments); R7 try/catch. Open (documented, not fixed): R3 mixed cost corrections design call, R4 'repair' displays as stock adjustment in persisted ledger, R5 5900 invisible to verifyParity |
| S1-R1 | Review fixes for S1-01..S1-11 (agent review A) | DONE | bbc924a | A-01 derived cost rounding uses currency digits; A-02 edit-down of oversold line no longer restores phantom stock (capped by net movements; legacy untracked docs unchanged); A-03 localized errors; A-04 period screen try/catch; A-05 debugPrint on posting failure; A-06 provisional cost kept on edit; A-07 provisional cost falls back to last movement cost when avg reset; A-08 message; A-09 reversals copy settlement_kind. Residual: pre-S1-09 fully oversold invoices cancel via legacy path (inflates stock) - unfixable without a marker [documented] |
| S1-13 | Journal repair tool | DONE | 1d2b713 | JournalRepairService.dryRun/apply (per-document expected-vs-actual net via JournalWriter.buildDocumentDrafts; appends one balanced 'repair' entry per drifted doc; cost-only diffs informational; closed periods reported, not corrected; audit events; permission system.repair; idempotent); 'repair' added to reverseDocument ownership; Diagnostics screen button (preview, confirm, owner re-auth, apply). Foreign-currency legacy docs out of scope |
| S1-14 | Reports switch to journal + diff report | DONE | 717ffff | JournalDiffReport (derived vs persisted, per account + net profit), owner-only JournalDiffScreen (share, switch), one-time launch prompt for owners when flag OFF, Diagnostics button; flag stays OFF for existing installs; ON only for fresh installs (LedgerService.enableForFreshInstall from business setup, only when no documents). Both modes tested |
| S1-15 | Money rounding discipline (F-13) | DONE | c43b6c5 | fuzz now asserts ALL accounts (except 5900) at zero minor-unit drift, 10 seeds; derived ledger rounds per event with currency digits (S1-R1 A-01). No further code change needed |
| S1-16 | Payment reference field | DONE | 5193d80 | v38 additive document_payments.reference + documents.reference (idempotent ensureReferenceColumns); trimmed/null-if-blank; receipts, FIFO, voucher screen, record-payment sheet fields; shown in payment list, receipt/voucher PDF, statement lines; searchable via searchDocuments |
| S1-17 | Replace swallowed catches (F-16) | DONE | 8dfcb29 | Fixed: legacy-restore journal rebuild failure now flagged (journal_parity_failed_at + log); backfill safety-backup/failure-marker/cleanup/count catches log (audit event for missing safety backup); repair safety-backup logs; payment-method 'in use' check treats unknown errors as IN USE (only missing-table = not used); product form no longer saves with an empty units list after a units load failure; last-backup writes, permission-decision audit, secure-storage delete log. Guard test caps remaining empty catches in lib/services/accounting. Left (harmless best-effort cleanup/UI, ~17 in backup_service temp/prune, image storage, analytics, license cosmetic) - license_service.dart:500/553 invalidateCache-inside-notification catch reported, not changed (licensing off-limits unless proven bug) |
| S1-18 | Hard-coded strings / toStringAsFixed (F-17/F-18) | DONE | 25648e4 | FormatUtils.formatMoney/formatDecimal/formatPercent (unit-tested); all 17 toStringAsFixed sites in screens/widgets replaced; Arabic literals moved to l10n (4 new getters), 'ج.س' fallbacks removed; guard test scans lib/screens+lib/widgets (only settings_screen language endonym allowed). NOT done: ~25 `?? 'SDG'` code fallbacks and isArabic?'..' ternaries with English+Arabic literals in screens (both languages present, not a missing translation) - listed in inventory_s1.md |
| S1-19 | Stage 1 closeout | DONE | ef111e0 | AUDIT_REPORT section 8 statuses, CHANGELOG Unreleased (Stage 1), PROGRESS |
| S2-01 | Returns foundation | DONE | 10d8d45 | v39 original_document_id/original_item_id + return perms (granted to holders of *.cancel); DocumentService.createReturn -> _insertReturnTxn (qty cap, snapshot from original, StockLedger at original cost, purchase return via _assertSaleStockAvailable); no posting until S2-02 (D-S2-01, derived ledger mirrors); cancel/edit of returns and of originals with returns refused |
| S2-R1 | Review fixes for returns foundation | DONE | c14e88f | cumulative minor-unit allocation (no negatives, exact completion, header identity), shared _resolveIncomingAverage, line-paired original cost lookup (ORDER BY id), purchase return removes purchased qty, ErrorUtils maps ReturnDocumentException, documents_screen icons. Negative-value rule revised in S2-02 |
| S2-02 | Returns posting rules | DONE | b83f6b7 | D-S2-02: sales/purchase return entries + return_cogs, return_credit payment rows on original (AR/AP reconcile), refund excess (upfront settlement), cancel of returns (stock re-reversal, reversal rows, append-only journal reversal); derived ledger/backfill/repair/reverse ownership cover returns; fuzz interleaves returns (10 seeds zero drift) |
| S2-R2 | Review fixes for returns posting | DONE | c87ee22 | D-S2-R2: return payment rows excluded from all cash/payment sums (nonReturnPaymentSql), refunds counted as cash out/in by method, credit/reversal rows method+notes null; purchase return at current avg credits 1140 only with removed value (rest to 5100, mirrored in derived), movement cost = actual; sales-return cancel refused if avg fell below return cost; refund needs payments.record, default cash; header follows stored line totals after cancels; fuzz asserts 1140>=0 (strict). Deferred: net-of-returns sales/VAT reports (S2-15), statement label |
| S2-03 | Returns UI | DONE | 106e24b | CreateReturnScreen (lines+qty capped by remaining, return-all, refund method, reason, preview via shared pure ReturnAllocator = create path), Return action on issued invoice/purchase gated by sales.return/purchases.return, linked returns / original shown on detail, edit/copy hidden for returns, documents filter chips, PDF title Credit/Debit Note, ScreenAccessPolicy (salesView; type permission in screen+service). Not done: original number on return PDF, widget test of the screen |
| S2-04 | Credit limit | DONE | 6d00819 | D-S2-04: v40 contacts.credit_limit (ensureCreditLimitColumn + migration test); _enforceCreditLimitTxn in insert/update/issue txns on credit ADDED (edit adding none never refused); warn default (audit credit_limit_exceeded_warning), block via app_settings credit_limit_block (Financial Settings, settings.manage, audited) + sales.override_credit_limit (audited); limit only via setContactCreditLimit (contacts.set_credit_limit, audited; Contact.toMap excludes it). UI: CreditLimitPrompt in invoice/POS/issue; edit screen retries with override on block. Test found+fixed edit check bug. Gaps: edit screen no pre-warning in warn mode; unapplied customer deposits not netted (S2-06); contact save + limit are 2 txns |
| S2-05 | Expense categories | DONE | 4210771 | D-S2-05: v41 expense_categories (8 AR+EN seeds by code, INSERT OR IGNORE) + documents.category_id; only standalone expense vouchers (DB validates type/no contact/active); report ExpenseCategoriesReportScreen (expenses.view) + add (expenses.manage_categories, audited); backup export/restore. Not done: editing category on existing voucher, rename/hide UI (DB setExpenseCategoryActive exists) |
| S2-R3 | Review fixes returns UI | DONE | eb66790 | D-S2-R3: P1-1 refusal kept (explicit code + escape, tolerance) not auto-cost-adjust; P1-2/3, P2-1..P2-6 fixed; P2-5 fuzz already asserts 1140/5100 in non-strict seeds (all accounts hard), only clamp aligned. Allocator probe found real -1 deltas pre-fix |
| S2-06 | Customer deposits apply flow | DONE | 1e54052, 2c1d7de | D-S2-06: v42 document_payments.reverses_payment_id (ensureDepositReversalColumn + migration test); deposit_applied row (non-cash, excluded via nonReturnPaymentSql) + deposit_application entry Dr2130/Cr1130 keyed by payment row id; cancel = deposit_reversal row + reverseSourceEntries; derived/backfill/persisted loader mirror; invoice cancel auto-reverses; receipt cancel/edit + draft issue post-check balance>=0; invoice paid/contact locked; credit limit nets deposits; sales.apply_deposit (accountant/manager); UI detail menu + payment history cancel + post-save offer. Fuzz: 3rd generator (deposits) + 1130/2130 per-customer checks (mutation: dropping auto-reversal on invoice cancel caught) |
| S2-07 | Supplier statements | DONE | 9c5f3bc | D-S2-07: one generator (isSupplier) + supplier labels in dialog/PDF; entry from supplier detail + Suppliers report (shared showGated). Found+fixed: statement dialog used the legacy path (no payment rows) -> applied deposits counted twice, S2-R3 return label never shown; now loadPayments. Gap: unallocated supplier payment shown as payment though journal books 6100 |
| S2-08 | Cash shifts | DONE | 03d7906 | D-S2-08: v43 cash_shifts (partial unique index one open per user) + documents.shift_id; expected = opening + user's cash-method movements in [opened_at, closed_at] (period-summary rules, nonReturnPaymentSql, refunds, cancelled excluded); difference frozen on close, no journal; shifts.open/close/view_all (salesperson open/close, accountant all, manager all), audit; CashShiftScreen (home + POS app bar), require_open_shift (Financial Settings, default off, audited) links POS sales; daily closing lists shifts; backup. Gaps: back-dated documents fall outside the window; old backups keep current shifts |
| S2-09 | Stocktake maker/checker | DONE | 56539bd | D-S2-09: v44 stocktake_sessions submitted_by/at, approved_by/at + status 'submitted'; stocktake_approval_required (default off) + stocktake_self_approval; submit=stocktake.manage, approve/reject=stocktake.finalize(+stock.adjust), approve reuses finalize body (StockLedger, period lock); checker != maker in multi-user unless self-approval; single-user always; audit; counts frozen when not in progress (also completed: pre-existing hole closed). No new permission (existing seeded ones). Gap: maker can still cancel a submitted session |
| S2-10 | Business alerts | DONE | bc3863a | D-S2-10: BusinessAlertsService (offline, on demand) 5 alerts, permission per alert, toggles alert_<type>_enabled + alert_overdue_days (settings.manage, audited); home card (loaded async after dashboard; awaiting it broke audit_ux_05), BusinessAlertsScreen (public, filtered) + Financial Settings link. No notifications: no plugin in pubspec. Gap: no snooze/dismiss; credit-limit alert is O(customers with limit) queries |
| S2-R4 | Review fixes for deposit application | DONE | 58d1f78 | D-S2-R4: deposit timeline check (apply + receipt cancel/edit + draft issue), invoice date edit vs applications, receipts on draft invoices refused + issuing draft with legacy linked receipt refused (verified real parity break 1130 6000 vs 10000), eligible() base currency, prefill floored to minor units, toMap reverses_payment_id, v45 index + ensureStage2Permissions. Not added to fuzz (case now refused; regression test + mutation check instead). Gap: legacy timeline violations now block later receipt edits of that customer |
| S2-11 | Bluetooth thermal printing | TODO | | |
| S2-12 | Installments | TODO | | |
| S2-13 | Price/cost history | TODO | | |
| S2-14 | Post-dated cheques | TODO | | |
| S2-15 | Stage 2 closeout | TODO | | |
| S3-01 | Table-driven chart of accounts | TODO | | |
| S3-02 | CoA management UI | TODO | | |
| S3-03 | Account per payment method | TODO | | |
| S3-04 | Bank/wallet reconciliation | TODO | | |
| S3-05 | General ledger drill-down | TODO | | |
| S3-06 | Manual journal entries | TODO | | |
| S3-07 | Owner equity & drawings | TODO | | |
| S3-08 | Opening-balances wizard | TODO | | |
| S3-09 | Year-end closing | TODO | | |
| S3-10 | VAT return view | TODO | | |
| S3-11 | Statement of cash flows | TODO | | |
| S3-12 | Fixed assets & depreciation | TODO | | |
| S3-13 | Budgets | TODO | | |
| S3-14 | Accountant export pack | TODO | | |
| S3-15 | Settings IA cleanup | TODO | | |
| S3-16 | Stage 3 closeout | TODO | | |
| S4-01 | Performance / pagination | TODO | | |
| S4-02 | Split god objects | TODO | | |
| S4-03 | Warehouses/branches | TODO | | |
| S4-04 | Batch/lot/expiry | TODO | | |
| S4-05 | FIFO costing option | TODO | | |
| S4-06 | Variants and bundles | TODO | | |
| S4-07 | Document attachments | TODO | | |
| S4-08 | Orders / delivery notes / POs / GRN | TODO | | |
| S4-09 | Employees light | TODO | | |
| S4-10 | Multi-business | TODO | | |
| S4-11 | Sync design only | TODO | | |
| S4-12 | Import helpers | TODO | | |
| S4-13 | Labels, onboarding, forecasting-lite | TODO | | |
| S4-14 | Final closeout | TODO | | |

## Decisions

- RELEASE (user request, end of run): prepare version bump, AR/EN notes (<=500 chars), CHANGELOG, local git tag. Building/uploading to Google Play is NOT possible from this phone (no flutter build, no signing keys): left for CI/PC.

- S1-09: provisional cost lives only in the journal (no new document_items column, no change to report reliability semantics: 3 cost sites + several SQL rely on total_cost IS NULL). Re-costing when the next purchase arrives is NOT implemented: the estimate stands (cancel/edit reverse it exactly). Book inventory can go below physical until the purchase is recorded; true-up needs reversal+repost per affected invoice, left for a later task. Edits of legacy null-cost invoices now also get COGS at current average.

- S1-07: kept a NULL-marker memo fallback in reverseDocument for rows not yet stamped (e.g. restored older backup before next open). Restore path not separately hooked; onOpen backfill covers it [not verified for restore without reopen].

- S1-04: MoneyUtils.round/toMinorUnits stay total (NaN/inf -> 0) because many callers rely on it; validation is done at boundaries via requireValid. Cap 1e12.

- S1-02: custom docs also remain deletable (non-posting). Dead stock-reversal code inside deleteDocument left for S1-08.
- S1-01: chose fail-the-transaction for every posting failure (not repair queue). Risk: a posting bug blocks the sale instead of silently skipping; accepted per task spec. Audit/flag writes dropped because the txn rolls back.

## Handoff

- WORKTREE: another session switched ~/projects/waraqatak to branch feat/analytics-sdk. Stage work continues on `main` in the git worktree ~/projects/waraqatak-main (needs build/native_assets + .dart_tool/{hooks_runner,native_assets,native_assets.yaml} copied from the main checkout to run sqlite tests). S1-16 was swept into 12485bb on feat/analytics-sdk and cherry-picked here.

- TEST RUNNER: use `tool/run_test.sh <files...>` with the Bash timeout param 600000 (foreground). It prints `RESULT <file> :: <summary> (exit N)` and `ALL DONE`. Do NOT use background jobs/Monitor (unreliable here).

- Baseline: commits cd095cf, 59b67e2 (P0 fixes F-01/F-01b), 4c90309 (docs). 25 related test files green at baseline.
- Gotcha: shell `find`/`grep` are broken shell functions; run `unset -f find grep rg` first in every Bash call.
- DB tests run with `flutter test <file>` (sqflite FFI works in Termux).
