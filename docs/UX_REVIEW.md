# Waraqatak — UX Review (UX-1 / Phase 2)

Date: 2026-12-12 · Base: `main` d000c12 (1.5.0+33, dbVersion 66) · Branch `ux/review` · Method: static code reading only.
Nothing was run (no app, emulator, screenshot or Flutter tooling). Every layout, overflow, contrast or text-scale claim is a
code-based prediction and is **[not verified on device]** unless the line says "code fact". Every finding cites `file:line`.

Legend — **P0** blocks a core task, risks a wrong amount, or silently books money to the wrong account ·
**P1** clear friction or confusion on a frequent path · **P2** polish / consistency. Effort **S** ≤ ½ day · **M** 1–3 days · **L** > 3 days.
Personas — **O** owner/normal user · **A** accountant · **C** cashier (the closest seeded role is the salesperson template,
`lib/services/access/access_seeder.dart:15-33`).

---

## 1. What already exists (checked before recommending)

| Capability | Evidence |
|---|---|
| NavigationRail ≥ 600 dp, labels always shown, extended rail ≥ 1000 dp | `lib/screens/main_shell.dart:171-202`, `lib/widgets/responsive.dart:11-17` |
| Max content width 840 dp on ~80 screens | `ResponsiveCenter`, `lib/widgets/responsive.dart:29-57` |
| Two-pane POS (products + 400 dp cart) at ≥ 840 dp | `lib/screens/quick_sale_screen.dart:1267,1395-1403` |
| Amount field: Arabic digits, live thousands grouping, ×10…×1,000,000 multiplier chips | `lib/widgets/amount_field.dart:7-11,57,179` |
| POS: cash-suggestion chips, "exact" chip, change, credit/partial modes, held carts (20, 7 days), frequently-sold chip, barcode, undo on clear cart | `quick_sale_screen.dart:2069,2351-2373,1144,2256-2314,899-926,1513,1293,1047` |
| Payment sheet prefilled with the remaining balance + "pay full balance" | `lib/screens/document_detail_screen.dart:1786-1791,1853-1868` |
| Dirty-guards (PopScope) on invoice, POS, product and contact forms | `invoice_screen.dart:416-424`, `quick_sale_screen.dart:1269-1277` |
| Shared states: `AppEmptyState`, `AppErrorState`, `AppLoadingView`, `AppConfirmDialog`, `AppSnackBar.showUndo` | `lib/widgets/app_*.dart` |
| 48 dp minimum on Material buttons, Tajawal type scale | `lib/theme.dart:75,113`, `lib/widgets/app_design_tokens.dart:56` |
| Permission-filtered Reports list and Accounting-tools hub | `lib/screens/reports_screen.dart:336-342`, `lib/screens/accounting_tools_screen.dart:149-162` |
| Sensitive re-auth on period lock | `lib/screens/period_closing_screen.dart:72,103` |
| Debounced search bar (300 ms) | `lib/widgets/app_search_bar.dart:11,20` |
| Business alerts card on home | `lib/screens/home_screen.dart:672-698` |

