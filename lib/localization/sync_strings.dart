import '../sync/sync_gate.dart';
import 'app_localizations.dart';

/// Device sync strings (contract section 12). Plain words for shop owners:
/// no "replica", "epoch" or "vector". Same wording as the Windows app
/// where the meaning is identical; "this phone" / "the PC" where it differs.
extension SyncStrings on AppLocalizations {
  String _p(String ar, String en) => isArabic ? ar : en;

  // Setup and connection status.
  String get syncTitle => _p('مزامنة الأجهزة', 'Device sync');
  String get syncSettingsEntry => _p('مزامنة الأجهزة', 'Device sync');
  /// Sync is a beta feature (owner decision, 1.7.0): labelled wherever it
  /// is offered, with a short note on its home screen.
  String get syncBetaBadge => _p('تجريبي', 'Beta');
  String get syncBetaNote => _p(
    'المزامنة ميزة تجريبية وقد تحدث فيها أخطاء. خذ نسخة احتياطية بانتظام. نحفظ نسخة احتياطية تلقائياً قبل استبدال أي بيانات.',
    'Sync is a beta feature and errors can happen. Keep regular backups. A backup is saved automatically before any data is replaced.',
  );
  String get syncSettingsSubtitle => _p('فواتيرك وأصنافك على الهاتف والكمبيوتر', 'See invoices and items on the phone and PC');
  String get linkDevice => _p('ربط كمبيوتر', 'Link a PC');
  String get syncNow => _p('مزامنة الآن', 'Sync now');
  String get linkedDevices => _p('الأجهزة المرتبطة', 'Linked devices');
  String get syncPause => _p('إيقاف المزامنة مؤقتاً', 'Pause sync');
  String get syncResume => _p('استئناف المزامنة', 'Resume sync');
  String get syncLog => _p('سجل المزامنة', 'Sync log');
  String get syncConflicts => _p('مراجعة التغييرات', 'Review changes');
  String get syncIntro => _p('أين توجد بيانات المحل الآن؟', 'Where is the shop data now?');
  String get syncLinkToPc => _p('مسح رمز الكمبيوتر', 'Scan the PC code');
  String get syncLinkToPcNote => _p('اختر هذا إذا كانت بيانات المحل على الكمبيوتر.', 'Choose this if the shop data is on the PC.');
  String get syncStart => _p('استخدام بيانات الهاتف', 'Use the phone data');
  String get syncStartPhoneNote => _p('اختر هذا لإرسال بيانات الهاتف إلى كمبيوتر جديد.', 'Choose this to send the phone data to a new PC.');
  String get syncStartNote => _p('نحفظ نسخة احتياطية أولاً. قد يتغيّر متوسط تكلفة بعض الأصناف عند مراجعة المخزون. قد يستغرق التجهيز بضع دقائق.', 'We save a backup first. Reviewing stock may change some average item costs. Setup may take a few minutes.');
  String get syncPrivacy => _p('تُنقل بياناتك مشفّرة بين أجهزتك. لا يستطيع الخادم قراءتها. لا تنتقل كلمات المرور أو مفتاح الترخيص أو إعدادات الطابعة.', 'Data is encrypted between devices. The server cannot read it. Passwords, the licence key and printer settings are excluded.');
  String get syncFirstProgress => _p('نجهّز بيانات المحل. اترك ورقتك مفتوحاً حتى يكتمل التجهيز.', 'Preparing shop data. Keep Waraqatak open until setup finishes.');
  String get syncImportingNote => _p('نحفظ نسخة احتياطية ونستلم بيانات المحل. اترك ورقتك مفتوحاً.', 'Backing up this device and receiving shop data. Keep Waraqatak open.');
  String get syncStatusLocal => _p('عبر شبكة المحل', 'Over the shop network');
  String get syncStatusInternet => _p('عبر الإنترنت', 'Over the internet');
  String get syncStatusOffline => _p('في انتظار الاتصال', 'Waiting for a connection');
  String get syncStatusPaused => _p('المزامنة متوقفة مؤقتاً', 'Sync paused');
  String get syncStatusSyncing => _p('المزامنة جارية…', 'Syncing…');
  String get syncStatusAttention => _p('تحتاج المزامنة إلى متابعة', 'Sync needs attention');
  String get syncNever => _p('لم يحدث اتصال بعد', 'No connection yet');
  String syncLastAt(String when) => _p('آخر اتصال $when', 'Last contact $when');
  String get syncWaitingPhone => _p('افتح ورقتك على الكمبيوتر وتأكد من اتصال الجهازين.', 'Open Waraqatak on the PC and check both connections.');
  String get syncCheckingSettings => _p('نتحقق من إعدادات المزامنة والترخيص…', 'Checking sync settings and licence…');
  String get syncCheckLicence => _p('التحقق من الترخيص', 'Check licence');
  String get syncNoPcYet => _p('الهاتف جاهز. اربط الكمبيوتر للبدء.', 'The phone is ready. Link a PC to begin.');
  String get syncRunningNow => _p('المزامنة جارية…', 'Syncing…');
  String get syncLimits => _p('لا تنتقل الصور والشعارات وملفات الأختام وبعض مبالغ المرتجعات. عند الربط تحلّ بيانات الجهاز الرئيسي محلّ بيانات الجهاز المستقبِل.', 'Images, logos, seal files and some return amounts are excluded. Linking replaces the receiving device’s data with the main device’s data.');
  String get syncPausedBanner => _p('المزامنة متوقفة مؤقتاً على هذا الجهاز.', 'Sync is paused on this device.');
  String get syncRestoreBanner => _p('لم يكتمل استلام بيانات المحل. افتح ورقتك على الجهاز الآخر واختر «مزامنة الآن». انتظر اكتمال الاستلام قبل إضافة فواتير جديدة.', 'Shop data is still incomplete. Open Waraqatak on the other device and choose Sync now. Wait for the transfer to finish before adding invoices.');
  String get syncPreparing => _p('نجهّز بيانات المحل…', 'Preparing shop data…');
  String get syncReceiving => _p('نستلم بيانات المحل…', 'Receiving shop data…');
  String get syncServiceUnavailable => _p('المزامنة غير متاحة حالياً', 'Sync is temporarily unavailable');

