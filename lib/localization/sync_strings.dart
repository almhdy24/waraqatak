import '../sync/sync_gate.dart';
import 'app_localizations.dart';

/// Device sync strings (contract section 12). Plain words for shop owners:
/// no "replica", "epoch" or "vector". Same wording as the Windows app
/// where the meaning is identical; "this phone" / "the PC" where it differs.
extension SyncStrings on AppLocalizations {
  String _p(String ar, String en) => isArabic ? ar : en;

  // ------------------------------------------------------------- titles
  String get syncTitle => _p('ربط الأجهزة والمزامنة', 'Device linking and sync');
  String get syncSettingsEntry => _p('ربط الهاتف بالكمبيوتر', 'Link this phone to the PC');
  String get syncSettingsSubtitle => _p('فواتيرك وأصنافك على الهاتف والكمبيوتر معاً', 'Your invoices and items on phone and PC');
  String get linkDevice => _p('ربط جهاز', 'Link a device');
  String get syncNow => _p('مزامنة الآن', 'Sync now');
  String get linkedDevices => _p('الأجهزة المرتبطة', 'Linked devices');
  String get syncPause => _p('إيقاف مؤقت', 'Pause');
  String get syncResume => _p('استئناف المزامنة', 'Resume sync');
  String get syncLog => _p('سجل المزامنة', 'Sync log');
  String get syncConflicts => _p(
    'تعارضات المزامنة',
    'Sync conflicts',
  );

  // -------------------------------------------------------------- intro
  String get syncIntro => _p(
    'اربط هذا الهاتف بالكمبيوتر لتظهر نفس الفواتير والأصناف والعملاء على الجهازين. تعمل المزامنة عبر شبكة الواي فاي في المحل، وعبر الإنترنت عندما تكون بعيداً.',
    'Link this phone to the PC to see the same invoices, items and customers on both. Sync works over the shop Wi-Fi, and over the internet when you are away.',
  );
  String get syncLinkToPc => _p('ربط هذا الهاتف بالكمبيوتر', 'Link this phone to the PC');
  String get syncLinkToPcNote => _p(
    'إذا كانت بيانات المحل على الكمبيوتر: افتح ورقتك على الكمبيوتر ← الإعدادات ← «ربط هاتف بهذا الكمبيوتر»، ثم امسح الرمز بهذا الهاتف.',
    'If the shop data is on the PC: open Waraqatak on the PC, Settings, "Link a phone to this PC", then scan the code with this phone.',
  );
  String get syncStart => _p('تشغيل المزامنة من هذا الهاتف', 'Turn on sync from this phone');
  String get syncStartPhoneNote => _p(
    'إذا كانت بيانات المحل على هذا الهاتف وتريد نقلها إلى كمبيوتر جديد: شغّل المزامنة هنا ثم اربط الكمبيوتر. يحتاج ذلك الإنترنت مرة واحدة.',
    'If the shop data is on this phone and you want it on a new PC: turn on sync here, then link the PC. This needs the internet once.',
  );
  String get syncStartNote => _p(
    'قبل البدء نحفظ نسخة احتياطية تلقائية من بياناتك، ثم نراجع حركات المخزون ونعيد حساب متوسط التكلفة لتطابق الأجهزة، فقد يتغيّر متوسط تكلفة بعض الأصناف. لا ندمج بيانات الهاتف مع بيانات الكمبيوتر. قد يستغرق التجهيز الأول دقائق إذا كانت بياناتك كثيرة.',
    'We save an automatic backup first, then review stock movements and recompute average costs so the devices match; the average cost of some items may change. Phone and PC data are never merged. The first preparation may take a few minutes for a large database.',
  );
  String get syncPrivacy => _p(
    'بياناتك تُرسل مشفّرة بين أجهزتك فقط. خادم المهدي كلاود ينقل الرسائل المشفّرة ولا يستطيع قراءتها. لا تُرسل كلمات المرور ولا مفتاح الترخيص ولا إعدادات الطابعة.',
    'Your data travels encrypted between your own devices. The Elmahdi Cloud server passes the encrypted messages on and cannot read them. Passwords, the licence key and printer settings are never sent.',
  );
  String get syncFirstProgress => _p(
    'نجهّز بياناتك للمزامنة لأول مرة. اترك البرنامج مفتوحاً حتى يكتمل التجهيز، ثم تابع عملك.',
    'Preparing your data for the first sync. Keep the app open until it finishes; you can continue working afterwards.',
  );
  String get syncImportingNote => _p(
    'نحفظ نسخة احتياطية من بيانات هذا الهاتف، ثم نستلم بيانات المحل من جهازك الآخر. اترك ورقتك مفتوحاً حتى ينتهي.',
    'We save a backup of this phone, then receive the shop data from your other device. Keep Waraqatak open until it finishes.',
  );

