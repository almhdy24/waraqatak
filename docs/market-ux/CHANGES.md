# Before and after

- Welcome gave a generic instruction and could overflow. List the four requirements, allow scrolling, advance with Next and keep phone and email LTR.

- First launch had no tour. Four optional hints sit below setup and collapse without saving state or fetching data.

- Only the row had a minimum height. Both shortcuts now request 52dp with more room for labels.

- POS required typing before product creation. Empty catalogs now offer Add Product using the existing permission check and add-to-cart path. The prompt scrolls above a keyboard.

- Empty lists showed a title and button. Show task-specific hints, retaining search states and exact credit label.

- Failed setup reads exposed a blank editable form and raw exception. Show progress, Back and Retry before editing. Explain save failures.

- A failed statement exposed an exception. Retry in place, label Close, explain PDF failures.

- Generic customer deletion now names the customer or supplier and explains what disappears.

- Home, product list and statement used ambient locales. Pin Western digits and keep statement dates together in RTL.

- First launch fetched an unused summary, documents and alerts. Return the setup screen as soon as the business lookup is empty.

- Use the class static isolation helper inside the localization extension.

- Keep the original entitlement check even when dashboard queries are skipped.

- Existing Settings help now states its connection requirement. Failed URL handoffs give a next step even when launch returns false.

- Contact entry required tapping each field. Next keys move through name, phone and email with LTR contact details.

- Generic messages now explain next steps for backup, payment, credit, stock, forms and errors. Language picker uses the existing localized names.

- VAT return labels used a second term for returns. Use مرتجعات throughout, with no calculation changes. Added glossary and Python guard.

- Setup showed Arabic currencies even in English and clipped the lock warning. Use the selected language, isolate symbols and allow more room.

- Back discarded a new business form without warning. Reuse the existing discard dialog after input and block Back while saving.

- Compact 36dp category list built every chip eagerly. Use padded targets, wrap types, build visible categories and avoid reloading unchanged filters.

- Long amounts crowded the stock bar. Bound price width, allow wrapping and increase contrast on the reference price and label.

- Quick sale, customer balances and document lists inherited locale-specific numbers. Pin Western digit formatting without changing precision.

- Re-selecting an active type or category triggered a database read. Return immediately for the active filter.

- Online guide previously absent from website main. The help branch brings over the committed guide sources, replaces outdated examples and adds customer statement, WhatsApp, stock lookup and switch-user pages. See website history for checks.

- The offline Home fixture now checks setup remains accessible before and after expanding all four tour hints. Two unresolved pre-existing findings are in BUGS.md.

- The system file picker had a fixed English title. Forward the localized Settings label for either backup choice. No file contents or encryption changes.

- Eight existing Arabic diagnostic strings used mixed terms for documents, receipts, products and warehouses. Standardize wording only, retaining the existing Arabic and English branches.

Business setup previously deleted the saved logo on selection or removal. Back now discards only the draft. Save commits the selected path or explicitly clears it before cleanup.

Daily closing used to report a possible false shortage. The screen, PDF, CSV and shared text now explain when reconciliation is unavailable. Users with financial access retain the existing formula.