  String syncBlockText(SyncBlock b) => switch (b) {
    SyncBlock.none => '',
    SyncBlock.ownerOff => _p('لم تبدأ المزامنة على هذا الجهاز بعد.', 'Sync has not been set up on this device.'),
    SyncBlock.serviceOff => _p('المزامنة غير متاحة حالياً. يمكنك متابعة العمل والمحاولة لاحقاً.', 'Sync is temporarily unavailable. Keep working and try again later.'),
    SyncBlock.updateRequired => _p('يتطلب تشغيل المزامنة إصداراً أحدث. حدّث ورقتك.', 'Sync requires a newer version. Update Waraqatak.'),
    SyncBlock.licenceNeeded => _p('تحتاج المزامنة إلى ترخيص أو تجربة سارية. افتح «التفعيل والترخيص».', 'Sync requires an active licence or trial. Open License.'),
    SyncBlock.licenceNeedsInternet => _p('نحتاج إلى التحقق من الترخيص. تأكد من الاتصال بالإنترنت وأعد المحاولة.', 'The licence needs verification. Check the internet connection and retry.'),
    SyncBlock.paused => _p('اختر «استئناف المزامنة» للمتابعة.', 'Choose Resume sync to continue.'),
  };

  /// Log codes remain available separately in technical details.
  String syncLogText(String code) => switch (code) {
    'session_lan_ok' => _p('تمت المزامنة عبر الواي فاي', 'Synced over Wi-Fi'),
    'session_relay_ok' => _p('تمت المزامنة عبر الإنترنت', 'Synced over the internet'),
    'stock_baseline' => _p('اكتمل تجهيز بيانات المخزون', 'Stock data prepared'),
    'link_delivered_to_pc' => _p('أُرسلت دعوة الربط إلى الكمبيوتر', 'Link invitation sent to the PC'),
    'key_delivery' => _p('تم تحديث الاتصال الآمن', 'Secure connection updated'),
    'snapshot_not_newer' => _p('البيانات الحالية أحدث أو مماثلة', 'Current data is the same or newer'),
    'flags_missing' => syncErrorText(code),
    _ => syncErrorText(code.replaceFirst(RegExp(r'^(flags_|short_code_)'), '')),
  };

  String syncLogLine(String level, String code) => switch (code) {
    'session_lan_ok' || 'session_relay_ok' || 'stock_baseline' || 'link_delivered_to_pc' ||
    'key_delivery' || 'snapshot_not_newer' => syncLogText(code),
    _ when level == 'info' => _p('سُجّل نشاط للمزامنة', 'Sync activity recorded'),
    _ => syncLogText(code),
  };

  String get linkNeedsInternet => _p('الربط بهذه الطريقة يحتاج إلى الإنترنت. حاول لاحقاً.', 'This linking method requires internet access. Try again later.');