  // -------------------------------------------------------------- status
  String get syncStatusLocal => _p('متصل عبر الشبكة المحلية', 'Connected over local network');
  String get syncStatusInternet => _p('متصل عبر الإنترنت', 'Connected over the internet');
  String get syncStatusOffline => _p('غير متصل الآن', 'Offline');
  String get syncStatusPaused => _p('المزامنة متوقفة مؤقتاً', 'Sync paused');
  String get syncStatusSyncing => _p('المزامنة جارية…', 'Syncing…');
  String get syncStatusAttention => _p('المزامنة تحتاج إلى متابعة', 'Sync needs attention');
  String get syncNever => _p('لم تتم مزامنة بعد', 'Not synced yet');
  String syncLastAt(String when) => _p('آخر مزامنة: $when', 'Last sync: $when');
  String get syncWaitingPhone => _p(
    'لم نجد الكمبيوتر الآن. نتزامن تلقائياً عند اتصال الهاتف بشبكة المحل أو بالإنترنت ما دام ورقتك مفتوحاً.',
    'The PC is not reachable now. We sync automatically on the shop Wi-Fi or the internet while Waraqatak is open.',
  );

  String syncBlockText(SyncBlock b) => switch (b) {
    SyncBlock.none => '',
    SyncBlock.ownerOff => _p('المزامنة غير مفعّلة على هذا الهاتف.', 'Sync is not turned on for this phone.'),
    SyncBlock.serviceOff => _p(
      'أوقفت الخدمة المزامنة مؤقتاً. يمكنك مواصلة العمل على هذا الهاتف كالمعتاد، وبياناتك محفوظة، وستُستأنف المزامنة تلقائياً.',
      'The service has paused sync. Keep working as usual, nothing is lost, and sync resumes by itself.',
    ),
    SyncBlock.updateRequired => _p(
      'حدّث ورقتك إلى آخر إصدار لتعود المزامنة. بياناتك محفوظة.',
      'Update Waraqatak to the latest version to sync again. Your data is safe.',
    ),
    SyncBlock.licenceNeeded => _p(
      'تتطلب المزامنة ترخيصاً سارياً أو فترة تجريبية سارية.',
      'Sync needs an active licence or trial.',
    ),
    SyncBlock.licenceNeedsInternet => _p(
      'لم يُؤكَّد ترخيصك لدى الخادم خلال آخر 7 أيام. نتحقق منه تلقائياً عند الربط وعند فتح ورقتك؛ وإن تعذّر ذلك تظهر هنا رسالة بالسبب.',
      'Your licence has not been confirmed by the server in the last 7 days. It is checked automatically when linking and when Waraqatak opens; if that fails, the reason shows here.',
    ),
    SyncBlock.paused => _p('أوقفت المزامنة مؤقتاً. انقر «استئناف المزامنة» متى شئت.', 'You paused sync. Press "Resume sync" any time.'),
  };

  /// Plain words for an error code (contract 8.6 and section 12).
  /// A sync log line: successful sessions read as successes, everything
  /// else through [syncErrorText].
  String syncLogText(String code) => switch (code) {
    'session_lan_ok' => _p('تمت المزامنة عبر الواي فاي', 'Synced over Wi-Fi'),
    'session_relay_ok' => _p('تمت المزامنة عبر الإنترنت', 'Synced over the internet'),
    _ => syncErrorText(code),
  };

  /// A log line by level: informational events never read as failures.
  String syncLogLine(String level, String code) => switch (code) {
    'session_lan_ok' || 'session_relay_ok' => syncLogText(code),
    _ when level == 'info' => _p('حدث مسجّل ($code)', 'Logged event ($code)'),
    _ => syncErrorText(code),
  };

