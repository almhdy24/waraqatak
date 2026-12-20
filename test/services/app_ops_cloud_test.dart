import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:warqatek/core/constants/app_constants.dart';
import 'package:warqatek/models/app_notification.dart';
import 'package:warqatek/services/app_ops_service.dart';
import 'package:warqatek/services/cloud/cloud_clients.dart';

class FakeInbox implements InboxStore {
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
  Set<int> get ids => rows.keys.toSet();
}

/// App ops over Elmahdi Cloud, with a fake HTTP client and an in-memory
/// inbox (no network, no SQLite).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final key = 'ecp_${'a' * 64}';
  late FakeInbox inbox;
  late List<http.Request> requests;
  late Map<String, http.Response Function(http.Request)> routes;

  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  Map<String, dynamic> notice(int id) => {
    'id': id,
    'title': 'T$id',
    'body': 'B$id',
    'created': 1,
    'expires': DateTime.now()
            .add(const Duration(days: 3))
            .millisecondsSinceEpoch ~/
        1000,
  };

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    requests = [];
    routes = {};
    CloudClients.debugUse(
      publicKey: key,
      client: MockClient((req) async {
        requests.add(req);
        final handler = routes[req.url.pathSegments.last];
        if (handler == null) return json({'ok': false, 'code': 'x'}, 404);
        return handler(req);
      }),
    );
    inbox = FakeInbox();
    AppOpsService.instance.inboxStoreForTesting = inbox;
  });

  tearDown(CloudClients.debugReset);

  group('config', () {
    test('reads flags and server status, keeps only allowlisted keys', () async {
      routes['config'] = (_) => json({
        'ok': true,
        'revision': 3,
        'values': {
          'support_whatsapp': '249111222333',
          'enable_diagnostics': true,
          'api_base_url': 'https://evil.example',
          'bypass_licensing': true,
        },
        'status': {
          'maintenance': true,
          'maintenance_message': 'soon',
          'update_required': true,
          'min_version': '9.0.0',
        },
      });
      final ops = AppOpsService.instance;
      await ops.syncRemoteConfig(force: true);

      final req = requests.single;
      expect(req.method, 'GET');
      expect(req.url.host, 'api.almhdy24.com');
      expect(
        req.url.path,
        '/api/v1/projects/waraqatak/envs/prod/apps/waraqatak/config',
      );
      expect(req.url.queryParameters['version'], AppConstants.appVersion);
      expect(req.headers['X-Project-Key'], key);

      expect(ops.getString('support_whatsapp'), '249111222333');
      expect(ops.getBool('enable_diagnostics'), isTrue);
      expect(ops.getBool('maintenance'), isTrue);
      expect(ops.getString('api_base_url'), isNull);
      expect(ops.getBool('bypass_licensing'), isFalse);
      expect(ops.isVersionSupported(), isFalse);
    });

    test('a failed fetch keeps the cached answer', () async {
      routes['config'] = (_) => json({
        'ok': true,
        'revision': 1,
        'values': {'support_whatsapp': '111'},
        'status': {
          'maintenance': false,
          'maintenance_message': '',
          'update_required': false,
          'min_version': '',
        },
      });
      final ops = AppOpsService.instance;
      await ops.syncRemoteConfig(force: true);
      expect(ops.isVersionSupported(), isTrue);

      routes['config'] = (_) => json({'ok': false, 'code': 'unavailable'}, 503);
      await ops.syncRemoteConfig(force: true);
      expect(ops.getString('support_whatsapp'), '111');
    });

    test('does nothing without a public key', () async {
      CloudClients.debugUse(publicKey: 'ecp_SET_AT_BUILD_TIME');
      await AppOpsService.instance.syncRemoteConfig(force: true);
      expect(requests, isEmpty);
    });
  });

  group('notices', () {
    test('a complete sync never removes local rows (licence alerts, feedback replies)', () async {
      SharedPreferences.setMockInitialValues({'ops_cloud_notices_migrated': true});
      for (final id in [-105, AppNotification.feedbackReplyBase - 7]) {
        await inbox.upsert(
          AppNotification(
            serverId: id,
            title: 'local',
            body: 'kept',
            publishedAt: DateTime.now(),
            syncedAt: DateTime.now(),
          ),
        );
      }
      routes['notices'] = (_) => json({'ok': true, 'notifications': [notice(1)]});
      await AppOpsService.instance.syncInbox(force: true);
      expect(inbox.ids, {1, -105, AppNotification.feedbackReplyBase - 7});
    });

    test('first sync clears legacy rows once, stores notices, drops withdrawn ones',
        () async {
      // A row cached from the retired server, id 1 would collide with a new id.
      await inbox.upsert(
        AppNotification(
          serverId: 1,
          title: 'legacy',
          body: 'old server',
          publishedAt: DateTime.now(),
          syncedAt: DateTime.now(),
        ),
      );

      routes['notices'] = (req) {
        expect(req.url.queryParameters['after'], '0');
        return json({
          'ok': true,
          'notifications': [notice(1), notice(2)],
        });
      };
      final ops = AppOpsService.instance;
      await ops.syncInbox(force: true);

      var cached = await inbox.cached();
      expect(inbox.ids, {1, 2});
      expect(cached.firstWhere((n) => n.serverId == 1).title, 'T1');
      expect(cached.every((n) => n.isDismissible), isTrue);
      expect(ops.unreadCount.value, 2);

      // Notice 2 is withdrawn on the server; 3 is new. Notice 1 keeps its row.
      routes['notices'] = (_) => json({
        'ok': true,
        'notifications': [notice(1), notice(3)],
      });
      await ops.syncInbox(force: true);
      expect(inbox.ids, {1, 3});
    });

    test('a notice the user deleted stays deleted', () async {
      routes['notices'] = (_) => json({
        'ok': true,
        'notifications': [notice(7)],
      });
      final ops = AppOpsService.instance;
      await ops.syncInbox(force: true);
      await ops.addTombstone(7);
      inbox.rows.remove(7);
      await ops.syncInbox(force: true);
      expect(inbox.ids, isNot(contains(7)));
    });

    test('pages through 30-notice answers', () async {
      final seenAfter = <String>[];
      routes['notices'] = (req) {
        final after = req.url.queryParameters['after']!;
        seenAfter.add(after);
        final start = int.parse(after);
        final count = start == 0 ? 30 : 5;
        return json({
          'ok': true,
          'notifications': [for (var i = 1; i <= count; i++) notice(start + i)],
        });
      };
      await AppOpsService.instance.syncInbox(force: true);
      expect(seenAfter, ['0', '30']);
      expect(inbox.rows.length, 35);
    });

    test('an error answer keeps the local inbox', () async {
      routes['notices'] = (_) => json({
        'ok': true,
        'notifications': [notice(1)],
      });
      await AppOpsService.instance.syncInbox(force: true);
      routes['notices'] = (_) => json({'ok': false, 'code': 'unavailable'}, 503);
      await AppOpsService.instance.syncInbox(force: true);
      expect(inbox.ids, {1});
    });
  });
}