  String syncErrorText(String code) => switch (code) {
    'offline' => _p('لا يوجد اتصال بالإنترنت. اتصل بالواي فاي أو ببيانات الجوال ثم أعد المحاولة.', 'No internet connection. Use Wi-Fi or mobile data and retry.'),
    'server_unreachable' => _p('تعذّر الوصول إلى خدمة ورقتك. أعد المحاولة بعد قليل أو جرّب شبكة أخرى.', 'Waraqatak could not be reached. Retry shortly or try another network.'),
    'transport' => _p('تعذّر الاتصال الآن. تأكد من الشبكة وأعد المحاولة.', 'Could not connect. Check the network and retry.'),
    'server_busy' || 'busy' || 'rate_limited' || 'unavailable' => _p('الخدمة مشغولة حالياً. أعد المحاولة بعد قليل.', 'The service is busy. Try again shortly.'),
    'clock_skew' || 'hlc_far_ahead' => _p('يختلف الوقت بين الجهازين. اضبط التاريخ والوقت والمنطقة الزمنية على الجهازين ثم أعد المحاولة.', 'The device clocks differ. Check the date, time and time zone on both devices, then retry.'),
    'protocol_mismatch' || 'schema_mismatch' || 'unknown_method' => _p('إصدارا ورقتك غير متوافقين. حدّث التطبيق على الجهازين.', 'The app versions are incompatible. Update Waraqatak on both devices.'),
    'sync_disabled' => _p('المزامنة غير متاحة حالياً. تابع العمل وحاول لاحقاً.', 'Sync is temporarily unavailable. Keep working and try again later.'),
    'relay_disabled' => _p('المزامنة عبر الإنترنت غير متاحة حالياً. جرّب شبكة المحل إن أمكن.', 'Internet sync is unavailable. Try the shop network if available.'),
    'relay_route_missing' || 'not_found' => _p('خدمة المزامنة عبر الإنترنت غير متاحة. أرسل تقرير المزامنة إلى الدعم.', 'Internet sync is unavailable. Send the sync report to support.'),
    'key_scope_missing' || 'denied' => _p('هذا الإصدار لا يدعم المزامنة عبر الإنترنت. حدّث ورقتك.', 'This version cannot use internet sync. Update Waraqatak.'),
    'flags_missing' => _p('لم تصل إعدادات المزامنة بعد. تأكد من الاتصال وأعد المحاولة.', 'Sync settings have not arrived yet. Check the connection and retry.'),
    'cloud_not_configured' || 'invalid_key' || 'method_not_allowed' => _p('تعذّر إعداد خدمة المزامنة. حدّث ورقتك أو تواصل مع الدعم.', 'Sync could not be configured. Update Waraqatak or contact support.'),
    'licence_required' || 'licence_invalid' => _p('الترخيص أو التجربة غير سارية. افتح «التفعيل والترخيص» للتحقق.', 'The licence or trial is inactive. Open License to check.'),
    'hello_required' || 'licence_stale' => _p('نحتاج إلى التحقق من الترخيص مجدداً. أعد المحاولة وأنت متصل بالإنترنت.', 'The licence needs another check. Retry while online.'),
    'licence_legacy_key' => _p('هذا الترخيص يحتاج إلى تحديث لتشغيل المزامنة. تواصل مع الدعم.', 'This licence needs an update for sync. Contact support.'),
    'licence_not_activated' => _p('لم يكتمل تفعيل الجهاز. افتح «التفعيل والترخيص» وأنت متصل بالإنترنت.', 'Device activation is incomplete. Open License while online.'),
    'battery_saver' => _p('توفير البطارية يوقف المزامنة التلقائية عبر الإنترنت. اختر «مزامنة الآن» للمتابعة.', 'Battery saver pauses automatic internet sync. Choose Sync now to continue.'),
    'mobile_data_off' => _p('المزامنة عبر بيانات الجوال متوقفة. استخدم الواي فاي أو فعّل بيانات الجوال للمزامنة.', 'Sync over mobile data is off. Use Wi-Fi or enable mobile data for sync.'),
    'pc_not_found' => _p('تعذّر الوصول إلى الكمبيوتر. افتح ورقتك عليه وتأكد من اتصال الجهازين بالشبكة نفسها.', 'The PC could not be reached. Open Waraqatak there and check both devices are on the same network.'),
    'device_revoked' => _p('أُلغي ربط هذا الجهاز. بياناته ما زالت عليه. راجع الأجهزة المرتبطة على الجهاز الرئيسي.', 'This device was unlinked. Its data remains here. Check Linked devices on the main device.'),
    'unknown_device' => _p('لم يكتمل تسجيل الجهاز. افتح ورقتك على الجهاز الرئيسي ثم أعد المحاولة.', 'Device registration is incomplete. Open Waraqatak on the main device and retry.'),
    'device_cap' => _p('الحد الأقصى كمبيوتر واحد و٣ هواتف. ألغِ ربط جهاز قديم للمتابعة.', 'The limit is one PC and three mobile devices. Unlink an old device to continue.'),
    'pc_already_linked' => _p('يوجد كمبيوتر مرتبط بالفعل. ألغِ ربطه أولاً إذا أردت استبداله.', 'A PC is already linked. Unlink it first to replace it.'),
    'qr_expired' => _p('انتهت صلاحية الرمز. اختر «رمز جديد» وأعد المحاولة.', 'The code expired. Choose New code and retry.'),
    'qr_expired_join' => _p('انتهت صلاحية الرمز. اختر «رمز جديد» على الكمبيوتر ثم امسحه مجدداً.', 'The code expired. Choose New code on the PC and scan again.'),
    'qr_used' || 'pairing_slot_used' => _p('استُخدم الرمز بالفعل. أنشئ رمزاً جديداً على الجهاز الرئيسي.', 'This code has already been used. Create a new code on the main device.'),
    'qr_invalid' || 'invalid_pairing' => _p('تعذّر قراءة رمز الربط. استخدم رمزاً جديداً أو انسخ نص الربط كاملاً.', 'The link code could not be read. Use a new code or copy the complete link text.'),
    'pairing_rejected' => _p('لم يكتمل الربط. ابدأ من جديد إذا أردت المحاولة مرة أخرى.', 'Linking did not finish. Start again to retry.'),
    'paste_empty' => _p('الصق نص الربط كاملاً للمتابعة.', 'Paste the complete link text to continue.'),
    'not_link_code' => _p('هذا الرمز غير مناسب لهذه الخطوة. امسح الرمز المعروض في ورقتك على الكمبيوتر.', 'This code does not match this step. Scan the code displayed in Waraqatak on the PC.'),
    'code_mismatch' => _p('الرقمان مختلفان. لا تؤكد الربط. على الكمبيوتر، ألغِ ربط هذا الهاتف إن ظهر في «الأجهزة المرتبطة»، ثم ابدأ من جديد.', 'The numbers differ. Do not confirm. On the PC, unlink this phone if it appears in Linked devices, then start again.'),
    'already_member' => _p('هذا الجهاز مرتبط بالفعل. افتح «الأجهزة المرتبطة» لمراجعة الربط.', 'This device is already linked. Open Linked devices to review it.'),
    'not_member' => _p('لم يبدأ الربط على هذا الجهاز. ارجع إلى مزامنة الأجهزة للبدء.', 'Linking has not started on this device. Return to Device sync to begin.'),
    'not_admin' || 'primary_only' => _p('هذا الإجراء متاح على الجهاز الرئيسي. افتح ورقتك عليه للمتابعة.', 'This action is available on the main device. Open Waraqatak there to continue.'),
    'leave_offline' => _p('توقفت المزامنة على هذا الجهاز دون اتصال. راجع «الأجهزة المرتبطة» على الجهاز الرئيسي وألغِ ربطه إن ظهر.', 'Sync stopped while offline. Check Linked devices on the main device and unlink this device if listed.'),
    'group_quota' => _p('امتلأت مساحة المزامنة المخصّصة للمحل. تواصل مع الدعم لزيادة المساحة.', 'The shop’s sync storage is full. Contact support for more space.'),
    'too_large' => _p('تعذّر نقل بعض البيانات لأن حجمها يتجاوز الحد المسموح. حدّث ورقتك على الجهازين، وإن تكرر ذلك فأرسل التقرير إلى الدعم.', 'Some data exceeds the transfer size limit. Update Waraqatak on both devices. If this continues, send the report to support.'),
    'cursor_expired' || 'snapshot_unavailable' || 'relay_gap' => _p('ننتظر بيانات أحدث من الجهاز الآخر. افتح ورقتك عليه واختر «مزامنة الآن».', 'Waiting for newer data from the other device. Open Waraqatak there and choose Sync now.'),
    'snapshot_key_missing' || 'no_group_key' => _p('لم يكتمل تجهيز الاتصال الآمن. افتح ورقتك على الجهاز الرئيسي وأعد المزامنة.', 'Secure access is not ready yet. Open Waraqatak on the main device and sync again.'),
    'needs_snapshot' => _p('لم يكتمل استلام بيانات المحل. افتح ورقتك على الجهاز الآخر وأعد المزامنة.', 'Shop data is incomplete. Open Waraqatak on the other device and sync again.'),
    'verify_failed' => _p('تعذّر التأكد من تطابق البيانات. أرسل تقرير المزامنة إلى الدعم للمراجعة.', 'The data could not be verified. Send the sync report to support for review.'),
    'paid_mismatch' => _p('بعض مبالغ الفواتير أو المشتريات لا تطابق الدفعات المسجّلة. افتح «فحص سلامة البيانات» لمراجعتها قبل بدء المزامنة.', 'Some invoice or purchase amounts differ from their recorded payments. Open Data Health & Diagnostics before starting sync.'),
    'seal_before_restore_failed' || 'seal_before_restore' => _p('تعذّر تجهيز بعض التغييرات قبل الاستعادة. راجع التغييرات الأخيرة وتواصل مع الدعم إذا لم تظهر.', 'Some changes could not be prepared before the restore. Check recent changes and contact support if any are missing.'),
    'no_safety_backup' => _p('النسخة الاحتياطية المطلوبة غير متاحة. راجع النسخ الاحتياطية في الإعدادات.', 'The required backup is unavailable. Check backups in Settings.'),
    'secret_storage' => _p('تعذّر حفظ معلومات الاتصال الآمن. أعد تشغيل الجهاز وحاول مجدداً.', 'Secure connection details could not be saved. Restart the device and retry.'),
    'group_mismatch' || 'invalid_group' => _p('بيانات الربط لا تخص الجهاز المطلوب. راجع الأجهزة المرتبطة وابدأ برمز جديد.', 'The link does not match the intended devices. Check Linked devices and start with a new code.'),
    'group_not_found' || 'group_exists' => _p('تعذّر تأكيد الربط. افتح ورقتك على الجهاز الرئيسي وأعد المحاولة.', 'Linking could not be confirmed. Open Waraqatak on the main device and retry.'),
    'bad_signature' || 'bad_envelope' || 'equivocation' || 'replica_not_owned' || 'wrap_open_failed' => _p('تعذّر التحقق من بعض البيانات الواردة. أرسل تقرير المزامنة إلى الدعم.', 'Some incoming data could not be verified. Send the sync report to support.'),
    'replayed_request' || 'invalid_cursor' || 'invalid_input' || 'invalid_json' => _p('تعذّر إكمال الطلب. أعد المحاولة، وإن تكرر ذلك فأرسل التقرير إلى الدعم.', 'The request could not be completed. Retry and send the report to support if it continues.'),
    'append_delete_ignored' || 'delete_blocked' => _p('تعذّر تطبيق أحد التغييرات. راجع السجل وتواصل مع الدعم عند الحاجة.', 'A change could not be applied. Review the log and contact support if needed.'),
    'owner_off' => _p('لم تبدأ المزامنة بعد. اختر مصدر بيانات المحل للبدء.', 'Sync is not set up. Choose the shop data source to begin.'),
    'paused' => _p('المزامنة متوقفة مؤقتاً. اختر «استئناف المزامنة».', 'Sync is paused. Choose Resume sync.'),
    _ => _p('تعذّر إكمال المزامنة. أعد المحاولة، وإن تكررت المشكلة فأرسل التقرير إلى الدعم.', 'Sync could not finish. Retry and send the report to support if the problem continues.'),
  };