  String syncErrorText(String code) => switch (code) {
    'clock_skew' => _p('ساعة الهاتف غير مضبوطة (أو ساعة الكمبيوتر). اضبط التاريخ والوقت والمنطقة الزمنية على «تلقائي» ثم أعد المحاولة.', 'The phone clock is wrong (or the PC clock). Set date, time and time zone to automatic, then retry.'),
    'protocol_mismatch' || 'schema_mismatch' => _p('أحد الجهازين يحتاج تحديث ورقتك إلى آخر إصدار.', 'One of the devices needs the latest Waraqatak update.'),
    'sync_disabled' => _p('أوقفت الخدمة المزامنة مؤقتاً. بياناتك باقية على أجهزتك وتعود المزامنة تلقائياً عند تشغيلها.', 'Sync is switched off by the service right now. Your data stays on your devices; sync resumes by itself.'),
    'relay_disabled' => _p('أوقفت الخدمة المزامنة عبر الإنترنت مؤقتاً. المزامنة عبر الواي فاي مع الكمبيوتر تعمل إن كان على نفس الشبكة.', 'Internet sync is switched off by the service right now. Wi-Fi sync with the PC works on the same network.'),
    'licence_required' || 'licence_invalid' => _p('الترخيص أو الفترة التجريبية غير سارية لهذا الجهاز، والمزامنة تتطلب ترخيصاً سارياً. افتح «الترخيص» للتحقق.', 'The licence or trial is not active on this device; sync needs an active licence. Open Licence to check.'),
    'hello_required' || 'licence_stale' => _p('لم يؤكد خادم المزامنة ترخيصك خلال آخر 24 ساعة. أعد المحاولة؛ إن تكرر ذلك فافتح «الترخيص» وتأكّد من أنه ساري المفعول.', 'The sync server has not confirmed your licence in the last 24 hours. Retry; if it happens again, open Licence and check it is active.'),
    'licence_legacy_key' => _p('ترخيصك من النوع القديم الذي لا يمكن التحقق منه عبر الخادم، والمزامنة تحتاج ترخيصاً يتحقق منه الخادم. تواصل مع الدعم لتحويله.', 'Your licence is an old type the server cannot confirm; sync needs a server-confirmed licence. Contact support to convert it.'),
    'licence_not_activated' => _p('هذا الجهاز لم يُسجَّل بعد لدى خدمة الترخيص. افتح «الترخيص» مرة واحدة وأنت متصل، ثم أعد المحاولة.', 'This device is not registered with the licence service yet. Open Licence once while online, then retry.'),
    'offline' => _p('لا يوجد اتصال بالإنترنت على هذا الهاتف. اتصل بالواي فاي أو ببيانات الجوال ثم أعد المحاولة.', 'This phone has no internet connection. Connect to Wi-Fi or mobile data, then retry.'),
    'server_unreachable' => _p('الهاتف متصل بالشبكة لكن تعذّر الوصول إلى خادم ورقتك (انتهت المهلة أو تعذّر الاتصال الآمن). أعد المحاولة بعد قليل، وإن تكرر فجرّب شبكة أخرى.', 'The phone is online but the Waraqatak server could not be reached (timeout or secure connection failed). Retry shortly; if it keeps happening, try another network.'),
    'server_busy' || 'rate_limited' || 'busy' => _p('خادم المزامنة مشغول الآن. سنعيد المحاولة تلقائياً ولن تفقد شيئاً.', 'The sync server is busy right now. We retry automatically and nothing is lost.'),
    'relay_route_missing' => _p('خدمة المزامنة عبر الإنترنت غير متاحة على الخادم الآن. تواصل مع الدعم وأرسل تفاصيل الخطأ.', 'Internet sync is not available on the server right now. Contact support with the error details.'),
    'key_scope_missing' => _p('هذا الإصدار من التطبيق لا يملك صلاحية المزامنة عبر الإنترنت. حدّث ورقتك إلى آخر إصدار. المزامنة عبر الواي فاي مع الكمبيوتر تعمل.', 'This app version is not allowed to use internet sync. Update Waraqatak to the latest version. Wi-Fi sync with the PC works.'),
    'flags_missing' => _p('لم تصل إعدادات المزامنة من الخادم إلى هذا الهاتف بعد. أعد المحاولة بعد قليل وأنت متصل.', 'The sync settings have not reached this phone from the server yet. Retry shortly while online.'),
    'cloud_not_configured' => _p('إعدادات خدمة ورقتك غير مكتملة في هذا الإصدار. حدّث التطبيق أو تواصل مع الدعم.', 'The Waraqatak service settings are incomplete in this build. Update the app or contact support.'),
    'battery_saver' => _p('توفير البطارية مفعّل، فالمزامنة التلقائية عبر الإنترنت متوقفة. انقر «مزامنة الآن» أو أوقف توفير البطارية.', 'Battery saver is on, so automatic internet sync is paused. Press "Sync now" or turn battery saver off.'),
    'device_revoked' => _p('أُلغي ربط هذا الجهاز. بياناتك باقية عليه، ويمكنك ربطه من جديد.', 'This device was unlinked. Its data stays here and you can link it again.'),
    'unknown_device' => _p('الجهاز الآخر لا يعرف هذا الهاتف بعد. افتح ورقتك على الكمبيوتر ليكمل التسجيل.', 'The other device does not know this phone yet. Open Waraqatak on the PC to finish.'),
    'device_cap' => _p('وصلت للحد الأقصى: كمبيوتر واحد وثلاثة هواتف. ألغِ ربط جهاز قديم أولاً.', 'Device limit reached: one PC and three mobile devices. Unlink an old device first.'),
    'qr_expired' => _p('انتهت صلاحية الرمز. انقر «رمز جديد» وامسحه خلال دقيقتين.', 'The code expired. Press "New code" and scan within two minutes.'),
    'qr_used' => _p('هذا الرمز استُخدم من قبل. انقر «رمز جديد».', 'This code was already used. Press "New code".'),
    'qr_invalid' => _p('الرمز أو نص الربط غير صحيح. امسح الرمز من شاشة الكمبيوتر مرة أخرى.', 'The code or link text is not valid. Scan the code on the PC screen again.'),
    'pairing_rejected' => _p('لم يتم الربط. أعد المحاولة برمز جديد.', 'Linking did not complete. Try again with a new code.'),
    'pc_not_found' => _p('لم نصل إلى الكمبيوتر عبر الواي فاي ولا عبر الإنترنت. تأكد أن الجهازين على نفس الشبكة أو متصلان بالإنترنت.', 'The PC was not reached over Wi-Fi or the internet. Put both on the same Wi-Fi or connect them to the internet.'),
    'mobile_data_off' => _p('المزامنة عبر الإنترنت متوقفة على بيانات الجوال. اتصل بالواي فاي، أو فعّل «المزامنة عبر بيانات الجوال».', 'Internet sync is off on mobile data. Use Wi-Fi, or turn on "Sync over mobile data".'),
    'transport' => _p('تعذّر الاتصال الآن. سنعيد المحاولة تلقائياً ولن تفقد شيئاً.', 'Could not connect right now. We retry automatically and nothing is lost.'),
    'cursor_expired' || 'snapshot_unavailable' || 'snapshot_key_missing' => _p('مضت مدة طويلة على آخر مزامنة لهذا الجهاز. ننتظر نسخة حديثة من جهازك الآخر؛ افتح ورقتك عليه.', 'This device was away a long time. Waiting for a fresh copy from your other device; open Waraqatak there.'),
    'group_quota' => _p('مساحة المزامنة على الخادم ممتلئة. تواصل مع الدعم.', 'The sync space on the server is full. Contact support.'),
    // A record, a copy of the data or a request above a size limit: not a
    // full server. Usually fixed by an update; nothing is lost.
    'too_large' => _p('بعض البيانات أكبر من الحجم المسموح للمزامنة، فبقيت على هذا الجهاز ولم تُفقد. حدّث التطبيق على الجهازين ثم أعد المحاولة.', 'Some data is larger than sync allows, so it stayed on this device and nothing was lost. Update the app on both devices, then try again.'),
    'leave_offline' => _p('توقفت المزامنة على هذا الهاتف دون اتصال. افتح «الأجهزة المرتبطة» على الجهاز الرئيسي وألغِ ربط هذا الهاتف أيضاً.', 'Sync was stopped on this phone while offline. Open Linked devices on the main device and unlink this phone there too.'),
    'seal_before_restore_failed' => _p('تعذّر تجهيز بعض التغييرات غير المرسلة قبل الاستعادة، فقد لا تصل إلى الأجهزة الأخرى.', 'Some unsent changes could not be prepared before the restore and may not reach the other devices.'),
    'qr_expired_join' => _p('انتهت صلاحية الرمز. انقر «رمز جديد» على الكمبيوتر، ثم امسحه بهذا الهاتف خلال دقيقتين.', 'The code expired. Press "New code" on the PC, then scan it with this phone within two minutes.'),
    'code_mismatch' => _p('الرقمان مختلفان، فلم يكتمل الربط. على الكمبيوتر افتح «الأجهزة المرتبطة» وألغِ ربط هذا الهاتف إن ظهر هناك، ثم أنشئ رمزاً جديداً.', 'The numbers differ, so linking did not complete. On the PC open Linked devices and unlink this phone if it appears there, then make a new code.'),
    'paste_empty' => _p('الصق نص الربط أولاً. على الكمبيوتر اختر «نسخ نص الربط» ثم الصقه هنا كاملاً.', 'Paste the link text first. On the PC choose "Copy link text", then paste it here in full.'),
    'not_link_code' => _p('هذا ليس رمز ربط ورقتك. وجّه الكاميرا إلى الرمز الظاهر في ورقتك على الكمبيوتر.', 'This is not a Waraqatak link code. Point the camera at the code shown in Waraqatak on the PC.'),
    'pc_already_linked' => _p('يوجد كمبيوتر مرتبط بالفعل. لربط كمبيوتر آخر ألغِ ربط الكمبيوتر الحالي أولاً من «الأجهزة المرتبطة».', 'A PC is already linked. To link another PC, unlink the current one first in Linked devices.'),
    'seal_before_restore' => _p('حُفظت تغييراتك غير المرسلة قبل الاستعادة لتُرسل لاحقاً.', 'Your unsent changes were kept before the restore and will be sent later.'),
    'verify_failed' => _p('وجدنا اختلافاً بين الأجهزة. لم نطبّق هذه التغييرات، وبقيت بياناتك كما هي. تواصل مع الدعم.', 'A difference between devices was found. Nothing was changed. Contact support.'),
    'needs_snapshot' => _p('ننتظر بيانات المحل من جهازك الآخر بعد الاستعادة.', 'Waiting for the shop data from your other device after the restore.'),
    'paid_mismatch' => _p('في بعض الفواتير والمشتريات يختلف المبلغ المدفوع عن مجموع الدفعات المسجّلة. افتح «فحص سلامة البيانات» من الإعدادات لمراجعتها قبل تشغيل المزامنة.', 'Some invoices or purchases have a paid amount that does not match their payments. Open Data Health and Diagnostics in Settings to review them before turning on sync.'),
    'no_safety_backup' => _p('لا توجد نسخة احتياطية حُفظت قبل بدء المزامنة.', 'No backup from before sync is available.'),
    'secret_storage' => _p('تعذّر حفظ مفاتيح الأمان على الهاتف. أعد تشغيل الهاتف ثم حاول مرة أخرى.', 'The phone could not store the security keys. Restart the phone and try again.'),
    _ => _p('تعذّرت المزامنة الآن (الرمز: $code). سنعيد المحاولة تلقائياً وبياناتك محفوظة. انسخ التفاصيل وأرسلها للدعم إن تكرر.', 'Sync failed for now (code: $code). We retry automatically and your data is safe. Copy the details for support if it repeats.'),
  };

