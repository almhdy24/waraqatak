import 'package:flutter_test/flutter_test.dart';
import 'package:warqatek/models/app_notification.dart';

// Messages have no category. A server that still sends one must not break the app.
void main() {
  Map<String, dynamic> message({Map<String, dynamic> extra = const {}}) => {
    'id': 7,
    'title': 'Title',
    'body': 'Body',
    'published_at': '2026-12-01T10:00:00.000Z',
    ...extra,
  };

  test('a message with an extra category field parses and the field is ignored', () {
    for (final category in ['announcement', 'critical', 'update', 'tips', 'unknown', 5, null]) {
      final n = AppNotification.fromJson(message(extra: {'category': category, 'kind': 'x'}));
      expect(n.serverId, 7);
      expect(n.title, 'Title');
      expect(n.body, 'Body');
      // "critical" no longer locks a message.
      expect(n.isDismissible, isTrue);
    }
  });

  test('a message without a category parses', () {
    final n = AppNotification.fromJson(message());
    expect(n.serverId, 7);
    expect(n.title, 'Title');
    expect(n.isDismissible, isTrue);
    expect(n.publishedAt.toUtc().year, 2026);
  });

  test('the database map keeps only the legacy placeholder and round-trips', () {
    final n = AppNotification.fromJson(message(extra: {'category': 'critical'}));
    final map = n.toDbMap();
    expect(map['category'], AppNotification.legacyCategoryValue);
    expect(map['title'], 'Title');
    final back = AppNotification.fromDb({...map, 'id': 1, 'synced_at': '2026-12-01T10:00:00.000Z'});
    expect(back.serverId, 7);
    expect(back.body, 'Body');
    // A row written by an older version with a real category reads the same.
    final old = AppNotification.fromDb({...map, 'category': 'critical', 'id': 1});
    expect(old.isDismissible, isTrue);
  });
}