Prior UX pass (`docs/ux_final_report.md`, `docs/ux_skipped.md`) is respected: "undo cancel" stays rejected (ux_skipped #3); this review proposes a clearer
confirmation step instead.

---

## 2. Cross-cutting findings

| ID | Sev | Persona | Problem | Fix | Eff |
|---|---|---|---|---|---|
| X-01 | **P0** | O A C | The **default payment method** set in Payment methods (`payment_methods_screen.dart:90,303`, model `payment_method.dart:7`) is honoured only by POS (`quick_sale_screen.dart:423-425`). Invoice hard-codes `'cash'` (`invoice_screen.dart:50,118-120`), voucher takes the first method (`voucher_screen.dart:107,228`), the record-payment sheet takes the first method (`document_detail_screen.dart:1792-1794`). Since S3-03 each method maps to its own account, a shop whose default is Bankak silently books bank money to cash (code fact for the defaults; the wrong-account effect follows from S3-03). | One helper `PaymentMethodDefaults.pick(methods, lastUsed)` → order: last-used for this screen (SharedPreferences) → `isDefault` → first. Use it in all four places. Regression widget test per screen. | S |
| X-02 | **P0** | O A C | **Truncated money on cards**: `AppMetricCard` renders the value with `maxLines: 1, overflow: ellipsis` (`lib/widgets/app_metric_card.dart:71-79`); home puts 6 of them two-per-row (`home_screen.dart:518-589`), also used in 7 reports (aging, customer, daily closing, purchases, sales, supplier, tax). SDG totals in the millions ("12,345,678 ج.س") at 360 dp × 1.3 scale will show "12,345,6…" — a wrong-looking figure. [not verified on device] | Replace ellipsis by `FittedBox(fit: scaleDown)` with a floor (min 0.75) then wrap to 2 lines; on < 400 dp switch the grid to 1 per row when `textScale > 1.15`. Golden test at 360 dp / 1.3. | S |
| X-03 | P1 | C | **Actions shown that fail late.** Only screens wrapped in `ScreenAccessGate` enforce `ScreenAccessPolicy` on entry (`lib/widgets/access/screen_access_gate.dart:66`); Invoice, Purchase, Quotation, Voucher, Custom doc, Documents and Customers are not wrapped (grep: 0 gates). Home shows "Create invoice" and the "Other document" sheet (purchase, quotation, receipt, expense, custom) with no permission filter (`home_screen.dart:449-475,213-286`); Documents tab chips list every type (`documents_screen.dart:180-188`); shell tabs are not filtered (`main_shell.dart:146-152`). A cashier fills a purchase form and is refused at save. | Filter entry points with `ScreenAccessPolicy.canAccess(Type)` / `AccessGuard.can` (home buttons, other-doc sheet, doc-type chips, shell tabs) and wrap the 7 screens in `ScreenAccessGate`. | S |
| X-04 | P1 | all | **No smart customer picker anywhere.** `ContactAutocompleteField` returns nothing for an empty query (`lib/widgets/contact_autocomplete_field.dart:103-104`), has no recent/frequent list, no "add «typed name» as new customer", no autofocus. Used by invoice (`invoice_screen.dart:497`), POS sheet (`quick_sale_screen.dart:789`), voucher (`voucher_screen.dart:528`). Credit sale requires a customer (`quick_sale_screen.dart:1097-1100`, `invoice_screen.dart:308-316`), so a new credit customer forces leaving the sale. | Show last 5 used + top 5 by sales on focus; last option "＋ Add «name»" opening a minimal sheet (name, phone; `contacts.manage` gated) that returns the contact. Autofocus in the POS sheet. | M |
| X-05 | P1 | all | **Numeric entry without grouping/multipliers** on accounting screens: plain `TextField` + `numberWithOptions` in cheques (`cheques_screen.dart:398`), manual journal (`manual_journal_screen.dart:333,347`), opening balances (`opening_balances_screen.dart:154`), fixed assets (`fixed_assets_screen.dart:305,343,450`), reconciliation (`bank_reconciliation_screen.dart:112,122,367`), budgets (`budgets_screen.dart:120`), employees (`employees_screen.dart:112`), installments (`lib/widgets/installment_plan_dialog.dart:118`). | Swap to `AmountField` (already handles Arabic digits + grouping). | S |
| X-06 | P1 | A | **No accounting effect visible on a posted document.** Detail screen shows header, parties, lines, payments (`document_detail_screen.dart:985-1160`) but never the journal lines it produced; the ledger links to documents (S3-05) but not the reverse. | One line under the header card: e.g. "مدين: الصندوق 5,000 · دائن: المبيعات 4,348 · ضريبة 652" built from the entries of `JournalEntry.linkedDocumentId`; tap → account ledger. Gate the line by `reports.view_financials`; plain wording in basic mode (X-07). | M |
| X-07 | P1 | O | **No basic/advanced wording mode.** Accounting labels are textbook terms ("ميزان المراجعة", "الميزانية العمومية", "قائمة الدخل", `lib/localization/app_localizations.dart:2322-2325`); no mode switch exists (grep `basicMode|simpleMode`: none). | Setting "Show accounting terms" (default OFF for new installs without the accountant role). OFF: plain labels ("أرباحك وخسائرك", "ما تملكه وما عليك", "مراجعة الأرصدة") with the technical term as subtitle. | M |
| X-08 | P1 | all | **Validation via snackbar instead of inline**: invoice "customer required" (`invoice_screen.dart:308-316`), "add items" (`:270-276`), payment sheet amount ≤ 0 / overpayment (`document_detail_screen.dart:1923-1943`), POS credit without customer (`quick_sale_screen.dart:1097-1100`). Snackbar text disappears and points at no field. | Use `errorText` on the field + disable primary button with a reason line; keep snackbar only for server/DB errors. | S |
| X-09 | P1 | O C | **No "backup overdue" signal outside Settings.** Backup status only in Settings (`settings_screen.dart` `_buildBackupStatusTile`); `BusinessAlertType` has no backup alert (`lib/services/business_alerts_service.dart:15-23`). On an offline-only phone, device loss = data loss. | Add alert `backupOverdue` (> 7 days, owner/`backup.create`) to the existing alerts card. | S |
| X-10 | P2 | all | 167 hard-coded `fontSize` 9–11 in screens/widgets (top: `stock_movements_screen.dart` 11, `advanced_inventory_analytics_screen.dart` 8, `pos_product_tile.dart` 7); POS filter chips at 11 (`quick_sale_screen.dart:1504,1516,1530`). Below 12 sp Arabic Tajawal is hard to read. | Floor at `labelSmall` (11) only for badges, 12 elsewhere; lint in `hardcoded_text_and_number_format_guard_test`. | M |
| X-11 | P2 | all | Inconsistent confirmations: raw `AlertDialog` in year-end (`year_end_closing_screen.dart:73-89`), manual journal (`manual_journal_screen.dart:72`), cash shift (`cash_shift_screen.dart:81`) vs `AppConfirmDialog` elsewhere; raw `showDatePicker` in year-end (`:140`) vs `AppDatePicker`. | Route all through `AppConfirmDialog` / `AppDatePicker`. | S |
| X-12 | P2 | all | Empty states as bare `Center(Text)` in 14 places (e.g. `manual_journal_screen.dart:136`, `fixed_assets_screen.dart:247`, `attachments_screen.dart:99`, `stocktake_history_screen.dart:65`); raw exception text in stocktake (`stocktake/stocktake_screen.dart:115,571`). | `AppEmptyState` with an action; `ErrorUtils.getFriendlyErrorMessage`. | S |
| X-13 | P2 | all | Success confirmation inconsistent: some actions reload silently (installment cancel `document_detail_screen.dart:600-603`, deposit apply `:661-663`), others show "operation successful". | Success snackbar for every committing action, with the document number. | S |
| X-14 | P2 | all | Sub-48 dp targets: POS hint close 32 dp (`quick_sale_screen.dart:1480-1483`); 27 `VisualDensity.compact` uses incl. "pay full balance" (`document_detail_screen.dart:1854-1857`) and active-only chip (`customers_screen.dart:253-263`). | Remove compact density on tappables or wrap in 48 dp hit area. | S |

---

## 3. Per screen

### 3.1 Shell & navigation (`main_shell.dart`)
| ID | Sev | Problem | Fix | Eff |
|---|---|---|---|---|
| N-01 | P1 | Five tabs Home/Documents/Customers/Products/Settings (`main_shell.dart:146-152`); the cashier's main action (Quick sale) lives only on Home (`home_screen.dart:429-447`). Rail has no leading action. | Rail `leading:` FAB "Quick sale" (≥ 600 dp); on phones keep Home button but see H-01. | S |
| N-02 | P2 | Tabs not filtered by permission (see X-03); a user without `contacts.view` still gets the Customers tab. | Build `destinations` from `ScreenAccessPolicy.canAccess`. | S |
| N-03 | P2 | No quick user switch for shared counters: lock-now lives in Users list popup (`access/users_list_screen.dart:300,329`, needs `users.manage`); others must use Settings → Logout (`settings_screen.dart:1133-1140`). | Avatar button in Home app bar: "Lock / switch user" for everyone when multi-user is on. | S |

### 3.2 Home (`home_screen.dart`)
| ID | Sev | Persona | Problem | Fix | Eff |
|---|---|---|---|---|---|
| H-01 | P1 | C | Cashier home = two primary buttons + "Other document" + date chips + reports + shift + recent docs. Date chips (`:480-509`) render even when totals are hidden by `dashboard.view_totals` (`:513`), so they filter nothing visible. | Cashier home (no `dashboard.view_totals`): big Quick sale, Receipt, Shift status card (open/close + expected cash), today's own sales count; hide date chips. | M |
| H-02 | P1 | O | Amounts truncate (X-02). Six cards two-per-row also push "recent documents" below the fold at 360 dp. | X-02 fix + collapse payments in/out into one "cash movement" card on phones. | S |
| H-03 | P1 | C | "Other document" sheet unfiltered, Pro badge always shown on Purchase even for Pro users (`:237`). | Filter by permission; show badge only when locked. | S |
| H-04 | P2 | O | No "repeat last invoice" (copy exists only inside detail menu, `document_detail_screen.dart:925-935`). | Long-press on a recent document → Copy / Record payment / Share. | S |
| H-05 | P2 | tablet | Single 840 dp column (`:412`); on landscape tablets KPIs + recent docs + alerts could sit in two columns. | `LayoutBuilder` ≥ 900 dp: KPIs left, recent docs/alerts right. | M |

### 3.3 Quick sale / POS (`quick_sale_screen.dart`)
| ID | Sev | Persona | Problem | Fix | Eff |
|---|---|---|---|---|---|
| P-01 | **P0** | C | **Phone cart sheet is too tall to fit.** Sheet = fixed `SizedBox(height: 0.85 × screen)` inside `Padding(bottom: viewInsets)` (`:1741-1745`); the non-scrolling payment block below the cart list holds segmented mode, discount + received, suggestion chips, method chips, 2–7 total rows and a 54 dp button (`:2246-2460`). At 360×640 and 1.3 scale this leaves only a few dp for cart lines; when the received-amount keyboard opens the column overflows and Complete-sale can be clipped. [not verified on device] | Make the payment block a `DraggableScrollableSheet`/`CustomScrollView` with the Complete button pinned in `bottomNavigationBar`; collapse discount, suggestions and totals into one expandable "Payment details" row; drop the fixed height. Widget test at 360×640, textScale 1.3, keyboard inset 260. | M |
| P-02 | P1 | C | Search field has no `autofocus`/`FocusNode` (`:1421-1443`), and no refocus after `_addByCode`. Hardware/Bluetooth barcode wedges and fast typing need permanent focus. | `FocusNode` + autofocus on open and after each add/scan/sale; setting "keep keyboard closed" for scanner users (`TextInputType.none` toggle). | S |
| P-03 | P1 | tablet | Two-pane only at ≥ 840 dp (`:1267`): 600–839 dp portrait tablets and many landscape phones get the phone sheet. | Lower threshold to 600 dp with cart width `clamp(320, 0.4 × w, 420)`. | S |
| P-04 | P1 | C | Required open shift (`require_open_shift`, `cash_shift.dart:72`) is not checked on POS entry (grep `isOpenShiftRequired` in screens: only Financial settings); the cashier builds the whole cart and is refused at Complete. | On load: if required and no open shift → banner with "Open shift" (amount sheet) before the first add. | S |
| P-05 | P1 | C | Customer picker sheet (`:766-801`): empty until typing, no recents, no inline add (X-04); selecting "Credit" opens it automatically (`:2293-2296`) — dismissing leaves credit mode with no customer. | X-04 + revert to "Cash" on dismiss. | S |
| P-06 | P1 | C | POS remembers no last-used method; default only (`:423`). Wallet-heavy shops (Bankak) tap every sale. | Persist last method per user (X-01 helper). | S |
| P-07 | P2 | C | Three-segment mode with icons (`:2256-2286`) at 360 dp/1.3 → labels likely truncated. [not verified on device] | Icon-over-label segments or `Wrap` of ChoiceChips. | S |
| P-08 | P2 | C | No "repeat last sale" / quick re-add of previous ticket. | "Last sale" chip in held-carts dialog. | S |
| P-09 | P2 | C | Done dialog (`:1178-1210`) is modal with `barrierDismissible: false`; a busy counter wants auto-return. | Option "auto new sale after 3 s" with print/share still available in a snackbar. | S |

### 3.4 New invoice / purchase / quotation (`invoice_screen.dart`, `purchase_screen.dart`, `quotation_screen.dart`)
| ID | Sev | Persona | Problem | Fix | Eff |
|---|---|---|---|---|---|
| I-01 | **P0** | O A | Default method ignored (X-01, `invoice_screen.dart:50,118-120`). | X-01. | S |
| I-02 | P1 | O A | No document date on create: invoice and purchase always save `DateTime.now()` (`invoice_screen.dart:363`; purchase/invoice absent from date-picker users list, quotation has one). Entering yesterday's sale or a late supplier bill needs save + edit. | Date row (default today, chip "yesterday"); respects period lock message inline. | S |
| I-03 | P1 | O | Free-text customer is accepted (`:354-358`) but credit needs a real contact (`:308-316`) — error only at save (X-08); no inline add (X-04). | X-04 + inline error under the field when payment ≠ full. | S |
| I-04 | P1 | O | Item entry: one blank row added on open (`:76,124`), product picker empty until typing (`product_autocomplete_field.dart:84-86`), no recents. | Show recent/frequent products on focus (reuse POS `_frequentProductIds` query). | S |
| I-05 | P2 | O | Selecting "Partial" prefills **paid = total** (`invoice_screen.dart:696-701`), so "partial" saves as fully paid unless edited. | Prefill empty with focus, or half like POS (`quick_sale_screen.dart:2297-2306`). | S |
| I-06 | P2 | O | Payment segmented labels in `FittedBox` at 12 sp (`invoice_screen.dart:651-680`) shrink further at large scale. | Same fix as P-07. | S |
| I-07 | P2 | tablet | Long single form (`:490-789`); on ≥ 900 dp put lines left, payment/totals right. | Two-column layout via `LayoutBuilder`. | M |

### 3.5 Documents list & detail (`documents_screen.dart`, `document_detail_screen.dart`)
| ID | Sev | Persona | Problem | Fix | Eff |
|---|---|---|---|---|---|
| D-01 | P1 | O A | Documents tab has no create action (no FAB, `documents_screen.dart:143-157`). | Extended FAB "New" → same type sheet as home (filtered, X-03). | S |
| D-02 | P1 | tablet | No master–detail: every tap pushes a full route (`:319-327`); on landscape tablets the 840 dp column wastes half the screen. | ≥ 1000 dp: list 380 dp + `DocumentDetailScreen` body in the right pane (extract body widget). Same pattern for customers/products. | L |
| D-03 | P1 | A | Status filter missing: chips cover type + unpaid + date (`:180-216`); no draft / issued / cancelled filter, filters not remembered between app starts. | Add status chips; persist last filter per user. | S |
| D-04 | P1 | A | Accounting effect not shown (X-06). | X-06. | M |
| D-05 | P1 | C | Cancel offered whenever not draft/cancelled (`document_detail_screen.dart:753`) without checking `sales.cancel`/`purchases.cancel` (service refuses later); edit is checked (`:776-783`). | Gate `canCancel` like `canEdit`. | S |
| D-06 | P1 | all | Record-payment sheet: method = first (`:1792`, X-01); validation by snackbar (`:1923-1943`, X-08); no quick partial chips. | X-01, inline errors, chips "½", "remaining", last 3 amounts. | S |
| D-07 | P2 | A | Cancel dialog explains the consequence only through `CancelPaidDocumentDialog` (`:340`) for paid docs; unpaid cancel gets generic text. | Confirmation lists effects: "stock returned: 3 items · reversal entry dated dd/MM · cannot be undone". | S |
| D-08 | P2 | all | 9-item overflow menu (`:860-980`) mixes frequent (copy, return) and rare (thermal ESC/POS, attachments). | Promote Return/Copy to visible buttons under the header; rest in menu. | S |

### 3.6 Customers & suppliers (`customers_screen.dart`, `customer_detail_screen.dart`, `contact_form_screen.dart`)
| ID | Sev | Persona | Problem | Fix | Eff |
|---|---|---|---|---|---|
| C-01 | P1 | O | List cards show name/phone but **no balance** (`customers_screen.dart:338-420`, grep "balance": none) — "who owes me" needs the aging report. | Balance on the card (gated `contacts.view_balances`), sort "highest balance". | M |
| C-02 | P1 | O C | Customer detail has "Create invoice" + statement (`customer_detail_screen.dart:495-517`) but **no "Receive payment"** (grep receipt/voucher: none) — the most frequent action for a debtor. | Primary button "Receive payment" → `VoucherScreen(paymentReceipt, contact)` with FIFO prefill; secondary "New invoice". | S |
| C-03 | P1 | O | No WhatsApp reminder from the customer (exists only in aging, `reports/aging_report_screen.dart`). | "Remind on WhatsApp" with balance text, same builder as aging. | S |
| C-04 | P2 | tablet | No master–detail (see D-02). | D-02 pattern. | M |

### 3.7 Products & inventory (`products_screen.dart`, `product_form_screen.dart`, `inventory_screen.dart`, `stocktake/`)
| ID | Sev | Persona | Problem | Fix | Eff |
|---|---|---|---|---|---|
| PR-01 | P1 | O | Product form is one 2,135-line page with 6 cards (`product_form_screen.dart:1316,1378,1545,1831,1977,2053`); only name and price are required (`:1416,1639`) but everything is shown at once. | "Quick add" (name, price, cost, opening stock) with "More details" expansion; "Save & add another". | M |
| PR-02 | P1 | O | No inline "add product" from invoice/POS when search or barcode finds nothing (POS shows "not found", `quick_sale_screen.dart:1549-1551`; products list already offers it after scan, `products_screen.dart:148`). | Same "create with this barcode/name" action in POS and item form. | S |
| PR-03 | P2 | O | Stocktake shows raw exception text (`stocktake/stocktake_screen.dart:115,571`). | X-12. | S |
| PR-04 | P2 | tablet | Products list single column (`products_screen.dart:351`); grid/master-detail at ≥ 840 dp. | D-02 pattern. | M |

### 3.8 Payments, cash shifts, cheques (`cash_shift_screen.dart`, `cheques_screen.dart`, `voucher_screen.dart`)
| ID | Sev | Persona | Problem | Fix | Eff |
|---|---|---|---|---|---|
| S-01 | P1 | C | Close shift dialog shows expected cash but **no live difference** while typing counted cash, and no second confirmation although the difference is frozen on close (`cash_shift_screen.dart:163-197`). Empty amount is sent as −1 (`:121`) and surfaces as a service error. | Live "difference: −2,000 (short)" under the field, disable Save on empty, confirm with the figures. | S |
| S-02 | P1 | C | Opening cash not prefilled from the last closing count (`:148-161`). | Prefill with last `countedCash` of this user. | S |
| S-03 | P2 | C | No shift report to print/share at close (daily closing exists separately). | "Share shift summary" on the closed-shift tile (PDF 80 mm builder). | M |
| S-04 | P1 | A | Cheque party and linked document are plain dropdowns of **all** contacts/docs (`cheques_screen.dart:350-380`), amount without grouping (`:398`). | Reuse contact autocomplete (X-04) + `AmountField`. | S |
| S-05 | P1 | all | Voucher default method = first (`voucher_screen.dart:107,228`, X-01). | X-01. | S |

### 3.9 Returns (`create_return_screen.dart`)
| ID | Sev | Problem | Fix | Eff |
|---|---|---|---|---|
| R-01 | P2 | Return entry starts from the original's detail menu only (`document_detail_screen.dart:914-924`); a cashier with a receipt number must search Documents first. | "Return" button on POS app bar → search by number/barcode on receipt. | M |
| R-02 | P2 | Quantity fields plain numeric (`create_return_screen.dart:380`) with no ± stepper like POS. | Reuse `_QtyStepper`. | S |

### 3.10 Reports (`reports_screen.dart`, `reports/*`)
| ID | Sev | Problem | Fix | Eff |
|---|---|---|---|---|
| RP-01 | P1 | Amount cards truncate (X-02) in 7 reports. | X-02. | S |
| RP-02 | P2 | ~17 reports in one long list (`reports_screen.dart:316-420`), no favourites/recent, no grid on tablets. | "Pinned" section (per user) + 2-column grid ≥ 840 dp. | S |
| RP-03 | P2 | Shared date range is session-only (`reports/reports_date_scope.dart:5-9`, resets to this month). | Persist last range per user. | S |

### 3.11 Accounting (journal, trial balance, period close, aging, reconciliation, year-end)
| ID | Sev | Persona | Problem | Fix | Eff |
|---|---|---|---|---|---|
| AC-01 | P1 | A | Accountant tools are split: statements under Reports → Accounting (`reports_screen.dart:135-147`), tools under Settings → Accounting tools (`settings_screen.dart:462-470`); the hub lacks trial balance, aging, cheques, shifts (`accounting_tools_screen.dart:42-135`). | Add "Statements" group (accounting screen tabs, aging, cash flow) to the hub and expose the hub on Home for users with `reports.view_financials` (one tap). | S |
| AC-02 | P1 | A | Year-end close **locks the books** (S3-R3) but uses a plain dialog, no re-auth (`year_end_closing_screen.dart:71-89,172-185`), while period lock re-authenticates (`period_closing_screen.dart:72`). | `SensitiveActionGate.confirmOrReauthenticate` + summary (net profit, lock date) in the dialog. | S |
| AC-03 | P1 | A | Manual entry: account picked from a non-searchable dropdown (`manual_journal_screen.dart:309`) of 20+ accounts; total row shows only an icon for balance (`:377-387`) and Save is enabled when unbalanced (`:388-391`). | Searchable account picker (code + name), "difference: X" in red, "fill difference" button on the last line, disable Save until balanced. | S |
| AC-04 | P1 | A | Reconciliation is one long column: statement lines then book transactions (`bank_reconciliation_screen.dart:545-604`); delete line `IconButton` has no tooltip or confirm (`:565-577`). | ≥ 840 dp side-by-side; phone: two tabs with running difference pinned at top; tooltip + undo snackbar for delete. | M |
| AC-05 | P2 | A | Year-end preview lists raw codes "4100 …" with Dr/Cr words (`year_end_closing_screen.dart:158-170`) — fine for A, opaque for O. | Basic-mode wording (X-07). | S |
| AC-06 | P2 | A | No browsable journal list (only manual entries list and per-account ledger). | Read-only "Journal" tab with filters (source, date), tap → document. | M |

### 3.12 Settings & accounting-tools hub (`settings_screen.dart`, `accounting_tools_screen.dart`)
| ID | Sev | Problem | Fix | Eff |
|---|---|---|---|---|
| ST-01 | P2 | Settings still a long sectioned list (PROGRESS S3-15 gap); no search. | Search field filtering tile titles; move rarely used (diagnostics, transparency) under "Advanced". | S |
| ST-02 | P2 | Hub groups are permission-filtered (good) but show nothing when a group is empty and no empty state for a user with none (`accounting_tools_screen.dart:149`). | `AppEmptyState` "no accounting tools for your role". | S |

### 3.13 Multi-user, PIN, roles (`access/*`, `widgets/access/pin_keypad.dart`)
| ID | Sev | Problem | Fix | Eff |
|---|---|---|---|---|
| U-01 | P1 | Per-user override sheet shows the raw permission key as subtitle (`access/user_form_screen.dart:275-279`) and a `—/✓/✗` segmented control (`:284-290`) — unlabelled symbols for screen readers and cramped at 360 dp. [not verified on device] | Localized description subtitle; segments "Role default / Allow / Deny" with semantics labels, below the title on phones. | S |
| U-02 | P1 | Role dropdown has names only (`:418-431`); no summary of what the role can do. | Under the dropdown: 3-line summary (sales, cash, reports) generated from the template. | S |
| U-03 | P2 | Username restricted to Latin `[a-zA-Z0-9._-]` (`:410`) — Arabic-first staff must switch keyboard. | Allow Arabic letters (store normalized). | S |
| U-04 | P2 | No "cashier" template: salesperson also gets `contacts.manage`, receivables reports (`access_seeder.dart:15-33`). | Add "Cashier" template: sales.create, payments.record, shifts.open/close, products.view, contacts.view. | S |
| U-05 | — | PIN keypad 72 dp keys with semantics (`pin_keypad.dart:107,112-113,154`), lock screen scrolls (`access/pin_lock_screen.dart:485-493`). No change needed. | — | — |

---

## 4. Persona walk-through summary

- **Cashier (C)**: Home → Quick sale (1 tap) is good; friction is the phone cart sheet (P-01), lost search focus (P-02), customer pick/add for credit (P-05/X-04), shift required only at checkout (P-04), closing shift without live difference (S-01), and seeing purchase/expense actions that fail (X-03).
- **Owner (O)**: wrong default method on invoices/payments (X-01), truncated KPIs (X-02), no balance on customer list and no "receive payment" on the customer (C-01/C-02), no date on create (I-02), dense product form (PR-01).
- **Accountant (A)**: no journal effect on documents (X-06), tools split across Reports and Settings (AC-01), manual-entry picker/balance help (AC-03), year-end without re-auth (AC-02), reconciliation layout (AC-04), plain numeric fields (X-05).

## 5. Tablet / phone / text-scale summary [not verified on device]

- Rail + 840 dp cap are in place; master–detail is missing everywhere (D-02, C-04, PR-04); POS two-pane starts too late (P-03).
- Phone 360 dp × 1.3: biggest risks are P-01 (POS sheet), X-02 (amount ellipsis), P-07/I-06 (segmented labels), U-01 (override rows).
- One-hand: primary actions sit at the bottom on invoice (`invoice_screen.dart:427-489`), POS (`quick_sale_screen.dart:2425`), detail FAB (`document_detail_screen.dart:786-812`); top-only actions remain on customer detail (statement/edit in app bar) and year-end/manual journal (Save at the end of a scroll).

---

## 6. Counts

| Severity | Count | IDs |
|---|---|---|
| P0 | 4 | X-01, X-02, P-01, I-01 (I-01 is the invoice instance of X-01) |
| P1 | 41 | X-03..X-09, N-01, H-01..H-03, P-02..P-06, I-02..I-04, D-01..D-06, C-01..C-03, PR-01, PR-02, S-01, S-02, S-04, S-05, RP-01, AC-01..AC-04, U-01, U-02 |
| P2 | 31 | X-10..X-14, N-02, N-03, H-04, H-05, P-07..P-09, I-05..I-07, D-07, D-08, C-04, PR-03, PR-04, S-03, R-01, R-02, RP-02, RP-03, AC-05, AC-06, ST-01, ST-02, U-03, U-04 |

---

## 7. Prioritized implementation plan

Each batch is one branch off `main`; UI-only unless stated. No batch touches stock, pricing, posting or journal code
(INV-1..INV-18 untouched); X-06/AC-06 only **read** journal entries. Every item ships with a widget test that fails before the change.

### Batch 1 — `ux/less-typing`
P0
1. X-01 / I-01 / S-05 / D-06(method) — shared default + last-used payment method helper in invoice, purchase, voucher, payment sheet, POS — **S**

P1
2. X-04 / P-05 / I-03 — contact picker: recents + frequent on focus, inline "＋ Add «name»", revert credit mode on dismiss — **M**
3. P-02 — POS search permanent focus + refocus after add/scan/sale — **S**
4. P-06 — POS remembers last method per user (uses item 1) — **S**
5. I-02 — document date row on invoice/purchase create — **S**
6. I-04 / PR-02 — product picker recents + inline create from POS/item form — **S**
7. X-05 / S-04 — `AmountField` on cheques, manual journal, opening balances, assets, reconciliation, budgets, employees, installments; searchable cheque party — **S**
8. S-01 / S-02 — shift close live difference + confirm; opening cash prefill — **S**
9. C-02 / C-03 — "Receive payment" + WhatsApp reminder on customer detail — **S**
10. D-06 — payment sheet quick chips (½ / remaining) — **S**
11. D-03 — status filter + remembered document filters — **S**
12. PR-01 — product quick-add + "save & add another" — **M**

### Batch 2 — `ux/tablet`
P0
1. P-01 — POS phone cart sheet: scrollable payment block, pinned Complete button, no fixed height — **M**

P1
2. P-03 — POS two-pane from 600 dp, proportional cart width — **S**
3. D-02 — master–detail for documents (≥ 1000 dp), extract detail body — **L**
4. N-01 — rail leading "Quick sale" action — **S**
5. AC-04 — reconciliation side-by-side / tabs with pinned difference — **M**
6. C-04 / PR-04 / H-05 / I-07 (P2, after D-02 lands) — reuse the master–detail and two-column patterns — **M** each

### Batch 3 — `ux/accounting-clarity`
P1
1. X-03 / H-03 / D-05 / N-02 — permission-filtered entry points + `ScreenAccessGate` on the 7 unwrapped screens — **S**
2. H-01 / U-04 — cashier home + "Cashier" role template (seeder change: additive template only) — **M**
3. P-04 — open-shift check at POS entry — **S**
4. X-06 / D-04 — one-line accounting effect on posted documents (read-only, `reports.view_financials`) — **M**
5. X-07 — basic/advanced accounting wording setting — **M**
6. AC-01 — accountant hub one tap from Home + "Statements" group — **S**
7. AC-02 — year-end re-auth + summary confirm — **S**
8. AC-03 — manual entry: searchable accounts, difference, fill, disabled Save — **S**
9. X-08 — inline validation (invoice, POS, payment sheet) — **S**
10. X-09 — backup-overdue business alert — **S**
11. U-01 / U-02 — readable permission overrides + role summary — **S**
P2: D-07 consequence text on cancel, AC-05 basic-mode year-end wording, AC-06 journal browser, U-03 Arabic usernames.

### Batch 4 — `ux/polish`
P0
1. X-02 / H-02 / RP-01 — no-ellipsis money in `AppMetricCard` (scale-down + wrap), 1-per-row at large text — **S**

P1
2. D-01 — Documents FAB "New" (filtered) — **S**

P2
3. X-10 font-size floor + guard · X-11 dialogs/date pickers unified · X-12 empty/error states · X-13 success snackbars · X-14 48 dp targets — **S–M**
4. P-07 / I-06 segmented labels at large scale · P-08 repeat last sale · P-09 auto new sale · H-04 recent-doc long-press · D-08 menu promotion — **S** each
5. N-03 quick user switch · R-01 POS return entry · R-02 qty stepper · RP-02 pinned reports · RP-03 remembered range · S-03 shift summary share · ST-01 settings search · ST-02 hub empty state — **S–M**

---

## 8. Verified facts vs assumptions

- **Verified from code**: every "missing" claim was checked by grep or by reading the cited lines (defaults, gates, absent FABs, absent date pickers, absent balance, raw dialogs, plain numeric fields).
- **Assumptions [not verified on device]**: overflow/truncation at 360 dp × 1.3 (X-02, P-01, P-07, I-06, U-01), keyboard behaviour in the POS sheet, wrong-account posting caused by X-01 (follows from S3-03 mapping; not reproduced in a test here), service-layer refusal of ungated screens (X-03, inferred from `AccessGuard.require` in services, e.g. `quick_sale_screen.dart:1091`).
- **Not reviewed in depth**: `database_diagnostic_screen.dart`, `pdf_customize_screen.dart`, `exchange_rates_screen.dart`, `google_drive_backup_screen.dart`, license/activation screens, Stage 4 flag-OFF screens (warehouses, batches, FIFO, orders, employees).