  // Link a PC.
  String get linkStep1 => _p('على الكمبيوتر، افتح «مزامنة الأجهزة» واختر «استيراد من الهاتف».', 'On the PC, open Device sync and choose Import from phone.');
  String get linkStep2 => _p('امسح رمز الكمبيوتر لإرسال دعوة الربط.', 'Scan the PC code to send the invitation.');
  String get linkStep3 => _p('وافق على الطلب، ثم قارن الأرقام الستة على الجهازين.', 'Approve the request, then compare the six digits on both devices.');
  String linkExpiresIn(int seconds) => _p('ينتهي الرمز خلال $seconds ثانية', 'Code expires in $seconds s');
  String get linkNewCode => _p('رمز جديد', 'New code');
  String get linkCodeExpired => _p('انتهت صلاحية الرمز. اختر «رمز جديد».', 'Code expired. Choose New code.');
  String get linkWaitingScan => _p('في انتظار طلب الكمبيوتر…', 'Waiting for the PC request…');
  String linkRequestFrom(String name, String platform) => _p('طلب ربط من $name ($platform)', 'Link request from $name ($platform)');
  String get linkCompare => _p('هل تعرف هذا الجهاز؟ بعد الموافقة سيظهر الرقم عليه للمقارنة.', 'Do you recognize this device? After approval, it will display the number for comparison.');
  String get linkApprove => _p('الموافقة على الربط', 'Approve link');
  String get linkReject => _p('رفض', 'Reject');
  String get linkApproved => _p('تمت الموافقة. قارن الأرقام الستة ثم أكّد الربط على الكمبيوتر إذا تطابقت.', 'Approved. Compare the six digits and confirm on the PC if they match.');
  String get linkApprovedCheck => _p('إذا اختلف الرقمان، لا تؤكد الربط وألغِ ربط الجهاز من هنا.', 'If the numbers differ, do not confirm. Unlink the device here.');
  String get linkUnlinkNow => _p('إلغاء ربط هذا الجهاز', 'Unlink this device');
  String get linkRejected => _p('رُفض الطلب. يمكنك إنشاء رمز جديد.', 'Request rejected. You can create a new code.');
  String get linkCopyText => _p('نسخ نص الربط', 'Copy link text');
  String get platformPhone => _p('هاتف', 'Phone');
  String get platformWindows => _p('كمبيوتر ويندوز', 'Windows PC');
  String get invitePcTitle => _p('ربط كمبيوتر', 'Link a PC');
  String get invitePcNote => _p('يلزم اتصال الجهازين بالإنترنت لإتمام الربط.', 'Both devices need internet access to link.');
  String get linkCancel => _p('إلغاء طلب الربط', 'Cancel link request');
  String get linkScanPc => _p('مسح رمز الكمبيوتر', 'Scan the PC code');
  String get linkScanPcNote => _p('يظهر الرمز عند اختيار «استيراد من الهاتف» على الكمبيوتر.', 'The code appears when you choose Import from phone on the PC.');
  String get linkDelivered => _p('أُرسلت الدعوة. انتظر طلب الكمبيوتر هنا.', 'Invitation sent. Wait here for the PC request.');
  String get linkShortCodeTitle => _p('أدخل هذا الرمز على الكمبيوتر', 'Enter this code on the PC');
  String get linkShortCodeNote => _p('صالح لدقيقتين ولمرة واحدة.', 'Valid for two minutes and one use.');
  String get linkCopyTextAlt => _p('نسخ نص الربط', 'Copy link text');
  String linkCodeSemantics(String digits) => _p('رقم التحقق من اليسار إلى اليمين، ${digits.split('').join(' ')}', 'Verification digits, left to right, ${digits.split('').join(' ')}');
  String get linkQrSemantics => _p('رمز ربط صالح لدقيقتين ولمرة واحدة.', 'Link code valid for two minutes and one use.');
  String linkShortCodeSemantics(String code) => _p('الرمز القصير من اليسار إلى اليمين، ${code.split('').join(' ')}', 'Short code, left to right, ${code.split('').join(' ')}');

