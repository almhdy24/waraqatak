import 'app_localizations.dart';

/// Messages for the licence activation flow of the Elmahdi Cloud system
/// (docs/LICENSE_FLOWS_NEW_SYSTEM.md). Arabic first, English second.
///
/// Rules for every text here: say what happened, say what the user can do, and
/// send anything the user cannot fix to support through the About page. Nothing
/// mentions buying, prices or payment. Digits are Western (0-9).
extension LicenseStrings on AppLocalizations {
  String _l(String ar, String en) => langCode == 'ar' ? ar : en;

  // Unknown, used, expired (24 hours) or cancelled code, or a malformed one.
  String get activationInvalidKey => _l(
    'هذا المفتاح غير صالح. قد يكون مكتوباً بشكل خاطئ، أو سبق استخدامه، أو مرّت 24 ساعة على إصداره، أو أُلغي.',
    'This key is not valid. It may be mistyped, already used, more than 24 hours old, or cancelled.',
  );
  String get activationInvalidKeyTip => _l(
    'انسخ المفتاح كاملاً كما وصلك دون مسافات. إن كان صحيحاً، تواصل مع الدعم من صفحة «عن ورقتك» ليرسلوا لك مفتاحاً جديداً.',
    'Copy the key exactly as you received it (it starts with lic_). If it is correct, contact support from the About page for a new key.',
  );

  String get activationAlreadyInUse => _l(
    'هذا المفتاح مرتبط بجهاز آخر ولا يمكن استخدامه هنا.',
    'This key is already linked to another device and cannot be used here.',
  );
  String get activationAlreadyInUseTip => _l(
    'إذا غيّرت هاتفك أو أعدت تثبيت التطبيق، تواصل مع الدعم من صفحة «عن ورقتك» ليحرروا الجهاز القديم أو يرسلوا لك مفتاحاً جديداً.',
    'If you changed phones or reinstalled the app, contact support from the About page. They can release the old device or send a new key.',
  );

  String get activationWrongDevice => _l(
    'هذا المفتاح مخصص لجهاز آخر، ولا يمكن تفعيله على هذا الجهاز.',
    'This key was issued for a different device and cannot be activated on this one.',
  );
  String get activationWrongDeviceTip => _l(
    'إن كان هذا جهازك الجديد، افتح «التفعيل والترخيص» في الإعدادات وانسخ «بصمة جهازي»، ثم أرسلها إلى الدعم من صفحة «عن ورقتك».',
    'If this is your new device, open License in Settings, copy "my device fingerprint" and send it to support from the About page.',
  );

  String get activationLicenseEnded => _l(
    'انتهى هذا الترخيص أو أُلغي، لذلك لا يمكن تفعيله.',
    'This licence has ended or was cancelled, so it cannot be activated.',
  );
  String get activationLicenseEndedTip => _l(
    'للسؤال عن حالة ترخيصك، تواصل مع الدعم من صفحة «عن ورقتك».',
    'To ask about the state of your licence, contact support from the About page.',
  );

  String get activationNeedsSupport => _l(
    'لا يمكن إتمام التفعيل من التطبيق حالياً.',
    'Activation cannot be completed from the app right now.',
  );
  String get activationNeedsSupportTip => _l(
    'هذه المشكلة ليست من جهازك. تواصل مع الدعم من صفحة «عن ورقتك»، واذكر الرقم المرجعي إن ظهر.',
    'This is not a problem with your device. Contact support from the About page and mention the reference number if one is shown.',
  );

  String get activationTooMany => _l(
    'أُجريت محاولات كثيرة في وقت قصير. انتظر بضع دقائق ثم حاول مرة أخرى.',
    'There were too many attempts in a short time. Wait a few minutes and try again.',
  );
  String get activationTooManyTip => _l(
    'يمكنك متابعة استخدام التطبيق أثناء الانتظار.',
    'You can keep using the app while you wait.',
  );

  String get activationOffline => _l(
    'التفعيل يحتاج إلى الإنترنت ولا يمكن إتمامه الآن. الترخيص المفعَّل مسبقاً يعمل بدون إنترنت.',
    'Activation needs the internet and cannot finish now. A licence that is already active keeps working offline.',
  );
  String get activationOfflineTip => _l(
    'شغّل بيانات الهاتف أو الواي فاي ثم اضغط «تفعيل» مرة أخرى.',
    'Turn on mobile data or Wi-Fi, then tap Activate again.',
  );

  String get activationDeviceUnavailable => _l(
    'تعذّر التعرف على هذا الجهاز بشكل آمن، لذلك لم يبدأ التفعيل.',
    'This device could not be identified securely, so activation did not start.',
  );
  String get activationDeviceUnavailableTip => _l(
    'أعد تشغيل الهاتف وحاول مرة أخرى. إن تكرر ذلك، تواصل مع الدعم من صفحة «عن ورقتك».',
    'Restart your phone and try again. If it happens again, contact support from the About page.',
  );

  String get activationStorageFailed => _l(
    'قُبل المفتاح لكن تعذّر حفظه على هذا الجهاز.',
    'The key was accepted but could not be saved on this device.',
  );
  String get activationStorageFailedTip => _l(
    'تأكد من توفر مساحة على الهاتف ثم حاول مرة أخرى. إن ظهر أن المفتاح مستخدم، تواصل مع الدعم من صفحة «عن ورقتك» ليحرروه لك.',
    'Make sure the phone has free space and try again. If the key then shows as used, contact support from the About page to have it released.',
  );

