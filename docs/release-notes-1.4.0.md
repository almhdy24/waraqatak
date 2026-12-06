# Release 1.4.0 (build 32)

## العربية
ما الجديد في الإصدار 1.4.0:
• دقة أعلى للأرقام: الأرصدة والتكاليف والتقارير مطابقة تماماً لدفتر اليومية.
• أداة جديدة لفحص وتصحيح القيود المحاسبية (الإعدادات ← التشخيص) مع مقارنة التقارير بدفتر اليومية.
• إصلاح حساب المخزون عند البيع بما يفوق الرصيد، وحماية المستندات الصادرة من الحذف.
• رقم مرجع للدفعات والسندات (حوالة/شيك) يظهر في الكشوف والطباعة ويمكن البحث به.
• التحقق من المبالغ المدخلة وتحسينات في رسائل الأخطاء.

## English
What's new in 1.4.0:
• More reliable numbers: balances, costs and reports now match the accounting journal exactly.
• New tool to check and repair accounting entries (Settings > Diagnostics) with a reports-vs-journal comparison.
• Fixed stock when selling beyond available quantity; issued documents are protected from deletion.
• Payment/receipt reference number (transfer/cheque), shown in statements and prints, searchable.
• Input validation and clearer error messages.

## Technical
- Database schema v38 (additive, idempotent migrations v35-v38).
- See CHANGELOG.md [Unreleased]/1.4.0 and docs/AUDIT_REPORT.md section 8.
- Release is prepared locally only (version bump, notes, tag). Build/sign/upload to Google Play must be done on CI/PC.
