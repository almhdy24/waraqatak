import 'dart:async';
import 'dart:developer' as developer;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import 'push_service.dart';

/// Connects Firebase Cloud Messaging to [PushService]. This is the only file that
/// imports the Firebase packages. Every step is best effort: a missing
/// google-services.json, a denied notification permission or no network leaves
/// the app working without push.
class FirebasePush {
  FirebasePush._();

  static bool _started = false;

  /// Call once after the app starts. Safe to call again; it does nothing twice.
  static Future<void> start() async {
    if (_started) return;
    _started = true;
    try {
      await Firebase.initializeApp();
      final messaging = FirebaseMessaging.instance;
      // On Android 13+ this shows the system permission prompt. A refusal is fine:
      // the token is still registered, but the system shows nothing.
      await messaging.requestPermission();
      PushService.tokenProvider = messaging.getToken;
      await PushService.register();
      messaging.onTokenRefresh.listen(
        (_) => unawaited(PushService.register()),
        onError: (Object e) => developer.log('FCM token refresh failed', error: e),
      );
    } catch (e, st) {
      developer.log('Push not started', error: e, stackTrace: st);
    }
  }
}
