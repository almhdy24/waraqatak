import '../localization/app_localizations.dart';
import '../localization/cloud_strings.dart';
import '../localization/license_strings.dart';
import '../models/app_notification.dart';

/// What the notifications screen shows for one stored item.
class InboxText {
  final String title;
  final String body;
  const InboxText(this.title, this.body);
}

/// Words every inbox item in the app language.
///
/// - Messages published from the console (positive ids) are shown exactly as
///   written, in any language.
/// - Local licence and trial alerts (ids -101 to -108) are worded here from the
///   id and its parameter, whatever text an older build stored (an English phone
///   language used to store English).
/// - Support replies get their fixed title.
/// - Any other local item that is not Arabic and is not a known alert is hidden
///   ([present] returns null).
abstract final class InboxPresenter {
  static final RegExp _arabic = RegExp(
    r'[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]',
  );
  static final RegExp _isoDate = RegExp(r'\b(\d{4})-(\d{2})-(\d{2})\b');
  static final RegExp _days = RegExp(r':\s*(\d{1,4})\b');

  /// Titles older builds stored in English, by alert id.
  static const Map<String, int> _englishTitles = {
    'free trial started': -101,
    'free trial ending soon': -102,
    'free trial expired': -103,
    'activated successfully': -104,
    'activation ending soon': -105,
    'activation expired': -106,
    'activation revoked on this device': -107,
    'could not verify activation now': -108,
  };

  static InboxText? present(AppNotification n, AppLocalizations l10n) {
    if (n.isFeedbackReply) {
      return InboxText(l10n.feedbackReplyTitle, n.body);
    }
    if (n.serverId > 0) return InboxText(n.title, n.body);
    var id = n.serverId;
    if (!AppNotification.isLicenseAlertId(id)) {
      final byTitle = _englishTitles[n.title.trim().toLowerCase()];
      if (byTitle != null) {
        id = byTitle;
      } else if (_arabic.hasMatch('${n.title}${n.body}')) {
        return InboxText(n.title, n.body);
      } else {
        return null;
      }
    }
    final p = _params(n);
    return InboxText(
      l10n.licenseAlertTitle(id),
      l10n.licenseAlertBody(id, days: p.days, date: p.date),
    );
  }

  /// Reads the parameter written by `LicenseNotificationService`, or, for a row
  /// stored by an older build, the date or the number after the colon in its old text.
  static ({int? days, String? date}) _params(AppNotification n) {
    final t = n.targetAudience ?? '';
    if (t.startsWith(AppNotification.licenseAlertPrefix)) {
      final param = t.substring(AppNotification.licenseAlertPrefix.length);
      if (param.startsWith('days=')) {
        return (days: int.tryParse(param.substring(5)), date: null);
      }
      if (param.startsWith('exp=')) {
        return (days: null, date: formatDate(param.substring(4)));
      }
      return (days: null, date: null);
    }
    final m = _isoDate.firstMatch(n.body);
    if (m != null) return (days: null, date: '${m[1]}/${m[2]}/${m[3]}');
    final d = _days.firstMatch(n.body);
    return (days: d == null ? null : int.tryParse(d[1]!), date: null);
  }

  /// `2027-04-03` to `2027/04/03` (Western digits). Null when it is not a date.
  static String? formatDate(String iso) {
    final m = _isoDate.firstMatch(iso);
    return m == null ? null : '${m[1]}/${m[2]}/${m[3]}';
  }
}