  // ------------------------------------------------------------- linking
  String get linkStep1 => _p(
    '١. على الكمبيوتر افتح ورقتك ← «استيراد بياناتي من الهاتف».',
    '1. On the PC open Waraqatak, "Import my data from the phone".',
  );
  String get linkStep2 => _p(
    '٢. انقر «مسح رمز الكمبيوتر» هنا وامسح الرمز الظاهر على الكمبيوتر، أو اكتب الرمز القصير أدناه على الكمبيوتر.',
    '2. Press "Scan the PC code" here and scan the code on the PC, or type the short code below on the PC.',
  );
  String get linkStep3 => _p('٣. عندما يظهر طلب الكمبيوتر انقر «موافقة»، ثم تأكد أن الكمبيوتر يعرض نفس الرقم المكوّن من ٦ خانات قبل أن تؤكد هناك.', '3. When the PC\'s request appears press Approve, then check the PC shows the same 6 digits before confirming there.');
  String linkExpiresIn(int seconds) => _p('يبقى على انتهاء الرمز: $seconds ث', 'Code expires in $seconds s');
  String get linkNewCode => _p('رمز جديد', 'New code');
  String get linkCodeExpired => _p('انتهت صلاحية الرمز.', 'The code expired.');
  String get linkWaitingScan => _p(
    'في انتظار طلب الربط من الكمبيوتر…',
    'Waiting for the request from the PC…',
  );
  String linkRequestFrom(String name, String platform) => _p('يطلب الربط: $name ($platform)', 'Link request: $name ($platform)');
  String get linkCompare => _p('بعد الموافقة سيظهر هذا الرقم على الجهاز الآخر. إن اختلف هناك فلا تؤكد، وألغِ ربطه من «الأجهزة المرتبطة».', 'After you approve, the other device shows this number. If it differs there, do not confirm, and unlink it from Linked devices.');
  String get linkApprove => _p(
    'الموافقة على طلب الربط',
    'Approve the link request',
  );
  String get linkReject => _p('رفض', 'Reject');
  String get linkApproved => _p(
    'تمت الموافقة. قارن الرقم المكوّن من ٦ خانات على الجهازين، ثم أكّد الربط على الكمبيوتر إذا تطابق الرقمان.',
    'Approved. Compare the 6 digits on both devices, then confirm on the PC if they match.',
  );
  String get linkApprovedCheck => _p(
    'إذا ظهر على الكمبيوتر رقم مختلف عن الرقم أعلاه فلا تؤكد هناك، وألغِ ربطه فوراً من هنا.',
    'If the PC shows a different number than above, do not confirm there, and unlink it now from here.',
  );
  String get linkUnlinkNow => _p(
    'إلغاء ربط الكمبيوتر الآن',
    'Unlink the PC now',
  );
  String get linkRejected => _p('رُفض الطلب. لم يُربط أي جهاز.', 'Request rejected. Nothing was linked.');
  String get linkCopyText => _p('نسخ نص الربط', 'Copy link text');
  String get platformPhone => _p('هاتف', 'Phone');
  String get platformWindows => _p('كمبيوتر ويندوز', 'Windows PC');