  // Receive PC data.
  String get importFromPhone => _p('استيراد من الهاتف', 'Import from phone');
  String get joinTitle => _p('استلام بيانات الكمبيوتر', 'Receive PC data');
  String get joinStep1 => _p('على الكمبيوتر، افتح «مزامنة الأجهزة» واختر «ربط هاتف».', 'On the PC, open Device sync and choose Link a phone.');
  String get joinStep2 => _p('امسح الرمز الظاهر على الكمبيوتر.', 'Scan the code displayed on the PC.');
  String get joinStep3 => _p('وافق على الكمبيوتر، ثم قارن الأرقام الستة على الجهازين.', 'Approve on the PC, then compare the six digits on both devices.');
  String get joinScan => _p('مسح رمز الكمبيوتر', 'Scan the PC code');
  String get joinCameraNote => _p('نستخدم الكاميرا لقراءة الرمز فقط ولا نحفظ الصور.', 'The camera reads the code only. No images are saved.');
  String get joinPasteInstead => _p('لصق نص الربط', 'Paste link text');
  String get joinField => _p('نص الربط من الكمبيوتر', 'Link text from the PC');
  String get joinContinue => _p('متابعة', 'Continue');
  String get joinWaiting => _p('أُرسل الطلب. وافق عليه على الكمبيوتر.', 'Request sent. Approve it on the PC.');
  String get joinCompare => _p('هل يظهر الرقم نفسه على الكمبيوتر؟', 'Does the PC show the same number?');
  String get joinConfirm => _p('الرقم مطابق، استلام بيانات الكمبيوتر', 'Numbers match, receive PC data');
  String get joinMismatch => _p('الرقمان مختلفان', 'Numbers differ');
  String get joinReplaceNote => _p('سنحفظ نسخة احتياطية من بيانات الهاتف، ثم نستبدلها ببيانات الكمبيوتر. لن ندمج البيانات.', 'We will back up the phone, then replace its data with the PC data. The two sets of data will not be merged.');
  String get joinDone => _p('تم ربط الجهازين.', 'Devices linked.');
  String get joinNeedsLicence => _p('يتطلب الربط ترخيصاً أو تجربة سارية. افتح «التفعيل والترخيص» للمتابعة.', 'Linking requires an active licence or trial. Open License to continue.');
  String get joinNeedsInternet => _p('يمكن الربط عبر شبكة المحل أو الإنترنت. قد نحتاج إلى الإنترنت للتحقق من الترخيص.', 'Linking can use the shop network or internet. Licence verification may require internet access.');

