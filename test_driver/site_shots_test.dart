// Host side of the website screenshots. Runs on the CI machine, talks to the
// app (test_driver/site_shots.dart) on the emulator over flutter_driver, and
// uses adb to set the device clock per demo day and to capture the screen.
// Needs `adb root` (google_apis emulator image) for the clock.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_driver/flutter_driver.dart';

const outDir = 'build/site_shots';
String two(int n) => n.toString().padLeft(2, '0');

Future<void> main() async {
  final adb = Platform.environment['ADB'] ?? 'adb';
  Directory(outDir).createSync(recursive: true);
  final log = StringBuffer();
  void note(String s) {
    stdout.writeln(s);
    log.writeln(s);
  }

  void saveLog() => File('$outDir/run-log.txt').writeAsStringSync(log.toString());

  Future<void> sh(List<String> args) async {
    final r = await Process.run(adb, args);
    if (r.exitCode != 0) {
      throw StateError('adb ${args.join(' ')} failed: ${r.stderr}');
    }
  }

  // toybox date: MMDDhhmm[[CC]YY][.ss]
  Future<void> clock(DateTime t) => sh([
        'shell', 'date',
        '${two(t.month)}${two(t.day)}${two(t.hour)}${two(t.minute)}${t.year}.00',
      ]);

  final shopText = File('tool/site_screenshots/shop.json').readAsStringSync();
  final expText = File('tool/site_screenshots/expected.json').readAsStringSync();
  final shop = jsonDecode(shopText) as Map<String, dynamic>;
  final anchor = DateTime.parse('${(shop['clock'] as Map)['anchor']}T00:00:00');
  DateTime day(int d, int hour) => DateTime(anchor.year, anchor.month, anchor.day + d, hour);

  final driver = await FlutterDriver.connect(printCommunication: false);
  Future<String> req(String m) async {
    final r = await driver.requestData(m, timeout: const Duration(minutes: 10));
    final label = m.length > 40 ? '${m.substring(0, 40)}…' : m;
    note('$label -> ${r.split('\n').first}');
    if (r.startsWith('error')) {
      note(r);
      saveLog();
      throw StateError('app reported an error for "$label"');
    }
    return r;
  }

  var ok = false;
  try {
    // 1. Seed, one day at a time, with the device clock on that day.
    await clock(day(-60, 9));
    await req('load:$shopText');
    await req('expected:$expText');
    await req('init');
    final days = <int>{
      for (final e in (shop['events'] as List).cast<Map<String, dynamic>>()) e['day'] as int,
    }.toList()
      ..sort();
    for (final d in days) {
      await clock(day(d, 21));
      await req('day:$d');
    }
    await clock(day(0, 10));

    // 2. Compare the app's own totals with the independently computed ones.
    final verify = jsonDecode(await req('verify')) as Map<String, dynamic>;
    File('$outDir/verify.json')
        .writeAsStringSync(const JsonEncoder.withIndent(' ').convert(verify));
    final mismatches = (verify['mismatches'] as List).cast<String>();
    if (mismatches.isNotEmpty) {
      note('STOP: the app totals disagree with the demo data:');
      mismatches.forEach(note);
      saveLog();
      exitCode = 3;
      return;
    }
    await req('staff');
    final db = jsonDecode(await req('dbfile')) as Map<String, dynamic>;
    File('$outDir/${db['name']}').writeAsBytesSync(base64Decode(db['base64'] as String));
    note('saved database ${db['name']}');

    // 3. Clean status bar (Android demo mode), then the screens.
    await sh(['shell', 'settings', 'put', 'global', 'sysui_demo_allowed', '1']);
    Future<void> demo(String cmd, [Map<String, String> extra = const {}]) => sh([
          'shell', 'am', 'broadcast', '-a', 'com.android.systemui.demo',
          '-e', 'command', cmd,
          for (final e in extra.entries) ...['-e', e.key, e.value],
        ]);
    await demo('enter');
    await demo('clock', {'hhmm': '1000'});
    await demo('battery', {'level': '86', 'plugged': 'false'});
    await demo('network', {'mobile': 'show', 'level': '3', 'datatype': 'none'});
    await demo('network', {'wifi': 'hide'});
    await demo('notifications', {'visible': 'false'});

    Future<void> cap(String name) async {
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final r = await Process.run(adb, ['exec-out', 'screencap', '-p'], stdoutEncoding: null);
      final bytes = r.stdout as List<int>;
      if (r.exitCode != 0 || bytes.length < 1000) throw StateError('screencap $name failed');
      File('$outDir/$name.png').writeAsBytesSync(bytes);
      note('captured $name (${bytes.length} bytes)');
    }

    Future<void> tapText(String text) async {
      try {
        // The app keeps animating (cursor, progress), so do not wait for idle frames.
        await driver.runUnsynchronized(() => driver.tap(find.text(text), timeout: const Duration(seconds: 15)));
        await Future<void>.delayed(const Duration(milliseconds: 400));
      } catch (e) {
        note('could not tap "$text": ${e.toString().split('\n').first}');
      }
    }

    Future<void> screen(String name, [String? file]) async {
      await req('show:$name');
      await cap(file ?? name);
    }

    String productName(String sku) => ((shop['products'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((p) => p['sku'] == sku))['name'] as String;

    Future<void> typeInFirstField(String text) async {
      try {
        await driver.runUnsynchronized(() async {
          await driver.tap(find.byType('TextField'), timeout: const Duration(seconds: 15));
          await driver.enterText(text, timeout: const Duration(seconds: 15));
        });
        await Future<void>.delayed(const Duration(milliseconds: 1200));
      } catch (e) {
        note('could not type "$text": ${e.toString().split('\n').first}');
      }
    }

    await screen('home');
    await screen('quick_sale');
    for (final sku in ['pwb10', 'pwb10', 'bat', 'soft']) {
      await tapText(productName(sku));
    }
    await cap('quick_sale_items');
    await tapText('السلة');
    await cap('quick_sale_cart');
    await screen('invoice_new');
    await screen('invoice');
    await screen('invoice_print');
    await screen('customer');
    await screen('stock');
    await typeInFirstField('راوتر');
    await cap('stock_router');
    await screen('rates');
    await screen('sales_report');
    await screen('income');
    await screen('staff');
    await screen('roles');
    ok = true;
  } finally {
    saveLog();
    await driver.close();
    if (!ok && exitCode == 0) exitCode = 1;
  }
}