  // ------------------------------------------------------------ joining
  String get importFromPhone => _p('استيراد بياناتي من الهاتف', 'Import my data from the phone');
  String get joinTitle => _p('ربط هذا الهاتف بالكمبيوتر', 'Link this phone to the PC');
  String get joinStep1 => _p('١. على الكمبيوتر افتح ورقتك ← الإعدادات ← «ربط هاتف بهذا الكمبيوتر» ليظهر رمز.', '1. On the PC open Settings, "Link a phone to this PC" to show a code.');
  String get joinStep2 => _p('٢. انقر «مسح الرمز» ووجّه الكاميرا إلى شاشة الكمبيوتر.', '2. Press "Scan the code" and point the camera at the PC screen.');
  String get joinStep3 => _p('٣. اضغط «موافقة» على الكمبيوتر، ثم تأكد أن الرقم نفسه على الجهازين.', '3. Press Approve on the PC, then check both show the same number.');
  String get joinScan => _p('مسح الرمز', 'Scan the code');
  String get joinCameraNote => _p(
    'نستخدم الكاميرا لقراءة الرمز فقط، ولا نحفظ أي صورة. سيسألك الهاتف عن إذن الكاميرا.',
    'The camera is used only to read the code; no picture is saved. The phone will ask for camera permission.',
  );
  String get joinPasteInstead => _p('لا تعمل الكاميرا؟ الصق نص الربط', 'Camera not working? Paste the link text');
  String get joinField => _p('نص الربط (يبدأ بـ WQS1)', 'Link text (starts with WQS1)');
  String get joinContinue => _p('متابعة', 'Continue');
  String get joinWaiting => _p('أرسلنا الطلب. اضغط «موافقة» الآن على الكمبيوتر…', 'Request sent. Press Approve on the PC now…');
  String get joinCompare => _p('هل يظهر هذا الرقم على شاشة الكمبيوتر؟', 'Does the PC show this number?');
  String get joinConfirm => _p(
    'الرقم نفسه، استيراد بيانات الكمبيوتر',
    'Same number, import the PC data',
  );
  String get joinMismatch => _p('لا، الرقم مختلف', 'No, different number');
  String get joinReplaceNote => _p(
    'سنحفظ نسخة احتياطية من بيانات الهاتف أولاً، ثم تحلّ بيانات المحل الواردة من الكمبيوتر محلّ البيانات الحالية على الهاتف. لا ندمج البيانات.',
    'We back up this phone first, then replace its data with the shop data from the PC. Data is never merged.',
  );
  String get joinDone => _p(
    'تم الربط. نستلم بيانات المحل الآن.',
    'Linked. Receiving the shop data now.',
  );
  String get joinNeedsLicence => _p(
    'فعّل التطبيق أو ابدأ التجربة أولاً، ثم افتح الإعدادات ← ربط الهاتف بالكمبيوتر.',
    'Activate or start the trial first, then open Settings, Link this phone to the PC.',
  );
  String get joinNeedsInternet => _p(
    'الهاتف والكمبيوتر على نفس الواي فاي؟ يتم الربط مباشرة. وإلا نستخدم الإنترنت.',
    'Phone and PC on the same Wi-Fi? Linking goes direct. Otherwise we use the internet.',
  );

