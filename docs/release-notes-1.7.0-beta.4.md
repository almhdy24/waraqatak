# Waraqatak 1.7.0 Beta 4 (build 42)

> نسخة تجريبية متقدمة. خذ نسخة احتياطية قبل التحديث. حدّث ورقتك للكمبيوتر أيضاً إلى إصداره الجديد.
> An advanced test build. Take a backup before updating. Also update Waraqatak for Windows to its new build.

## الجديد في Beta 4
- **إصلاح أول مزامنة للمحلات الكبيرة:** كان استلام بيانات المحل يفشل إذا زادت عن نحو ١ ميغابايت، وتظهر رسالة «مساحة المزامنة على الخادم ممتلئة» رغم أن الخادم شبه فارغ. أصبح الاستلام يعمل حتى ٦٤ ميغابايت، ولكل مشكلة رسالتها الصحيحة.
- **المزامنة ميزة تجريبية:** عليها علامة «تجريبي»، وننصح بنسخة احتياطية منتظمة. نحفظ نسخة احتياطية تلقائياً قبل استبدال أي بيانات.
- **شاشة مزامنة أبسط:** حالة واحدة واضحة وزر رئيسي واحد. عند البدء سؤال واحد: أين توجد بيانات المحل الآن؟ بقية الخيارات في «المزيد من الخيارات»، وإيقاف المزامنة والاستعادة في قسم منفصل أسفل الشاشة.
- **ربط أوضح:** «مسح رمز الكمبيوتر» أولاً، والرمز القصير ونسخ النص في «طرق ربط أخرى». إلغاء الطلب أثناء الانتظار، وتنبيه قبل استبدال البيانات.
- **المزامنة عبر بيانات الجوال مفعّلة افتراضياً** (يمكن إيقافها من «المزيد من الخيارات»).
- **التحقق من الترخيص أولاً** قبل بدء المزامنة أو الربط، مع رسالة واضحة.
- **مزامنة أسرع أثناء العمل:** فحص كل ١٥ ثانية لمدة ١٠ دقائق بعد أي نشاط.
- روابط الموقع الجديدة: المساعدة وسياسة الخصوصية والشروط وحذف البيانات على almhdy24.com/waraqatak.
- عند كتابة رمز ترخيص خاطئ تظهر رسالة «الرمز غير صحيح» دائماً حتى لو انقطع الاتصال لحظياً.

## What's new in Beta 4
- **First sync for bigger shops fixed:** receiving the shop data failed above about 1 MiB and showed "the sync space on the server is full" although the server was nearly empty. It now works up to 64 MiB, and each problem has its own correct message.
- **Sync is a beta feature:** it carries a «Beta» label, and we recommend regular backups. A backup is saved automatically before any data is replaced.
- **Simpler sync screen:** one clear status and one main button. Setup asks one question: where is the shop data now? Other options are under "More options"; stopping sync and restoring sit in their own section at the bottom.
- **Clearer linking:** "Scan the PC code" first; the short code and copy text are under "Other linking methods". Cancel while waiting, and a warning before data is replaced.
- **Sync over mobile data is on by default** (turn it off under "More options").
- **Licence checked first** before starting sync or linking, with a clear message.
- **Faster sync while working:** checks every 15 seconds for 10 minutes after any activity.
- New site links: help, privacy policy, terms and data deletion at almhdy24.com/waraqatak.
- A wrong licence code always says "code is wrong", even after a brief connection drop.

Earlier in 1.7.0: device sync with the PC (optional, end-to-end encrypted), linking without copying text, camera fix and new scan screen, start-up data update screen, sync diagnostics.
