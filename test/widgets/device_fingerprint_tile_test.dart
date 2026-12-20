import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:warqatek/widgets/device_fingerprint_tile.dart';

void main() {
  testWidgets('tapping copies the fingerprint and says so', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final fp = 'ab' * 32;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DeviceFingerprintTile(reader: () async => fp))));
    await tester.tap(find.byType(ListTile));
    await tester.pump();
    expect(copied, fp);
    expect(find.byType(SnackBar), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));   // let the snackbar timers finish
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an unreadable device id copies nothing', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = 'x';
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DeviceFingerprintTile(reader: () async => null))));
    await tester.tap(find.byType(ListTile));
    await tester.pump();
    expect(copied, isNull);
    expect(find.byType(SnackBar), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
  });
}
