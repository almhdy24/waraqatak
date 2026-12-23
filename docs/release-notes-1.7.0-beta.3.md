# Waraqatak 1.7.0 Beta 3 (build 41)

> نسخة تجريبية متقدمة. خذ نسخة احتياطية قبل التحديث. لربط الهاتف بالكمبيوتر يلزم تحديث ورقتك للكمبيوتر أيضاً إلى إصداره الجديد.
> An advanced test build. Take a backup before updating. Linking the phone with the PC also needs the new Waraqatak for Windows.

## الجديد في Beta 3
- **ربط الكمبيوتر بدون نسخ أي نص:** على الكمبيوتر يظهر رمز، والهاتف يمسحه بزر «مسح رمز الكمبيوتر». أو اكتب على الكمبيوتر رمزاً قصيراً من ١٠ خانات يظهر على الهاتف (صالح لدقيقتين ولمرة واحدة). نسخ نص الربط بقي طريقة بديلة فقط.
- **إصلاح المزامنة للأجهزة المرخّصة:** كان خادم المزامنة يرفض الأجهزة ذات الترخيص المرتبط بالجهاز («تعذّر التحقق من الترخيص»)، فلا يُسجَّل الهاتف لدى الكمبيوتر. أصبحت الطلبات ترسل بصمة الجهاز نفسها التي يُفعَّل بها الترخيص.
- رسائل الاتصال أدق: تذكر السبب الحقيقي (لا يوجد إنترنت، الخادم غير متاح، بيانات الجوال، توفير البطارية، الترخيص، ساعة الهاتف)، مع زر «نسخ التفاصيل».
- عند أول تثبيت ننتظر وصول إعدادات المزامنة من الخادم قبل الحكم بأنها متوقفة، مع زر «إعادة المحاولة».
- صياغة عربية أوضح لرسائل المزامنة.
- تحسينات أمان في الربط: لا يحصل جهاز أُلغي ربطه على مفاتيح المجموعة إن حاول الربط من جديد، ولا يُضاف جهاز إذا انتهت مهلة الموافقة.

## What's new in Beta 3
- **Link the PC without copying any text:** the PC shows a code and the phone scans it ("Scan the PC code"), or type on the PC the 10-character code shown on the phone (valid 2 minutes, one use). Copying the link text remains only as an alternative.
- **Sync fix for licensed devices:** the sync server refused devices whose licence is bound to the device ("licence could not be confirmed"), so a phone was never registered with the PC. Requests now carry the same device fingerprint the licence was activated with.
- Clearer connection messages naming the real cause (no internet, server unreachable, mobile data, battery saver, licence, phone clock), with "Copy details".
- On a fresh install we wait for the sync settings from the server before saying sync is off, with a Retry button.
- Clearer Arabic wording of sync messages.
- Pairing safety: an unlinked device that tries to link again gets no group keys, and no device is added after the approval deadline.

Earlier in 1.7.0: device sync with the PC (optional, end-to-end encrypted), camera fix and new scan screen, start-up data update screen, sync diagnostics.