  // ------------------------------------------------------------ devices
  String get thisDevice => _p('هذا الجهاز', 'This device');
  String get adminBadge => _p('الجهاز الرئيسي', 'Main device');
  String get deviceRemoved => _p('أُلغي ربطه', 'Unlinked');
  String get unlinkDevice => _p('إلغاء الربط', 'Unlink');
  String unlinkConfirmTitle(String name) => _p('إلغاء ربط «$name»؟', 'Unlink "$name"?');
  String get unlinkExplain => _p(
    'بعد الإلغاء لن يستلم هذا الجهاز أي تغيير جديد، ولن تُقبل منه تغييرات جديدة. البيانات الموجودة عليه حالياً تبقى عليه. إن كان الجهاز مفقوداً فهذا هو الإجراء الصحيح. لا يُحذف شيء من هذا الهاتف.',
    'After unlinking, this device receives no new changes and its new changes are refused. Data already on it stays there. For a lost device this is the right step. Nothing is deleted from this phone.',
  );
  String get leaveGroup => _p('إيقاف المزامنة على هذا الهاتف', 'Stop sync on this phone');
  String get leaveExplain => _p(
    'يخرج هذا الهاتف من المزامنة. تبقى كل بياناتك عليه ويمكنك ربطه من جديد لاحقاً. '
        'التغييرات التي لم تُرسل بعد لن تصل إلى أجهزتك الأخرى، فانقر «مزامنة الآن» قبل الإيقاف.',
    'This phone leaves sync. All its data stays and you can link it again later. '
        'Changes not sent yet will not reach your other devices, so press "Sync now" first.',
  );

  // ----------------------------------------------------------- conflicts
  String get conflictsEmpty => _p('لا توجد تعارضات.', 'No conflicts.');
  String get conflictsExplain => _p(
    'عُدّل المستند نفسه على جهازين قبل أن يتزامنا. احتفظنا بالنسختين: المعروضة الآن هي الأحدث، والأخرى محفوظة هنا. لا ندمج المبالغ تلقائياً.',
    'The same document was edited on two devices before they synced. Both versions are kept: the newest is shown, the other is here. Amounts are never merged automatically.',
  );
  String conflictDocument(String number) => _p('المستند $number', 'Document $number');
  String get conflictKeep => _p('إبقاء النسخة الحالية', 'Keep current');
  String get conflictReapply => _p('اعتماد النسخة الأخرى كتعديل جديد', 'Re-apply the other copy as a new edit');
  String get conflictKindEdit => _p('عُدّل على جهازين', 'Edited on two devices');
  String get conflictKindAfterDelete => _p('عُدّل بعد حذفه', 'Edited after it was deleted');
  String get conflictKindNumber => _p('رقم مكرر بين جهازين', 'Same number on two devices');
  String get conflictKindClosed => _p('مستند داخل فترة مقفلة', 'Document in a closed period');
  String get conflictKindOther => _p('تغيير لم يُطبّق', 'Change not applied');

