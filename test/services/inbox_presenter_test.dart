import 'package:flutter_test/flutter_test.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/localization/cloud_strings.dart';
import 'package:warqatek/models/app_notification.dart';
import 'package:warqatek/services/inbox_presenter.dart';

/// Every item in the notifications list is worded in the app language. No
/// SQLite, no native plugins.
void main() {
  final ar = AppLocalizations('ar');
  final en = AppLocalizations('en');
  final now = DateTime.utc(2026, 12, 21);

  AppNotification item(int id, {String title = '', String body = '', String? param}) => AppNotification(
    serverId: id,
    title: title,
    body: body,
    targetAudience: param,
    publishedAt: now,
    syncedAt: now,
  );

  final latin = RegExp(r'[A-Za-z]{3,}');
  final arabicDigits = RegExp(r'[\u0660-\u0669\u06F0-\u06F9]');
  bool hasArabic(String s) => RegExp(r'[\u0600-\u06FF]').hasMatch(s);

  group('licence and trial alerts are worded from the id', () {
    final cases = <int, String?>{
      -101: 'alert:days=14',
      -102: 'alert:days=3',
      -103: 'alert:',
      -104: 'alert:exp=2027-04-03',
      -105: 'alert:days=5',
      -106: 'alert:',
      -107: 'alert:',
      -108: 'alert:',
    };
    cases.forEach((id, param) {
      test('$id has an Arabic title and body with Western digits', () {
        final t = InboxPresenter.present(item(id, param: param), ar)!;
        expect(hasArabic(t.title), isTrue, reason: t.title);
        expect(hasArabic(t.body), isTrue, reason: t.body);
        expect(arabicDigits.hasMatch('${t.title}${t.body}'), isFalse);
        // The only Latin word allowed in the Arabic text is the product name Pro.
        final words = latin.allMatches('${t.title} ${t.body}').map((m) => m[0]!).toSet();
        expect(words.difference({'Pro'}), isEmpty, reason: '$words');
        expect(t.title, isNot(contains('Activated')));
      });
    });

    test('activation names the end date as 2027/04/03; a perpetual one has no date', () {
      final timed = InboxPresenter.present(item(-104, param: 'alert:exp=2027-04-03'), ar)!;
      expect(timed.title, 'تم التفعيل بنجاح');
      expect(timed.body, 'ورقتك مفعّلة على هذا الجهاز حتى 2027/04/03.');
      final perpetual = InboxPresenter.present(item(-104, param: 'alert:'), ar)!;
      expect(perpetual.body, isNot(contains('/')));
    });

    test('days left are written in the text', () {
      expect(InboxPresenter.present(item(-105, param: 'alert:days=5'), ar)!.body, contains('5'));
      expect(InboxPresenter.present(item(-101, param: 'alert:days=14'), ar)!.body, contains('14'));
    });

    test('the same item in an English app is English by choice of the app language, not the phone', () {
      final t = InboxPresenter.present(item(-104, param: 'alert:exp=2027-04-03'), en)!;
      expect(t.title, 'Activated successfully');
      expect(t.body, contains('2027/04/03'));
    });

    test('revoked and expired texts do not mention buying or prices', () {
      final bad = RegExp(r'شراء|اشتر|سعر|دفع|اشتراك|buy|purchase|price|pay');
      for (final id in [-101, -102, -103, -104, -105, -106, -107, -108]) {
        for (final l in [ar, en]) {
          final t = InboxPresenter.present(item(id, param: 'alert:days=2'), l)!;
          expect(bad.hasMatch('${t.title} ${t.body}'.toLowerCase()), isFalse, reason: '$id ${l.langCode}');
        }
      }
    });
  });

  group('items an older build stored in English', () {
    test('the activation alert is shown in Arabic with its date', () {
      final old = item(-104, title: 'Activated Successfully', body: 'Waraqatak is activated on this device until 2027-04-03.');
      final t = InboxPresenter.present(old, ar)!;
      expect(t.title, 'تم التفعيل بنجاح');
      expect(t.body, contains('2027/04/03'));
      expect(t.body, isNot(contains('Waraqatak')));
    });

    test('an old expiring alert keeps its number of days', () {
      final old = item(-105, title: 'Activation Ending Soon', body: 'Days left before your activation ends: 7. Enter a new activation key to keep using Pro features.');
      expect(InboxPresenter.present(old, ar)!.body, contains('7'));
      final soon = item(-102, title: 'Free Trial Ending Soon', body: 'Days left in your free trial: 3.');
      expect(InboxPresenter.present(soon, ar)!.body, contains('3'));
    });

    test('a known English title on an unknown local id is mapped by its title', () {
      final odd = item(-500, title: 'Activation Expired', body: 'Waraqatak activation on this device has ended.');
      expect(InboxPresenter.present(odd, ar)!.title, 'انتهى التفعيل');
    });

    test('an unknown local item that is not Arabic is hidden', () {
      expect(InboxPresenter.present(item(-501, title: 'Something else', body: 'English only'), ar), isNull);
    });

    test('an unknown local item that is Arabic is shown as it is', () {
      final t = InboxPresenter.present(item(-502, title: 'عنوان', body: 'نص عربي'), ar)!;
      expect((t.title, t.body), ('عنوان', 'نص عربي'));
    });
  });

  group('messages published from the console are never changed', () {
    test('an Arabic message is shown unchanged', () {
      final t = InboxPresenter.present(item(7, title: 'صيانة الليلة', body: 'سيتوقف الخادم دقائق.'), ar)!;
      expect((t.title, t.body), ('صيانة الليلة', 'سيتوقف الخادم دقائق.'));
    });

    test('an English message is shown unchanged too', () {
      final t = InboxPresenter.present(item(8, title: 'Maintenance tonight', body: 'Short break.'), ar)!;
      expect((t.title, t.body), ('Maintenance tonight', 'Short break.'));
    });

    test('even a console message titled like an alert keeps its own text', () {
      final t = InboxPresenter.present(item(9, title: 'Activated Successfully', body: 'Hello'), ar)!;
      expect((t.title, t.body), ('Activated Successfully', 'Hello'));
    });
  });

  test('a support reply gets the fixed reply title and its own text', () {
    final reply = AppNotification(
      serverId: AppNotification.feedbackReplyBase - 5,
      title: '',
      body: 'تم حل المشكلة.',
      targetAudience: 'feedback:${'a' * 32}',
      publishedAt: now,
      syncedAt: now,
    );
    final t = InboxPresenter.present(reply, ar)!;
    expect(t.title, ar.feedbackReplyTitle);
    expect(t.body, 'تم حل المشكلة.');
  });

  test('formatDate gives Western digits and rejects non-dates', () {
    expect(InboxPresenter.formatDate('2027-04-03'), '2027/04/03');
    expect(InboxPresenter.formatDate('soon'), isNull);
  });
}
