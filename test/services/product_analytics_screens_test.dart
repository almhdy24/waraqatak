import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:warqatek/services/analytics/v2/pa_contract.dart';
import 'package:warqatek/services/analytics/v2/pa_queue.dart';
import 'package:warqatek/services/analytics/v2/pa_screens.dart';
import 'package:warqatek/services/analytics/v2/product_analytics.dart';

class _ListScreen extends StatelessWidget {
  const _ListScreen();
  @override
  Widget build(BuildContext context) => const Text('list');
}

class _FormScreen extends StatelessWidget {
  const _FormScreen();
  @override
  Widget build(BuildContext context) => const Text('form');
}

class _Unnamed extends StatelessWidget {
  const _Unnamed();
  @override
  Widget build(BuildContext context) => const Text('x');
}

void main() {
  final pa = ProductAnalytics.instance;
  late PaUploader up;
  late NavigatorState nav;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PaScreens.registry[_ListScreen] = const PaScreen(
      'test_list',
      wire: 'customers',
    );
    PaScreens.registry[_FormScreen] = PaScreen(
      'test_form',
      wire: 'customer_editor',
      flow: (_) => 'create_customer',
    );
    up = PaUploader(
      store: PaMemoryStore(),
      endpoint: Uri.parse('https://example.invalid/e'),
      projectKey: 'ak_test_key_1234567890',
      clientFactory: () => MockClient((_) async => http.Response('', 503)),
    );
    pa.configureForTesting(
      uploader: () => up,
      meta: {
        'app_version': '1.5.0',
        'build': '33',
        'locale': 'ar',
        'device_class': 'phone',
        'os': 'android',
        'os_version': '14',
      },
      referrer: () => null,
    );
  });

  tearDown(() async {
    PaScreens.registry.remove(_ListScreen);
    PaScreens.registry.remove(_FormScreen);
    await pa.resetForTesting();
  });

  Future<void> pumpApp(WidgetTester tester) async {
    await tester.runAsync(pa.enable);
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [PaNavigatorObserver()],
        home: Builder(
          builder: (ctx) {
            nav = Navigator.of(ctx);
            return const _ListScreen();
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> push(WidgetTester tester, Widget w) async {
    nav.push(MaterialPageRoute<void>(builder: (_) => w));
    await tester.pumpAndSettle();
  }

  Future<void> pop(WidgetTester tester) async {
    nav.pop();
    await tester.pumpAndSettle();
  }

  List<Map<String, Object?>> events(String name) =>
      up.pending.where((e) => e['event'] == name).toList();

  Map props(Map<String, Object?> e) => e['properties'] as Map;

  testWidgets('screen views carry previous screen and dwell on exit', (
    tester,
  ) async {
    await pumpApp(tester);
    expect(pa.currentScreenId, 'test_list');
    await push(tester, const _FormScreen());
    expect(pa.currentScreenId, 'test_form');
    final views = events('screen_view');
    expect(views, hasLength(1));
    expect(props(views.single), {
      'screen': 'customers',
      'previous_screen': null,
      'dwell_bucket': 'lt_2s',
      'quick_bounce': true,
    });
    await pop(tester);
    final last = events('screen_view').last;
    expect(props(last)['screen'], 'customer_editor');
    expect(props(last)['previous_screen'], 'customers');
    for (final e in up.pending) {
      expect(PaContract.isValidEvent(e), isTrue, reason: '${e['event']}');
    }
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('create form: started, then abandoned on back at its step', (
    tester,
  ) async {
    await pumpApp(tester);
    await push(tester, const _FormScreen());
    expect(props(events('flow_started').single), {
      'flow': 'create_customer',
      'step': 'start',
      'screen': 'customer_editor',
    });
    pa.validationError('name');
    await pop(tester);
    expect(props(events('flow_abandoned').single)['step'], 'save');
    expect(events('flow_completed'), isEmpty);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('create form: completed by the save call site', (tester) async {
    await pumpApp(tester);
    await push(tester, const _FormScreen());
    PaLegacyBridge.forward('contact_saved', {
      'kind': 'customer',
      'is_new': true,
    });
    await pop(tester);
    expect(props(events('flow_completed').single)['step'], 'done');
    expect(events('flow_abandoned'), isEmpty);
    expect(events('first_customer_created'), hasLength(1));
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('unregistered pages end the dwell but are not reported', (
    tester,
  ) async {
    await pumpApp(tester);
    await push(tester, const _Unnamed());
    expect(pa.currentScreenId, isNull);
    expect(events('screen_view'), hasLength(1));
    await pop(tester);
    expect(events('screen_view'), hasLength(1));
    expect(pa.currentScreenId, 'test_list');
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('repeated back and forth is reported once per episode', (
    tester,
  ) async {
    await pumpApp(tester);
    await push(tester, const _FormScreen());
    await pop(tester);
    await push(tester, const _FormScreen());
    await pop(tester);
    await push(tester, const _FormScreen());
    final bf = events('back_and_forth');
    expect(bf, hasLength(1));
    expect(props(bf.single), {
      'screen': 'customer_editor',
      'previous_screen': 'customers',
    });
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('empty state and search without result, once per view', (
    tester,
  ) async {
    await pumpApp(tester);
    pa.emptyStateSeen();
    pa.emptyStateSeen();
    pa.searchChanged(true);
    pa.emptyStateSeen();
    pa.emptyStateSeen();
    expect(events('empty_state_seen'), hasLength(1));
    expect(events('search_no_result'), hasLength(1));
    expect(events('feature_used').map((e) => props(e)['name']), ['search']);
    expect(jsonEncode(up.pending), isNot(contains('list')));
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('background beyond the grace period starts a new session', (
    tester,
  ) async {
    var now = DateTime.now();
    pa.configureForTesting(
      uploader: () => up,
      meta: {
        'app_version': '1.5.0',
        'build': '33',
        'locale': 'ar',
        'device_class': 'phone',
        'os': 'android',
        'os_version': '14',
      },
      referrer: () => null,
      now: () => now,
    );
    await pumpApp(tester);
    final sid = pa.sessionId;
    pa.didChangeAppLifecycleState(AppLifecycleState.paused);
    now = now.add(const Duration(minutes: 1));
    pa.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(pa.sessionId, sid, reason: 'short switch keeps the session');
    pa.didChangeAppLifecycleState(AppLifecycleState.paused);
    now = now.add(const Duration(minutes: 10));
    pa.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(pa.sessionId, isNot(sid));
    final end = events('session_end').single;
    expect(end['session_id'], sid);
    expect(events('session_start'), hasLength(2));
    // The view open at the time is closed into the old session.
    final view = events('screen_view').single;
    expect(view['session_id'], sid);
    expect(pa.currentScreenId, 'test_list');
    await tester.pump(const Duration(seconds: 3));
  });
}