  // ---------------------------------------------------- safety, network
  String get rollbackTitle => _p('استعادة النسخة الاحتياطية السابقة للمزامنة', 'Go back to the copy before sync');
  String get rollbackExplain => _p(
    'يخرج هذا الهاتف من المزامنة وتُستبدل بياناته بالنسخة الاحتياطية المحفوظة قبل الربط، فلن تظهر عليه الفواتير والدفعات والتعديلات التي أُضيفت بعد ذلك. لا تتغيّر بيانات الأجهزة الأخرى.',
    'This phone leaves sync and its data is replaced by the backup saved before linking: invoices, payments and edits added since then will no longer be on it. Other devices are not changed.',
  );
  String get lanHelpTitle => _p('إذا لم يجد الهاتف الكمبيوتر', 'If the phone cannot find the PC');
  String get lanHelpSteps => _p(
    'تأكد أن الهاتف والكمبيوتر على نفس شبكة الواي فاي، وأن ورقتك مفتوح على الكمبيوتر والمزامنة شغّالة عليه. '
        'بعض أجهزة الراوتر تمنع الأجهزة من رؤية بعضها (شبكة الضيوف): استخدم الشبكة الرئيسية للمحل. '
        'إن لم ينجح ذلك ستعمل المزامنة عبر الإنترنت تلقائياً، ولن تفقد شيئاً.',
    'Make sure phone and PC are on the same Wi-Fi, and Waraqatak is open on the PC with sync on. '
        'Some routers keep devices apart (guest networks): use the main shop network. '
        'Otherwise sync uses the internet by itself and nothing is lost.',
  );
  String get mobileDataTitle => _p('المزامنة عبر بيانات الجوال', 'Sync over mobile data');
  String get mobileDataNote => _p(
    'تعمل المزامنة على الواي فاي وبيانات الجوال. أوقفها هنا إن أردت توفير الرصيد؛ عندها ينتظر الهاتف الواي فاي.',
    'Sync works on Wi-Fi and mobile data. Turn this off to save your data bundle; the phone then waits for Wi-Fi.',
  );
  String get invitePcTitle => _p('ربط كمبيوتر بهذا الهاتف', 'Link a PC to this phone');
  String get invitePcNote => _p(
    'لا حاجة لنسخ أي نص: يمسح الهاتف رمز الكمبيوتر، أو تكتب الرمز القصير على الكمبيوتر. يحتاج الجهازان الإنترنت.',
    'No text to copy: the phone scans the PC code, or you type the short code on the PC. Both devices need the internet.',
  );
  String get copied => _p('تم النسخ', 'Copied');
  String get adminOnlyReadOnly => _p(
    'هذه الصفحة للعرض فقط على هذا الجهاز. تُعدّل من الجهاز الرئيسي المرتبط حتى لا تتكرر القيود.',
    'This page is read-only on this device. Edit it on the main linked device so entries are not posted twice.',
  );
  String get syncCheckingSettings => _p('نتحقق من إعدادات المزامنة وحالة الترخيص…', 'Checking sync settings and licence…');
  String get syncCheckLicence => _p('التحقق من الترخيص الآن', 'Check the licence now');
  String get syncNoPcYet => _p('المزامنة مفعّلة على هذا الهاتف، ولم تربط الكمبيوتر بعد.', 'Sync is on on this phone; no PC is linked yet.');
  String get syncRunningNow => _p('المزامنة جارية الآن…', 'Sync is running…');
  String get syncLimits => _p('لا تنتقل الصور والشعارات وملفات الأختام، وبعض مبالغ المرتجعات لا تنتقل حالياً. لا ندمج بيانات جهازين مختلفين: بيانات أحدهما تحل محل الآخر عند الربط.', 'Photos, logos and seal files are not synced, and some return refund amounts are not synced yet. Data of two devices is never merged: one replaces the other when linking.');
  String get linkCancel => _p('إلغاء طلب الربط', 'Cancel the link request');
  String get scanSettingsFailed => _p('تعذّر فتح إعدادات التطبيق. افتح إعدادات الهاتف ثم «التطبيقات» ثم «ورقتك».', 'Could not open the app settings. Open phone Settings, then Apps, then Waraqatak.');
  String linkCodeSemantics(String digits) => _p('رقم التحقق من اليسار إلى اليمين: ${digits.split('').join(' ')}', 'Verification number, left to right: ${digits.split('').join(' ')}');
  String get linkQrSemantics => _p('رمز ربط الأجهزة، صالح لدقيقتين ولمرة واحدة.', 'Device link code, valid for 2 minutes and one use.');
  String get upgradeOpenFailedNote => _p('تعذّر فتح بياناتك. حاول مرة أخرى، وإن تكررت المشكلة فشارك تقرير الأعطال مع الدعم. التقرير لا يحتوي على أسماء أو مبالغ أو مفاتيح.', 'Your data could not be opened. Try again; if it keeps happening, share the diagnostics report with support. The report holds no names, amounts or keys.');
  String get shareFailed => _p('تعذّرت مشاركة التقرير.', 'Could not share the report.');
  String get linkScanPc => _p('مسح رمز الكمبيوتر', 'Scan the PC code');
  String get linkScanPcNote => _p('يظهر الرمز على الكمبيوتر في «استيراد بياناتي من الهاتف».', 'The code shows on the PC in "Import my data from the phone".');
  String get linkDelivered => _p('أرسلنا الربط إلى الكمبيوتر. انتظر ظهور طلبه هنا ثم وافق عليه.', 'Sent to the PC. Wait for its request to appear here, then approve it.');
  String get linkShortCodeTitle => _p('أو اكتب هذا الرمز على الكمبيوتر:', 'Or type this code on the PC:');
  String get linkShortCodeNote => _p('الرمز صالح لدقيقتين ولمرة واحدة.', 'Valid for 2 minutes and one use.');
  String linkShortCodeSemantics(String code) => _p('الرمز القصير: ${code.split('').join(' ')}', 'Short code: ${code.split('').join(' ')}');
  String get linkCopyTextAlt => _p('نسخ نص الربط (طريقة بديلة)', 'Copy the link text (alternative)');
  String get mobileDataEnable => _p('تفعيل المزامنة عبر بيانات الجوال', 'Turn on sync over mobile data');
  String get issueCopyDetails => _p('نسخ التفاصيل', 'Copy details');
  String get syncPausedBanner => _p('المزامنة متوقفة مؤقتاً على هذا الهاتف.', 'Sync is paused on this phone.');
  String get syncRestoreBanner => _p(
    'لم تصل بيانات المحل كاملة بعد من جهازك الآخر. افتح ورقتك على الكمبيوتر وانقر «مزامنة الآن»، ولا تضف فواتير جديدة قبل أن يختفي هذا التنبيه.',
    'The shop data has not fully arrived from your other device yet. Open Waraqatak on the PC and press "Sync now"; do not add new invoices until this notice disappears.',
  );

  // Start-up upgrade (lib/startup/startup_migration.dart).
  String get upgradeTitle => _p('جاري تحديث بياناتك… لا تغلق التطبيق', 'Updating your data… do not close the app');
  String get upgradeNote => _p(
    'هذا يحدث مرة واحدة بعد التحديث. بياناتك في أمان حتى لو انقطع التحديث، وسيكمل عند فتح التطبيق مرة أخرى.',
    'This happens once after the update. Your data is safe even if it is interrupted; it continues next time you open the app.',
  );
  String upgradeCopying(int pct) => _p('نحفظ نسخة احتياطية أولاً… $pct٪', 'Saving a safety copy first… $pct%');
  String upgradeWorking(int seconds) => _p('جاري التحديث… $seconds ثانية', 'Updating… $seconds s');
  String get upgradeFailedTitle => _p('تعذّر تحديث البيانات', 'Could not update your data');
  String get upgradeFailedNote => _p(
    'لم يتغير شيء في بياناتك، فهي كما كانت قبل التحديث. حاول مرة أخرى، وإن تكرر ذلك أرسل تقرير الأعطال للدعم. '
        'التقرير لا يحتوي على أسماء أو مبالغ أو مفاتيح.',
    'Nothing in your data was changed; it is as it was before the update. Try again, and if it happens again send the '
        'diagnostics report to support. The report holds no names, amounts or keys.',
  );
  String get upgradeShareReport => _p('مشاركة تقرير الأعطال', 'Share diagnostics report');