  String get activationUnexpected => _l(
    'حدث خلل غير متوقع في التطبيق أثناء التفعيل.',
    'The app hit an unexpected problem during activation.',
  );
  String get activationUnexpectedTip => _l(
    'حاول مرة أخرى. إن تكرر ذلك، تواصل مع الدعم من صفحة «عن ورقتك».',
    'Try again. If it happens again, contact support from the About page.',
  );

  // License details section.
  String get licenseDeviceNoticeTitle =>
      _l('الترخيص مرتبط بهذا الجهاز', 'The licence is tied to this device');
  String get licenseDeviceNoticeBody => _l(
    'يُربط الترخيص بالجهاز الذي فعّلته عليه ويعمل بدون إنترنت حتى تاريخ انتهائه. عند تغيير الهاتف أو إعادة تثبيت التطبيق أو مسح بياناته، تحتاج إلى مفتاح جديد من الدعم عبر صفحة «عن ورقتك». أما «بصمة جهازي» فهي رمز مشفّر لا يكشف بيانات هاتفك، ويستعمله الدعم لربط المفتاح بهذا الجهاز تحديداً.',
    'The licence is tied to the device you activated it on and works offline until its end date. If you change phones, reinstall the app or clear its data, you need a new key from support through the About page. "My device fingerprint" is a coded value that does not reveal your phone data. Support uses it to tie a key to this exact device.',
  );

  // Local licence and trial alerts in the notifications list. They are worded
  // here from the alert id (see InboxPresenter), never from stored text.

  String licenseAlertTitle(int id) => switch (id) {
    -101 => _l('بدأت الفترة التجريبية المجانية', 'Free trial started'),
    -102 => _l('الفترة التجريبية توشك على الانتهاء', 'Free trial ending soon'),
    -103 => _l('انتهت الفترة التجريبية المجانية', 'Free trial ended'),
    -104 => _l('تم التفعيل بنجاح', 'Activated successfully'),
    -105 => _l('التفعيل يوشك على الانتهاء', 'Activation ending soon'),
    -106 => _l('انتهى التفعيل', 'Activation ended'),
    -107 => _l('أُلغي التفعيل على هذا الجهاز', 'Activation was cancelled on this device'),
    -108 => _l('تعذّر التحقق من التفعيل الآن', 'Could not check activation now'),
    _ => '',
  };

  /// [days] is the days left, [date] the end date already formatted (2027/04/03).
  String licenseAlertBody(int id, {int? days, String? date}) => switch (id) {
    -101 => days == null
        ? _l('أهلاً بك في ورقتك. جميع ميزات Pro متاحة لك خلال الفترة التجريبية.', 'Welcome to Waraqatak. All Pro features are open to you during the trial.')
        : _l('أهلاً بك في ورقتك. جميع ميزات Pro متاحة لك خلال الفترة التجريبية. الأيام المتبقية: $days.', 'Welcome to Waraqatak. All Pro features are open to you during the trial. Days left: $days.'),
    -102 => days == null
        ? _l('تقترب الفترة التجريبية من نهايتها. إذا كان لديك مفتاح تفعيل فأدخله لمواصلة استخدام ميزات Pro.', 'Your trial is close to its end. If you have an activation key, enter it to keep using Pro features.')
        : _l('الأيام المتبقية في الفترة التجريبية: $days. إذا كان لديك مفتاح تفعيل فأدخله لمواصلة استخدام ميزات Pro.', 'Days left in your trial: $days. If you have an activation key, enter it to keep using Pro features.'),
    -103 => _l('مستنداتك وفواتيرك السابقة محفوظة ومتاحة. إذا كان لديك مفتاح تفعيل فأدخله لمواصلة استخدام ميزات Pro.', 'Your earlier invoices and documents are safe and available. If you have an activation key, enter it to keep using Pro features.'),
    -104 => date == null
        ? _l('ورقتك مفعّلة على هذا الجهاز، وجميع ميزات Pro متاحة.', 'Waraqatak is activated on this device and all Pro features are available.')
        : _l('ورقتك مفعّلة على هذا الجهاز حتى $date.', 'Waraqatak is activated on this device until $date.'),
    -105 => days == null
        ? _l('يقترب موعد انتهاء التفعيل. إذا كان لديك مفتاح جديد فأدخله لمواصلة استخدام ميزات Pro.', 'Your activation is close to its end. If you have a new key, enter it to keep using Pro features.')
        : _l('الأيام المتبقية على انتهاء التفعيل: $days. إذا كان لديك مفتاح جديد فأدخله لمواصلة استخدام ميزات Pro.', 'Days left before the activation ends: $days. If you have a new key, enter it to keep using Pro features.'),
    -106 => _l('انتهى تفعيل ورقتك على هذا الجهاز. يمكنك عرض مستنداتك وطباعتها في أي وقت. لإعادة تفعيل ميزات Pro أدخل مفتاحاً جديداً.', 'The activation on this device has ended. You can still view and print your documents. Enter a new key to unlock Pro features again.'),
    -107 => _l('أُلغي ترخيص هذا الجهاز، أو نُقل المفتاح إلى جهاز آخر. افتح شاشة التفعيل للتحقق، وللمساعدة تواصل مع الدعم من صفحة «عن ورقتك».', 'The licence of this device was cancelled, or the key was moved to another device. Open the activation screen to check, and contact support from the About page for help.'),
    -108 => _l('تعذّر الاتصال بخدمة التفعيل مؤقتاً. التطبيق يعمل بشكل طبيعي.', 'The activation service could not be reached for now. The app keeps working normally.'),
    _ => '',
  };
}
