import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:warqatek/models/app_notification.dart';
import 'package:warqatek/services/app_ops_service.dart';
import 'package:warqatek/services/cloud/cloud_clients.dart';
import 'package:warqatek/services/cloud/feedback_replies.dart';
import 'package:warqatek/services/license_notification_service.dart';

class _Inbox implements InboxStore {
  final Map<int, AppNotification> rows = {};
  @override
  Future<List<AppNotification>> cached() async => rows.values.toList();
  @override
  Future<void> upsert(AppNotification n) async => rows[n.serverId] = n;
  @override
  Future<void> delete(int serverId) async => rows.remove(serverId);
  @override
  Future<void> clearAll() async => rows.clear();
  @override
  Future<int> unreadCount() async => rows.values.where((n) => !n.isRead).length;
}

/// Support replies to the user's own feedback. No SQLite, no native plugins:
/// a fake HTTP client, mock SharedPreferences and an in-memory inbox.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final installation = 'a' * 64;
  final key = 'ecp_${'c' * 64}';
  final ticketA = '0123abcd${'0' * 24}';
  final ticketB = 'ffff0000${'1' * 24}';
  late List<http.Request> requests;
  late http.Response Function(http.Request) handler;

  http.Response json(int status, Object body) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

  Map<String, Object?> ticket(String id, String message, List<Map<String, Object?>> replies) => {
    'id': id,
    'kind': 'other',
    'status': 'open',
    'created': 1700000000,
    'updated': 1700000100,
    'message': message,
    'replies': replies,
    'attachments': <Object?>[],
  };

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    requests = [];
    handler = (_) => json(200, {'ok': true, 'tickets': <Object?>[], 'next': null});
    CloudClients.debugUse(
      publicKey: key,
      client: MockClient((r) async {
        requests.add(r);
        return handler(r);
      }),
    );
  });
  tearDown(CloudClients.debugReset);

  group('ids', () {
    test('reply ids are negative, stable, distinct and clear of every other id family', () {
      final a1 = FeedbackReplies.replyId(ticketA, 1);
      expect(a1, FeedbackReplies.replyId(ticketA, 1));
      expect(a1, isNot(FeedbackReplies.replyId(ticketA, 2)));
      expect(a1, isNot(FeedbackReplies.replyId(ticketB, 1)));
      for (final id in [a1, FeedbackReplies.replyId(ticketB, 255), FeedbackReplies.replyId(ticketB, 9999)]) {
        expect(AppNotification.isFeedbackReplyId(id), isTrue);
        expect(id < 0, isTrue);
      }
      for (final other in [1, 42, 999999, LicenseNotificationService.idTrialActive, LicenseNotificationService.idServerNotice]) {
        expect(AppNotification.isFeedbackReplyId(other), isFalse, reason: '$other');
      }
    });
  });

  group('local ticket ids', () {
    test('remember keeps valid ids once, newest last, at most 20', () async {
      await FeedbackReplies.remember('not-a-ticket');
      expect(await FeedbackReplies.knownTickets(), isEmpty);
      await FeedbackReplies.remember(ticketA);
      await FeedbackReplies.remember(ticketA);
      expect(await FeedbackReplies.knownTickets(), [ticketA]);
      for (var i = 0; i < 25; i++) {
        await FeedbackReplies.remember(i.toRadixString(16).padLeft(32, '0'));
      }
      final known = await FeedbackReplies.knownTickets();
      expect(known.length, FeedbackReplies.maxTickets);
      expect(known.last, 24.toRadixString(16).padLeft(32, '0'));
    });
  });

  group('fetch', () {
    test('makes no request until a feedback was sent', () async {
      final r = await FeedbackReplies.fetch(installationKey: installation);
      expect(r.status, FeedbackRepliesStatus.skipped);
      expect(requests, isEmpty);
    });

    test('turns each reply into an unread inbox row with no category and no title', () async {
      await FeedbackReplies.remember(ticketA);
      handler = (_) => json(200, {
        'ok': true,
        'tickets': [
          ticket(ticketA, 'The report does not print', [
            {'n': 1, 'created': 1700000500, 'body': 'Please update to the latest version.'},
            {'n': 2, 'created': 1700000900, 'body': 'Did that help?'},
          ]),
          ticket(ticketB, 'No replies here', []),
        ],
        'next': null,
      });
      final r = await FeedbackReplies.fetch(installationKey: installation, now: DateTime.utc(2026, 12, 1));
      expect(r.status, FeedbackRepliesStatus.ok);
      expect(requests.single.method, 'GET');
      expect(requests.single.url.path, endsWith('/feedback/mine'));
      expect(requests.single.headers['X-Installation-Key'], installation);
      expect(r.replies, hasLength(2));
      final first = r.replies.first;
      expect(first.isFeedbackReply, isTrue);
      expect(first.feedbackTicketId, ticketA);
      expect(first.body, 'Please update to the latest version.');
      expect(first.title, '');
      expect(first.isRead, isFalse);
      expect(first.publishedAt.toUtc().millisecondsSinceEpoch, 1700000500 * 1000);
      expect(first.isDismissible, isTrue);
      expect(first.toDbMap()['category'], AppNotification.legacyCategoryValue);
      expect(r.replies.map((n) => n.serverId).toSet(), hasLength(2));
    });

    test('keeps the original text, cut to 300 characters, only for tickets that have replies', () async {
      await FeedbackReplies.remember(ticketA);
      final long = 'س' * 450;
      handler = (_) => json(200, {
        'ok': true,
        'tickets': [
          ticket(ticketA, long, [
            {'n': 1, 'created': 1700000500, 'body': 'Reply'},
          ]),
          ticket(ticketB, 'Unanswered', []),
        ],
      });
      await FeedbackReplies.fetch(installationKey: installation);
      final shown = await FeedbackReplies.originalText(ticketA);
      expect(shown, isNotNull);
      expect(shown!.runes.length, FeedbackReplies.maxOriginalChars + 1);
      expect(shown.endsWith('…'), isTrue);
      expect(await FeedbackReplies.originalText(ticketB), isNull);
      expect(await FeedbackReplies.originalText(null), isNull);
    });

    test('404 is silent and unsupported; offline and server errors keep the cache; nothing throws', () async {
      await FeedbackReplies.remember(ticketA);
      handler = (_) => json(404, {'ok': false, 'code': 'not_found'});
      expect((await FeedbackReplies.fetch(installationKey: installation)).status, FeedbackRepliesStatus.unsupported);
      handler = (_) => json(503, {'ok': false, 'code': 'unavailable'});
      expect((await FeedbackReplies.fetch(installationKey: installation)).status, FeedbackRepliesStatus.offline);
      handler = (_) => throw const SocketException('no route');
      expect((await FeedbackReplies.fetch(installationKey: installation)).status, FeedbackRepliesStatus.offline);
      handler = (_) => throw TimeoutException('slow');
      expect((await FeedbackReplies.fetch(installationKey: installation)).status, FeedbackRepliesStatus.offline);
      handler = (_) => json(403, {'ok': false, 'code': 'denied'});
      expect((await FeedbackReplies.fetch(installationKey: installation)).status, FeedbackRepliesStatus.failed);
      handler = (_) => http.Response('not json', 200);
      expect((await FeedbackReplies.fetch(installationKey: installation)).status, FeedbackRepliesStatus.failed);
    });

    test('an app without a cloud key does nothing', () async {
      CloudClients.debugUse(publicKey: null);
      await FeedbackReplies.remember(ticketA);
      expect((await FeedbackReplies.fetch(installationKey: installation)).status, FeedbackRepliesStatus.skipped);
    });
  });

  group('inbox sync', () {
    late _Inbox inbox;
    setUp(() {
      inbox = _Inbox();
      AppOpsService.instance.inboxStoreForTesting = inbox;
    });

    Map<String, Object?> answer() => {
      'ok': true,
      'tickets': [
        ticket(ticketA, 'Question', [
          {'n': 1, 'created': 1700000500, 'body': 'Answer'},
        ]),
      ],
    };

    test('a reply is stored once, counts as unread, and is not stored twice', () async {
      await FeedbackReplies.remember(ticketA);
      handler = (_) => json(200, answer());
      final ops = AppOpsService.instance;
      await ops.syncFeedbackReplies(installationKey: installation);
      await ops.syncFeedbackReplies(installationKey: installation);
      expect(inbox.rows, hasLength(1));
      expect(ops.unreadCount.value, 1);
      final row = inbox.rows.values.single;
      expect(row.isFeedbackReply, isTrue);
      // Opening it marks it read: the unread counter drops.
      await inbox.upsert(row.copyWith(isRead: true));
      await ops.refreshUnreadCount();
      expect(ops.unreadCount.value, 0);
    });

    test('a reply the user deleted is not brought back', () async {
      await FeedbackReplies.remember(ticketA);
      handler = (_) => json(200, answer());
      await AppOpsService.instance.addTombstone(FeedbackReplies.replyId(ticketA, 1));
      await AppOpsService.instance.syncFeedbackReplies(installationKey: installation);
      expect(inbox.rows, isEmpty);
    });

    test('a failed lookup leaves the inbox and the unread count untouched', () async {
      await FeedbackReplies.remember(ticketA);
      handler = (_) => json(503, {'ok': false, 'code': 'unavailable'});
      await AppOpsService.instance.syncFeedbackReplies(installationKey: installation);
      expect(inbox.rows, isEmpty);
    });
  });
}