  // Devices, review and recovery.
  String get thisDevice => _p('هذا الجهاز', 'This device');
  String get adminBadge => _p('الجهاز الرئيسي', 'Main device');
  String get deviceRemoved => _p('أُلغي ربطه', 'Unlinked');
  String get unlinkDevice => _p('إلغاء الربط', 'Unlink');
  String unlinkConfirmTitle(String name) => _p('إلغاء ربط «$name»؟', 'Unlink "$name"?');
  String get unlinkExplain => _p('ستتوقف مشاركة التغييرات مع هذا الجهاز. ستبقى البيانات الموجودة عليه وعلى أجهزتك الأخرى.', 'This device will stop exchanging changes. Existing data stays on this and the other devices.');
  String get leaveGroup => _p('إيقاف المزامنة على هذا الهاتف', 'Stop sync on this phone');
  String get leaveExplain => _p('ستبقى بيانات هذا الجهاز عليه. لن تصل التغييرات غير المرسلة إلى الأجهزة الأخرى. اختر «مزامنة الآن» قبل الإيقاف إن أمكن.', 'Data stays on this device. Unsent changes will not reach the other devices. Choose Sync now before stopping if possible.');
  String get conflictsEmpty => _p('لا توجد تغييرات تحتاج إلى مراجعة.', 'No changes need review.');
  String get conflictsExplain => _p('بعض التغييرات تحتاج إلى مراجعتك. راجع كل حالة قبل اختيار الإجراء المناسب.', 'Some changes need review. Check each item before choosing an action.');
  String conflictDocument(String number) => _p('المستند $number', 'Document $number');
  String get conflictKeep => _p('إبقاء النسخة الحالية', 'Keep current version');
  String get conflictReapply => _p('تطبيق النسخة الأخرى كتعديل جديد', 'Apply other version as a new edit');
  String get conflictKindEdit => _p('عُدّل المستند على جهازين', 'Edited on two devices');
  String get conflictKindAfterDelete => _p('عُدّل المستند بعد حذفه', 'Edited after deletion');
  String get conflictKindNumber => _p('استُخدم الرقم نفسه على جهازين', 'Same number used on two devices');
  String get conflictKindClosed => _p('المستند ضمن فترة محاسبية مقفلة', 'Document belongs to a closed period');
  String get conflictKindOther => _p('تغيير لم يُطبّق', 'Change not applied');
  String get rollbackTitle => _p('استعادة النسخة الاحتياطية', 'Restore safety backup');
  String get rollbackExplain => _p('ستتوقف المزامنة على هذا الجهاز وتُستبدل بياناته بالنسخة الاحتياطية المحفوظة. لن تظهر عليه التغييرات اللاحقة للنسخة. لن تتغير بيانات الأجهزة الأخرى.', 'Sync will stop on this device and its data will be replaced by the saved backup. Later changes will no longer appear here. Other devices are unaffected.');
  String get adminOnlyReadOnly => _p('هذه الصفحة للعرض فقط. يمكنك تعديلها من الجهاز الرئيسي.', 'This page is read-only. Make changes on the main device.');

