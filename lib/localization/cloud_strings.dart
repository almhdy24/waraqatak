import 'app_localizations.dart';

/// Strings for the Elmahdi Cloud features (feedback). Kept in their own file;
/// Arabic first, English second, like the rest of the app.
extension CloudStrings on AppLocalizations {
  String _c(String ar, String en) => langCode == 'ar' ? ar : en;

  String get feedbackTitle => _c('أرسل ملاحظة', 'Send feedback');
  String get feedbackSubtitle => _c('بلاغ عن مشكلة أو اقتراح أو سؤال', 'Report a problem, share an idea or ask a question');
  String get feedbackKindBug => _c('مشكلة', 'Problem');
  String get feedbackKindIdea => _c('اقتراح', 'Idea');
  String get feedbackKindQuestion => _c('سؤال', 'Question');
  String get feedbackKindOther => _c('أخرى', 'Other');
  String get feedbackMessageLabel => _c('اكتب ملاحظتك', 'Your message');
  String get feedbackMessageHint => _c('صف ما حدث أو ما تقترحه. لا تكتب كلمات مرور أو بيانات عملاء.', 'Describe what happened or what you suggest. Do not include passwords or customer data.');
  String get feedbackContactLabel => _c('بريدك (اختياري، للرد عليك)', 'Your email (optional, so we can reply)');
  String get feedbackPrivacyNote => _c('نرسل نص الرسالة وإصدار التطبيق ولغته فقط.', 'We send only your message, the app version and its language.');
  String get feedbackRepliesHint => _c('ستصلك ردودنا داخل التطبيق، في شاشة «الإعلانات والتنبيهات». لا حاجة لكتابة بريدك.', 'Our replies appear inside the app, in the Announcements and notifications screen. You do not need to leave an email.');
  String get feedbackReplyTitle => _c('رد على ملاحظتك', 'Reply to your feedback');
  String get feedbackYourMessage => _c('ملاحظتك', 'Your message');
  String get feedbackSend => _c('إرسال', 'Send');
  String get feedbackSending => _c('جارٍ الإرسال…', 'Sending…');
  String get feedbackSent => _c('وصلت ملاحظتك. شكراً لك.', 'Your message was received. Thank you.');
  String get feedbackDuplicate => _c('وصلتنا هذه الملاحظة من قبل.', 'We already have this message.');
  String get feedbackNotConfigured => _c('الإرسال غير متاح في هذه النسخة.', 'Sending is not available in this build.');
  String get feedbackOffline => _c('لا يوجد اتصال. حاول مرة أخرى عند الاتصال بالإنترنت.', 'No connection. Try again when you are online.');
  String get feedbackTooMany => _c('أرسلت عدة ملاحظات اليوم. حاول لاحقاً.', 'You sent several messages today. Try again later.');
  String get feedbackRejected => _c('تعذر قبول الرسالة. راجع النص وأعد المحاولة.', 'The message was not accepted. Check the text and try again.');
  String get feedbackUnavailable => _c('الخدمة غير متاحة الآن. حاول بعد قليل.', 'The service is unavailable. Try again shortly.');
  String get feedbackEmptyMessage => _c('اكتب رسالتك أولاً.', 'Write your message first.');
  String get feedbackBadEmail => _c('البريد غير صحيح.', 'The email address is not valid.');

  String get fingerprintCopy => _c('انسخ بصمة جهازي', 'Copy my device fingerprint');
  String get fingerprintHelp => _c('أرسل هذه البصمة لمن يصدر ترخيصك إذا طلبها لربط الترخيص بهذا الجهاز. لا تكشف بيانات الجهاز نفسها.', 'Send this fingerprint to whoever issues your licence if they ask for it, to tie the licence to this device. It does not reveal the device data itself.');
  String get fingerprintCopied => _c('تم نسخ البصمة.', 'Fingerprint copied.');
  String get fingerprintUnavailable => _c('تعذر قراءة بصمة هذا الجهاز.', 'This device fingerprint could not be read.');
}
