# Waraqatak Arabic Glossary (L10N-AR)

One approved Arabic term per concept, with the English term used for the same
concept. Audience: small Sudanese merchants and shop staff. Register: simple,
clear Modern Standard Arabic, official but friendly. No Egyptian or Gulf
slang, no marketing phrasing.

This file is the reference for every user-facing string (screens, dialogs,
snackbars, validation errors, notifications, PDF text). It replaces the term
table in `docs/l10n_glossary.md`; that file's punctuation, bidi and plural
rules still apply.

## 1. Terms

| Concept | Arabic (use) | English (use) | Avoid (Arabic) |
|---|---|---|---|
| Invoice (sales) | فاتورة، فاتورة بيع | Invoice, Sales invoice | فاتورة مبيعات (in titles)، كمبيالة |
| Purchase invoice | فاتورة شراء | Purchase invoice | فاتورة مشتريات، bill |
| Quotation | عرض سعر (ج: عروض أسعار) | Quotation | تسعيرة، عرض أسعار (مفرد) |
| Document | مستند (ج: مستندات) | Document | وثيقة، وثائق |
| Document line | بند (ج: بنود) | Item / line | صنف |
| Product | منتج (ج: منتجات) | Product | صنف، أصناف، سلعة |
| Service | خدمة | Service | |
| Customer | عميل (ج: عملاء) | Customer | زبون، زبائن |
| Supplier | مورد (ج: الموردون رفعاً، الموردين نصباً وجراً) | Supplier | بائع، مزوّد |
| Customer or supplier (generic) | جهة اتصال / الطرف | Contact / party | |
| Balance | الرصيد | Balance | |
| Receivable (customer owes you) | مستحق لك / المستحق على العميل | Receivable / owed to you | مديونية، ذمم مدينة (خارج دليل الحسابات) |
| Payable (you owe supplier) | مستحق عليك / المستحق للمورد | Payable / you owe | ذمم دائنة (خارج دليل الحسابات) |
| Remaining on a document | المتبقي | Remaining / balance due | |
| Payment | دفعة (ج: دفعات) | Payment | |
| Payment receipt (money in) | إيصال دفع (ج: إيصالات دفع) | Payment receipt | سند قبض |
| Expense voucher (money out) | سند مصروف (ج: سندات مصروف) | Expense voucher | سند صرف، سند دفع |
| Paid status | مدفوع، مدفوع جزئياً، غير مدفوع | Paid, Partially paid, Unpaid | مسدد (as a status label) |
| Cancelled status | ملغى (مذكر)، ملغاة (مؤنث/جمع) | Cancelled | ملغي |
| Draft | مسودة | Draft | |
| Issued | صادر / صادرة | Issued | |
| Stock / inventory | المخزون | Stock / Inventory | المخزن (بمعنى البضاعة) |
| Warehouse | مخزن (ج: مخازن) | Warehouse | مستودع |
| Stocktake | جرد، جرد المخزون | Stocktake | |
| Shift | وردية (ج: ورديات) | Shift | دوام، شفت |
| Cash drawer | الصندوق | Cash drawer | الخزنة، الدرج (وحده) |
| Cheque | شيك (ج: شيكات) | Cheque | صك |
| Sales return / credit note | مرتجع مبيعات / إشعار دائن | Sales return / Credit note | مردود (خارج تقارير الضريبة) |
| Purchase return / debit note | مرتجع مشتريات / إشعار مدين | Purchase return / Debit note | |
| Deposit (customer prepayment) | عربون | Deposit | دفعة مقدمة (إلا اسم الحساب في الدليل) |
| Partial payment at sale | دفع جزئي | Partial payment | دفعة مقدمة |
| Installment | قسط (ج: أقساط) | Installment | |
| Chart of accounts | دليل الحسابات | Chart of accounts | شجرة الحسابات |
| Journal | دفتر اليومية | Journal | |
| Journal entry | قيد، قيد يومية | Journal entry | |
| Period closing / lock | إقفال الفترة، الدفاتر مقفلة حتى | Period closing, books closed through | إغلاق الدفاتر |
| Year-end closing | إقفال السنة المالية | Year-end closing | |
| Backup / restore | نسخة احتياطية / استعادة | Backup / Restore | نسخ احتياطي (للنسخة نفسها) |
| Activation key | مفتاح التفعيل | Activation key | رمز الترخيص، كود التفعيل |
| License | الترخيص | License | |
| User / role / permission | مستخدم / دور / صلاحية | User / Role / Permission | |
| Owner | المالك | Owner | |
| Business | النشاط التجاري | Business | الشركة، المتجر (عموماً) |
| Notifications inbox | الإعلانات والتنبيهات | Announcements & alerts | الإشعارات (محجوزة لإشعار دائن/مدين) |
| Business alerts screen | تنبيهات العمل | Business alerts | |
| Active / inactive | نشط / غير نشط | Active / Inactive | موقوف، معطل (للحالة) |
| Deactivate / activate | تعطيل / تفعيل | Deactivate / Activate | إيقاف |
| Megabyte | ميغابايت | MB | ميجابايت |

## 2. Buttons and actions (one verb per action)

| Action | Arabic | English |
|---|---|---|
| Save | حفظ | Save |
| Add | إضافة | Add |
| Edit | تعديل | Edit |
| Delete data | حذف | Delete |
| Remove an attachment-like thing (photo, logo, key) | إزالة | Remove |
| Cancel (dialog / document) | إلغاء | Cancel |
| Confirm | تأكيد | Confirm |
| Close | إغلاق | Close |
| Back | رجوع | Back |
| Retry (button) | إعادة المحاولة | Retry |
| Discard changes | تجاهل التغييرات | Discard changes |
| Share / Print | مشاركة / طباعة | Share / Print |

## 3. Message rules

- Errors say what happened, then what to do: «تعذّر حفظ النسخة. تأكد من المساحة المتاحة ثم حاول مرة أخرى.»
- Start errors with «تعذّر …» (not «فشل …»), and ask the user to act with a
  plain imperative («أدخل…»، «اختر…»). No «يرجى / يُرجى / الرجاء».
- Retry wording inside sentences: «حاول مرة أخرى». Not «حاول مجدداً» or «أعد المحاولة».
- Confirmation questions are short and direct: «حذف هذا المستند؟». No «هل أنت متأكد».
- Quotes inside Arabic text use « ». Arabic punctuation: ، ؛ ؟.
- Digits are Western (0-9) everywhere.
- Counts: use the plural helper (`_plural`) or the label form «النص: 5»,
  never «5 فاتورة».
- Tashkeel only where a word is easily misread (مثل «لم يُرَدّ»).
- No exclamation marks in errors or reports; no «ممتاز!».
- English uses the same concept words (Invoice, not Bill; Payment receipt,
  not Receipt voucher).