  // Network and support.
  String get lanHelpTitle => _p('مساعدة الاتصال بالكمبيوتر', 'PC connection help');
  String get lanHelpSteps => _p('١. افتح ورقتك على الكمبيوتر وتأكد من تشغيل المزامنة. ٢. استخدم شبكة الواي فاي نفسها على الجهازين. ٣. جرّب شبكة المحل الرئيسية بدلاً من شبكة الضيوف، أو استخدم الإنترنت إن كان متاحاً.', '1. Open Waraqatak on the PC and check sync is enabled. 2. Use the same Wi-Fi on both devices. 3. Try the main shop network instead of guest Wi-Fi, or use the internet if available.');
  String get mobileDataTitle => _p('المزامنة عبر بيانات الجوال', 'Sync over mobile data');
  String get mobileDataNote => _p('أوقف هذا الخيار لتوفير الرصيد. ستنتظر المزامنة عبر الإنترنت اتصالاً غير محدود الاستخدام.', 'Turn this off to save data. Internet sync will wait for an unmetered connection.');
  String get mobileDataEnable => _p('السماح باستخدام بيانات الجوال', 'Allow mobile data');
  String get issueCopyDetails => _p('نسخ التفاصيل', 'Copy details');
  String get copied => _p('تم النسخ', 'Copied');
  String get diagTitle => _p('تقرير المزامنة', 'Sync report');
  String get diagNote => _p('يساعد التقرير فريق الدعم. لا يتضمن أسماء العملاء أو الأصناف أو المبالغ أو المفاتيح أو أرقام الأجهزة الكاملة.', 'This report helps support. It excludes customer and item names, amounts, keys and full device IDs.');
  String get diagCopy => _p('نسخ التقرير', 'Copy report');
  String get diagSave => _p('حفظ التقرير', 'Save report');
  String get diagSaved => _p('تم حفظ التقرير.', 'Report saved.');
  String get diagFailed => _p('تعذّر إعداد التقرير. أعد المحاولة.', 'Could not prepare the report. Try again.');
  String get diagSaveFailed => _p('تعذّر حفظ التقرير. اختر مكاناً آخر أو انسخ التقرير.', 'Could not save the report. Choose another location or copy the report.');

  // Camera.
  String get scanTitle => _p('امسح رمز الكمبيوتر', 'Scan the PC code');
  String get scanHint => _p('ضع الرمز الظاهر على الكمبيوتر داخل الإطار.', 'Fit the code on the PC inside the frame.');
  String get scanValidity => _p('الرمز صالح لدقيقتين. إن انتهى، اختر «رمز جديد» على الكمبيوتر.', 'The code lasts two minutes. If it expires, choose New code on the PC.');
  String get scanPaste => _p('لصق نص الربط', 'Paste link text');
  String get scanFromImage => _p('اختيار صورة الرمز', 'Choose a code image');
  String get scanImageHint => _p('اختر صورة واضحة يظهر فيها الرمز كاملاً.', 'Choose a clear image showing the entire code.');
  String get scanImageNone => _p('لم يظهر رمز واضح في الصورة. اختر صورة أوضح.', 'No clear code was found. Choose a clearer image.');
  String get scanPermTitle => _p('السماح باستخدام الكاميرا', 'Camera access');
  String get scanPermDenied => _p('نحتاج إلى الكاميرا لقراءة الرمز فقط. اختر «السماح بالكاميرا» للمتابعة.', 'Camera access is needed to read the code. Choose Allow camera to continue.');
  String get scanAllow => _p('السماح بالكاميرا', 'Allow camera');
  String get scanPermPermanent => _p('افتح إعدادات التطبيق، ثم الأذونات، واسمح باستخدام الكاميرا أثناء تشغيل ورقتك.', 'Open app settings, choose Permissions and allow camera access while using Waraqatak.');
  String get scanPermRestricted => _p('استخدام الكاميرا محظور على هذا الجهاز. اختر صورة الرمز أو استخدم طريقة ربط أخرى.', 'Camera access is restricted on this device. Choose a code image or another linking method.');
  String get scanOpenSettings => _p('فتح إعدادات التطبيق', 'Open app settings');
  String get scanSettingsFailed => _p('تعذّر فتح الإعدادات. افتح إعدادات الهاتف ثم التطبيقات ثم ورقتك.', 'Could not open settings. Open phone Settings, then Apps, then Waraqatak.');
  String get scanRetry => _p('إعادة المحاولة', 'Retry');
  String get scanCopyDetails => _p('نسخ التفاصيل', 'Copy details');
  String get scanNoPreview => _p('لا تظهر صورة الكاميرا؟', 'No camera preview?');
  String get scanHelpTitle => _p('تعذّر تشغيل الكاميرا', 'Camera could not start');
  String get scanHelpCauses => _p('تأكد من السماح بالكاميرا في إعدادات ورقتك ومن تشغيل الوصول إلى الكاميرا في إعدادات الخصوصية. أغلق أي تطبيق آخر يستخدم الكاميرا ثم أعد المحاولة.', 'Check Waraqatak’s camera permission and camera access in Privacy settings. Close other apps using the camera and retry.');
  String get cameraTestTitle => _p('اختبار الكاميرا', 'Test camera');
  String get cameraTestOk => _p('الكاميرا تعمل.', 'The camera works.');

