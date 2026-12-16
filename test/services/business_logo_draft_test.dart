import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/services/business_logo_draft.dart';

void main() {
  late Directory dir;
  late File original;
  late BusinessLogoDraft draft;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('logo_test');
    original = await File('${dir.path}/logo_123.png').writeAsBytes([1]);
    draft = BusinessLogoDraft();
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });

  test('replace twice then discard keeps the original file', () async {
    final first = File(await draft.replace(dir, [2]));
    final second = File(await draft.replace(dir, [3]));
    expect(await first.exists(), isFalse);
    expect(await original.readAsBytes(), [1]);
    await draft.discard();
    expect(await second.exists(), isFalse);
    expect(await original.readAsBytes(), [1]);
  });

  test('retry after failed save preserves both files until commit', () async {
    final next = File(await draft.replace(dir, [2]));
    expect(await original.readAsBytes(), [1]);
    expect(await next.readAsBytes(), [2]);
    await draft.committed(original.path, next.path, () async => dir);
    await draft.discard();
    expect(await original.exists(), isFalse);
    expect(await next.readAsBytes(), [2]);
  });

  test('explicit removal clears the serialized path only on save', () async {
    final business = Business(
      name: 'Shop',
      ownerName: 'Owner',
      phone: '',
      address: '',
      logoPath: original.path,
    );
    expect(business.copyWith().logoPath, original.path);
    final removed = business.copyWith(clearLogoPath: true);
    expect(removed.toMap()['logo_path'], isNull);
    await draft.discard();
    expect(await original.exists(), isTrue);
    await draft.committed(original.path, removed.logoPath, () async => dir);
    expect(await original.exists(), isFalse);
  });

  test('cleanup leaves unchanged and external files alone', () async {
    await draft.committed(original.path, original.path, () async => dir);
    final other = await dir.createTemp();
    await draft.committed(original.path, null, () async => other);
    expect(await original.readAsBytes(), [1]);
  });
}
