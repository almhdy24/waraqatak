import '../../database/database_helper.dart';
import '../../models/currency.dart';

/// UX-1 X-06: the net effect a document currently has on the books, per
/// account, read from the persisted journal (READ-ONLY: no writes, no
/// posting logic). Entries are matched with the same ownership rules as
/// `JournalWriter.reverseDocument` (document-keyed entries + its upfront
/// settlement + legacy standalone payments), and reversals of those entries
/// are included, so a cancelled document nets to nothing.
class DocumentJournalEffect {
  /// Account code -> net debit (positive) or credit (negative), minor units.
  final Map<String, int> netMinor;
  final int decimalDigits;

  const DocumentJournalEffect(this.netMinor, this.decimalDigits);

  bool get isEmpty => netMinor.values.every((v) => v == 0);

  /// Debit lines, largest first.
  List<MapEntry<String, int>> get debits =>
      netMinor.entries.where((e) => e.value > 0).toList()
        ..sort((a, b) => b.value.compareTo(a.value));

  /// Credit lines (as positive amounts), largest first.
  List<MapEntry<String, int>> get credits =>
      netMinor.entries
          .where((e) => e.value < 0)
          .map((e) => MapEntry(e.key, -e.value))
          .toList()
        ..sort((a, b) => b.value.compareTo(a.value));

  static Future<DocumentJournalEffect> load(int documentId) async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.rawQuery(
      """
      WITH own AS (
        SELECT e.id FROM journal_entries e
        WHERE e.reverses_entry_id IS NULL
          AND (
            (e.source_id = ?
              AND e.source_type IN ('invoice', 'purchase', 'receipt', 'voucher',
                                    'cogs', 'repair', 'sales_return',
                                    'purchase_return', 'return_cogs'))
            OR (e.source_id = ?
              AND e.source_type = 'payment'
              AND (e.settlement_kind = 'upfront'
                   OR (e.settlement_kind IS NULL
                       AND (e.origin = 'legacy_backfill'
                            OR e.memo LIKE 'Settlement for %'))))
            OR (e.source_type = 'payment'
              AND (e.settlement_kind = 'standalone'
                   OR (e.settlement_kind IS NULL
                       AND e.memo LIKE 'Payment on %'))
              AND e.source_id IN (
                SELECT id FROM document_payments WHERE document_id = ?))
          )
      )
      SELECT l.account_code AS code,
             SUM(l.debit_minor) - SUM(l.credit_minor) AS net
      FROM journal_lines l
      JOIN journal_entries e ON e.id = l.entry_id
      WHERE e.id IN (SELECT id FROM own)
         OR e.reverses_entry_id IN (SELECT id FROM own)
      GROUP BY l.account_code
      """,
      [documentId, documentId, documentId],
    );
    final biz = await db.query('businesses', limit: 1);
    final code = biz.isEmpty ? 'SDG' : biz.first['currency_code'] as String?;
    return DocumentJournalEffect({
      for (final r in rows)
        if (((r['net'] as num?) ?? 0) != 0)
          r['code'] as String: (r['net'] as num).toInt(),
    }, Currency.decimalDigitsForCode(code ?? 'SDG'));
  }
}