  // Status and actions.
  String get syncStatusNotSetUp => _p('لم تبدأ المزامنة بعد', 'Sync is not set up');
  String get syncStatusReady => _p('جاهز لربط جهاز', 'Ready to link a device');
  String get syncStatusActive => _p('المزامنة مفعّلة', 'Sync active');
  String get syncStatusWaitingPeer => _p('في انتظار الجهاز الآخر', 'Waiting for the other device');
  String get syncStatusWaitingData => _p('في انتظار بيانات المحل', 'Waiting for shop data');
  String get syncStatusReview => _p('تغييرات تحتاج إلى مراجعة', 'Changes need review');
  String get syncMoreOptions => _p('المزيد من الخيارات', 'More options');
  String get syncAdvanced => _p('إعدادات متقدمة', 'Advanced');
  String get syncDangerTitle => _p('إيقاف الربط والاستعادة', 'Disconnect and restore');
  String get syncPrivacyTitle => _p('خصوصية البيانات', 'Data privacy');
  String get syncLimitsTitle => _p('ما البيانات التي تنتقل؟', 'What data is transferred?');
  String get syncSourcePc => _p('على الكمبيوتر', 'On the PC');
  String get syncSourcePhone => _p('على الهاتف', 'On the phone');
  String get syncReplaceSummary => _p('نحفظ نسخة احتياطية قبل استبدال بيانات الجهاز المستقبِل. لا ندمج البيانات.', 'We back up the receiving device before replacing its data. Data is never merged.');
  String get syncPreviousDevices => _p('أجهزة أُلغي ربطها', 'Previously linked devices');
  String get syncHistoryEmpty => _p('لا يوجد نشاط مسجّل بعد.', 'No activity recorded yet.');
  String get syncViewDetails => _p('عرض التفاصيل', 'View details');
  String get syncOpenLicence => _p('فتح التفعيل والترخيص', 'Open License');
  String get syncOpenHealth => _p('فتح فحص سلامة البيانات', 'Open Data Health & Diagnostics');
  String get linkOtherMethods => _p('طرق ربط أخرى', 'Other linking methods');
  String get linkShowQr => _p('عرض رمز الربط', 'Show link QR');
  String get linkUseShortCode => _p('استخدام الرمز القصير', 'Use short code');
  String get linkSending => _p('نرسل دعوة الربط…', 'Sending invitation…');
  String get joinSending => _p('نرسل طلب الربط…', 'Sending link request…');
  String get joinCancel => _p('إلغاء الطلب', 'Cancel request');
  String get joinComplete => _p('اكتمل الربط واستلام البيانات.', 'Linking and data transfer completed.');
  String get joinIncomplete => _p('تم الربط. ننتظر اكتمال استلام البيانات.', 'Devices linked. Waiting for the data transfer to finish.');
  String get scanTicketValidity => _p('يتجدد رمز الكمبيوتر تلقائياً. امسح الرمز الظاهر الآن.', 'The PC code refreshes automatically. Scan the current code.');
  String get scanTicketAlternatives => _p('استخدام طريقة أخرى', 'Use another method');
  String get scanStarting => _p('نجهّز الكاميرا…', 'Starting camera…');
  String get scanChecking => _p('نتحقق من إذن الكاميرا…', 'Checking camera permission…');
  String get diagShowReport => _p('عرض التقرير', 'View report');
  String get diagPreparing => _p('نجهّز التقرير…', 'Preparing report…');
  String conflictReference(String id) => _p('المرجع $id', 'Reference $id');
  String get conflictEditHelp => _p('توجد نسختان من المستند. يمكنك إبقاء الحالية أو تطبيق الأخرى كتعديل جديد.', 'Two versions are available. Keep the current one or apply the other as a new edit.');
  String get conflictReapplyConfirm => _p('سيُطبّق محتوى النسخة الأخرى كتعديل جديد ويُرسل إلى الأجهزة المرتبطة.', 'The other version will be applied as a new edit and sent to linked devices.');
  String get syncWorking => _p('جارٍ التنفيذ…', 'Working…');

  String get upgradeOpenFailedNote => _p('تعذّر فتح بياناتك. حاول مرة أخرى، وإن تكررت المشكلة فشارك تقرير الأعطال مع الدعم. التقرير لا يحتوي على أسماء أو مبالغ أو مفاتيح.', 'Your data could not be opened. Try again; if it keeps happening, share the diagnostics report with support. The report holds no names, amounts or keys.');
  String get shareFailed => _p('تعذّرت مشاركة التقرير.', 'Could not share the report.');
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
}