  // Sync diagnostics page.
  String get diagTitle => _p('تشخيص المزامنة', 'Sync diagnostics');
  String get diagNote => _p(
    'تقرير للدعم الفني. لا يحتوي على أسماء عملاء أو منتجات أو مبالغ أو مفاتيح أو أرقام أجهزة كاملة.',
    'A report for support. It holds no customer or product names, amounts, keys or full device ids.',
  );
  String get diagCopy => _p('نسخ التقرير', 'Copy report');
  String get diagSave => _p('حفظ التقرير', 'Save report');
  String get diagSaved => _p('تم حفظ التقرير', 'Report saved');
  String get diagSaveFailed => _p('تعذّر حفظ التقرير', 'Could not save the report');

  // Pairing QR scan screen (lib/screens/sync/sync_qr_scan_screen.dart).
  String get scanTitle => _p('امسح رمز الكمبيوتر', 'Scan the PC code');
  String get scanHint => _p('وجّه الكاميرا نحو الرمز الظاهر في ورقتك على الكمبيوتر.', 'Point the camera at the code shown in Waraqatak on the PC.');
  String get scanValidity => _p('الرمز صالح لدقيقتين ولمرة واحدة فقط. إن انتهى، انقر «رمز جديد» على الكمبيوتر.', 'The code is valid for 2 minutes and one use. If it expired, press "New code" on the PC.');
  String get scanPaste => _p('لصق نص الربط بدلاً من ذلك', 'Paste the link text instead');
  String get scanFromImage => _p('اختيار صورة للرمز من المعرض', 'Pick a picture of the code from the gallery');
  String get scanImageHint => _p('يمكنك تصوير شاشة الكمبيوتر أو أخذ لقطة شاشة للرمز ثم اختيارها هنا.', 'You can take a photo or screenshot of the code and pick it here.');
  String get scanImageNone => _p('لم نجد رمز ربط في هذه الصورة. اختر صورة أوضح للرمز كاملاً.', 'No link code was found in this picture. Pick a clearer picture of the whole code.');
  String get scanPermTitle => _p('نحتاج إذن الكاميرا', 'Camera permission needed');
  String get scanPermDenied => _p('لمسح رمز الربط يحتاج ورقتك إلى الكاميرا. لا نحفظ أي صورة. انقر «السماح بالكاميرا».', 'Waraqatak needs the camera to scan the link code. No picture is stored. Press "Allow camera".');
  String get scanAllow => _p('السماح بالكاميرا', 'Allow camera');
  String get scanPermPermanent => _p('إذن الكاميرا مرفوض لهذا التطبيق. افتح الإعدادات ثم «الأذونات» ← «الكاميرا» ← «السماح أثناء استخدام التطبيق»، ثم ارجع إلى هنا.', 'Camera access is denied for this app. Open settings, then Permissions → Camera → Allow while using the app, then come back.');
  String get scanPermRestricted => _p('الكاميرا معطّلة على هذا الجهاز من مدير الجهاز أو سياسة العمل. استخدم «لصق نص الربط» أو اختر صورة للرمز.', 'The camera is disabled on this device by its administrator or work policy. Use "Paste the link text" or pick a picture of the code.');
  String get scanOpenSettings => _p('فتح إعدادات التطبيق', 'Open app settings');
  String get scanRetry => _p('إعادة المحاولة', 'Retry');
  String get scanCopyDetails => _p('نسخ تفاصيل الخطأ', 'Copy error details');
  String get scanNoPreview => _p('لا تظهر صورة الكاميرا؟', 'No camera picture?');
  String get scanHelpTitle => _p('الكاميرا لا تعمل', 'The camera is not working');
  String get scanHelpCauses => _p(
    'الأسباب المعتادة:\n'
        '• إذن الكاميرا غير مسموح لورقتك (الإعدادات ← التطبيقات ← ورقتك ← الأذونات).\n'
        '• مفتاح «الوصول إلى الكاميرا» مغلق في الإعدادات السريعة أو «الخصوصية».\n'
        '• تطبيق آخر يستخدم الكاميرا الآن: أغلقه ثم أعد المحاولة.\n'
        'ويمكنك دائماً لصق نص الربط أو اختيار صورة للرمز.',
    'Usual causes:\n'
        '• Camera permission is not allowed for Waraqatak (Settings → Apps → Waraqatak → Permissions).\n'
        '• "Camera access" is switched off in Quick settings or Privacy.\n'
        '• Another app is using the camera: close it and retry.\n'
        'You can always paste the link text or pick a picture of the code.',
  );
  String get cameraTestTitle => _p('اختبار الكاميرا', 'Test camera');
  String get cameraTestOk => _p('الكاميرا تعمل.', 'The camera works.');
}
