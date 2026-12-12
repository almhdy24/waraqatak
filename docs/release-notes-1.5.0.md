# Release 1.5.0 (build 33)

## العربية
ما الجديد في الإصدار 1.5.0:
• المرتجعات وإشعارات الدائن، حد الائتمان، فئات المصروفات، عربون العملاء، الأقساط، الشيكات الآجلة، ورديات الصندوق، اعتماد الجرد، التنبيهات وسجل الأسعار.
• محاسبة: دليل الحسابات، قيود يدوية، مطابقة البنك، حقوق الملكية، أرصدة افتتاحية، إقفال السنة، إقرار الضريبة، التدفقات النقدية، الأصول الثابتة، الموازنات وتصدير للمحاسب.
• المخازن، الدفعات والصلاحية، عرض FIFO، المرفقات، الطلبات، الموظفون واستيراد العملاء.
• الخيارات الحساسة الجديدة معطّلة افتراضياً.

## English
What's new in 1.5.0:
• Returns/credit notes, credit limits, expense categories, customer deposits, installments, cheques, cash shifts, stocktake approval, alerts, price history.
• Accounting: chart of accounts, manual entries, bank reconciliation, equity, opening balances, year-end closing, VAT return, cash flow, fixed assets, budgets, accountant export.
• Warehouses, batches/expiry, FIFO view, attachments, orders, employees, contact import.
• Risky new options are off by default.

## Details (honest scope)
- Returns: credit/debit notes linked to the original invoice/purchase, stock back at the original cost, refunds; returns can be netted in reports (switch, off by default).
- Credit limit per customer: warns by default; blocking is a Financial Settings switch (off by default) with an audited override permission.
- Expense categories, customer deposits applied to invoices, cash shifts (requiring a shift for quick sales is off by default), stocktake approval (off by default), local business alerts (no phone notifications), installments, post-dated cheques, price/cost history.
- Accounting: table-driven chart of accounts, account per payment method, manual journal entries (reversal only), bank/wallet reconciliation, owner equity and drawings, opening-balances wizard, year-end closing (locks the books through the year end), VAT return, statement of cash flows, fixed assets with straight-line depreciation, budgets, accountant CSV export pack, accounting tools hub.
- Stock: warehouses and transfers (off by default; no warehouse picker on invoice/purchase screens yet), batch/expiry labels (not chosen on sale lines yet), FIFO valuation view (off by default; the books stay on weighted average), document attachments (files stay on the device and are not in backups), sales/purchase orders, delivery notes and goods receipts (no stock or accounting effect until converted into a draft and issued), employees (payments are ordinary expense vouchers; advances are expensed), contacts CSV import, barcode labels PDF, getting-started checklist, days-of-stock forecast.
- Groundwork only (no screen yet): product variants and bundles (selling a bundle does not deduct its components).
- Not included: direct Bluetooth printing (ESC/POS file can be shared to a printer app), multi-business, sync, FIFO cost posting.

## Technical
- Database schema v66 (v39–v66 additive, idempotent; each new step tested on an old database).
- Invariant, guard and journal-parity fuzz tests green at release prep; see docs/PROGRESS.md handoff.
- Not verified on a device: Stage 4 screens, label printing, file picker/share for attachments.
- Release prepared locally only (version bump, notes). Build/sign/upload to Google Play must be done on CI/PC. No tag created.
