import '../database/database_helper.dart';

/// S4-13: getting-started checklist computed from the data (no state of
/// its own): each step is done when the data shows it.
class OnboardingService {
  OnboardingService._();

  static const steps = [
    'business',
    'product',
    'contact',
    'invoice',
    'payment_methods',
    'backup',
  ];

  static Future<Map<String, bool>> status() async {
    final helper = DatabaseHelper.instance;
    final db = await helper.database;
    Future<bool> any(String sql) async => (await db.rawQuery(sql)).isNotEmpty;
    return {
      'business': await any('SELECT 1 FROM businesses LIMIT 1'),
      'product': await any('SELECT 1 FROM products LIMIT 1'),
      'contact': await any('SELECT 1 FROM contacts LIMIT 1'),
      'invoice': await any(
        "SELECT 1 FROM documents WHERE type = 'invoice' "
        "AND status != 'draft' LIMIT 1",
      ),
      'payment_methods': await any(
        "SELECT 1 FROM payment_methods WHERE is_enabled = 1 AND key != 'cash' "
        'LIMIT 1',
      ),
      'backup': await any(
        "SELECT 1 FROM app_settings WHERE key LIKE 'last_backup%' "
        "AND value IS NOT NULL AND value != '' LIMIT 1",
      ),
    };
  }
}
