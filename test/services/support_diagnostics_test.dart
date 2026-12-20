import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:warqatek/core/constants/app_constants.dart';
import 'package:warqatek/utils/support_diagnostics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      'wq_device_id': 'mock_test_device_machine_id',
    });
  });

  test('SupportDiagnostics masks secrets properly and formats diagnostic text',
      () async {
    expect(SupportDiagnostics.maskKey(null), equals('none'));
    expect(SupportDiagnostics.maskKey(''), equals('none'));
    expect(SupportDiagnostics.maskKey('ABCD'), equals('****'));
    expect(SupportDiagnostics.maskKey('ABCD-EFGH-JKMN'), equals('AB****MN'));

    final summary = await SupportDiagnostics.generateSummary(
      referenceId: 'invalid_invite',
      rawKey: 'ABCD-EFGH-JKMN',
    );

    expect(summary, contains('App ID: ${AppConstants.appId}'));
    expect(summary, contains('Reference ID: invalid_invite'));
    expect(summary, contains('Key: AB****MN'));
    expect(summary, isNot(contains('EFGH')));
  });
}
