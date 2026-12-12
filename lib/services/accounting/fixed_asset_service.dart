import 'package:sqflite/sqflite.dart';

import '../../database/database_helper.dart';
import '../../models/currency.dart';
import '../../utils/money_utils.dart';
import '../access/access_context.dart';
import '../access/access_guard.dart';
import '../access/audit_service.dart';
import '../access/permission_registry.dart';
import 'chart_of_accounts_service.dart';
import 'journal_draft.dart';
import 'journal_writer.dart' show PeriodClosedException;
import 'ledger.dart';
import 'manual_journal_service.dart';

/// S3-12: fixed-asset errors (localized via ErrorUtils).
class FixedAssetException implements Exception {
  static const String nameRequired = 'name_required';
  static const String invalidAmount = 'invalid_amount';
  static const String invalidLife = 'invalid_life';
  static const String invalidAccount = 'invalid_account';
  static const String notFound = 'not_found';
  static const String notActive = 'not_active';
  static const String hasDepreciation = 'has_depreciation';
  static const String dateBeforeDepreciation = 'date_before_depreciation';
  static const String dateBeforeAcquisition = 'date_before_acquisition';

  final String code;
  const FixedAssetException(this.code);

  @override
  String toString() => 'FixedAssetException($code)';
}

/// One row of the asset register with its depreciation to date.
class FixedAsset {
  final int id;
  final String name;
  final DateTime acquisitionDate;
  final int costMinor;
  final int salvageMinor;
  final int usefulLifeMonths;
  final String assetAccount;
  final String accumulatedAccount;
  final String expenseAccount;
  final String fundingAccount;
  final String status;
  final int accumulatedMinor;
  final int monthsDepreciated;
  final DateTime? disposalDate;
  final int? disposalProceedsMinor;
  final String? notes;

  const FixedAsset({
    required this.id,
    required this.name,
    required this.acquisitionDate,
    required this.costMinor,
    required this.salvageMinor,
    required this.usefulLifeMonths,
    required this.assetAccount,
    required this.accumulatedAccount,
    required this.expenseAccount,
    required this.fundingAccount,
    required this.status,
    required this.accumulatedMinor,
    required this.monthsDepreciated,
    this.disposalDate,
    this.disposalProceedsMinor,
    this.notes,
  });

  int get bookValueMinor => costMinor - accumulatedMinor;
  bool get isActive => status == FixedAssetService.statusActive;
  bool get isFullyDepreciated => monthsDepreciated >= usefulLifeMonths;
}

/// Result of a depreciation run.
class DepreciationRunResult {
  final int entries;
  final int totalMinor;
  const DepreciationRunResult(this.entries, this.totalMinor);
}

/// S3-12: fixed assets and straight-line depreciation.
///
/// Every posting is a manual journal entry written through
/// [ManualJournalService.writeInTxn] (`kind 'asset_*'`), so JournalWriter
/// enforces balance + period lock and the derived ledger / backfill /
/// rebuild include them exactly like other manual entries (parity zero).
///
/// - register: Dr asset account (1500) / Cr funding account (money,
///   liability or equity; not a subledger control account).
/// - depreciation: one entry per asset and month (full-month convention:
///   the acquisition month is the first month), dated at the month end,
///   Dr 6300 / Cr 1590. The monthly share is
///   floor(D*(i+1)/L) - floor(D*i/L) in minor units, so the total is exactly
///   cost - salvage. A month whose end is in a closed period is caught up
///   on the first open day (never posted into the closed period).
/// - disposal: catches up depreciation through the disposal date, then
///   Dr proceeds account / Dr 1590 accumulated / Cr 1500 cost, gain to
///   4900 other income, loss to the depreciation expense account.
/// - void (registered by mistake, no depreciation yet): reverses the
///   purchase entry at its original date.
///
/// Append-only: nothing is edited or deleted; `assets.manage` required;
/// every action audited; all writes of an action in one transaction.
class FixedAssetService {
  FixedAssetService._();

  static const String statusActive = 'active';
  static const String statusDisposed = 'disposed';
  static const String statusVoided = 'voided';

  static const String kindPurchase = 'asset_purchase';
  static const String kindDepreciation = 'asset_depreciation';
  static const String kindDisposal = 'asset_disposal';
  static const String kindVoid = 'asset_void';

  static const String assetAccountCode = '1500';
  static const String accumulatedAccountCode = '1590';
  static const String expenseAccountCode = '6300';

  static const int maxLifeMonths = 1200;

  static Future<int> _digits(DatabaseExecutor db) async {
    final b = await db.query('businesses', limit: 1);
    final code = b.isEmpty ? 'SDG' : (b.first['currency_code'] as String?);
    return Currency.decimalDigitsForCode(code ?? 'SDG');
  }

  static Future<int> decimalDigits() async =>
      _digits(await DatabaseHelper.instance.database);

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  static String periodKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';

  /// Last day of the [i]-th month counted from [start]'s month (i = 0).
  static DateTime monthEnd(DateTime start, int i) =>
      DateTime(start.year, start.month + i + 1, 0);

  /// Straight-line monthly shares in minor units (pure; sums to
  /// [costMinor] - [salvageMinor] exactly).
  static List<int> schedule(int costMinor, int salvageMinor, int lifeMonths) {
    final d = costMinor - salvageMinor;
    if (lifeMonths <= 0 || d <= 0) return const [];
    return [
      for (var i = 0; i < lifeMonths; i++)
        (d * (i + 1)) ~/ lifeMonths - (d * i) ~/ lifeMonths,
    ];
  }

  static Future<DateTime?> _lockDay(DatabaseExecutor txn) async {
    final lock = await DatabaseHelper.instance.getBooksClosedThrough(txn: txn);
    return lock == null ? null : _day(lock);
  }

  static Future<void> _assertOpen(DatabaseExecutor txn, DateTime date) async {
    final lock = await _lockDay(txn);
    if (lock != null && !_day(date).isAfter(lock)) {
      throw PeriodClosedException(date: date, lockDate: lock);
    }
  }

  static Future<ChartAccount?> _account(
    DatabaseExecutor txn,
    String code,
  ) async {
    final r = await txn.query(
      'accounts',
      where: 'code = ?',
      whereArgs: [code],
      limit: 1,
    );
    return r.isEmpty ? null : ChartAccount.fromRow(r.first);
  }

  static const Set<String> _registerAccounts = {
    assetAccountCode,
    accumulatedAccountCode,
    expenseAccountCode,
  };

  /// Funding account of a purchase: active asset/liability/equity account
  /// that is not a subledger control account, VAT input or a register
  /// account (e.g. cash, bank, a loan account, 3100/3300).
  static Future<void> _assertFunding(DatabaseExecutor txn, String code) async {
    final a = await _account(txn, code);
    if (a == null ||
        !a.isActive ||
        ManualJournalService.controlAccounts.contains(code) ||
        code == Accounts.vatInput.code ||
        _registerAccounts.contains(code) ||
        !{
          AccountType.asset,
          AccountType.liability,
          AccountType.equity,
        }.contains(a.type)) {
      throw const FixedAssetException(FixedAssetException.invalidAccount);
    }
  }

  /// Proceeds account of a disposal: an active money (asset) account.
  static Future<void> _assertProceeds(DatabaseExecutor txn, String code) async {
    final a = await _account(txn, code);
    if (a == null ||
        !a.isActive ||
        a.type != AccountType.asset ||
        ManualJournalService.controlAccounts.contains(code) ||
        code == Accounts.vatInput.code ||
        _registerAccounts.contains(code)) {
      throw const FixedAssetException(FixedAssetException.invalidAccount);
    }
  }

  static Future<void> _assertRegisterAccounts(DatabaseExecutor txn) async {
    for (final c in _registerAccounts) {
      final a = await _account(txn, c);
      if (a == null || !a.isActive) {
        throw const FixedAssetException(FixedAssetException.invalidAccount);
      }
    }
  }

  static int _minor(double v, int digits) {
    if (!MoneyUtils.isValidAmount(v) || v < 0) {
      throw const FixedAssetException(FixedAssetException.invalidAmount);
    }
    return MoneyUtils.toMinorUnits(v, digits);
  }

  /// Registers an asset and posts its purchase entry. Returns the asset id.
  static Future<int> register({
    required String name,
    required DateTime acquisitionDate,
    required double cost,
    double salvage = 0,
    required int usefulLifeMonths,
    required String fundingAccount,
    String? notes,
  }) async {
    AccessGuard.require(PermissionRegistry.assetsManage);
    final n = name.trim();
    if (n.isEmpty) {
      throw const FixedAssetException(FixedAssetException.nameRequired);
    }
    if (usefulLifeMonths < 1 || usefulLifeMonths > maxLifeMonths) {
      throw const FixedAssetException(FixedAssetException.invalidLife);
    }
    final db = await DatabaseHelper.instance.database;
    await ChartOfAccountsService.load(executor: db);
    return db.transaction((txn) async {
      final digits = await _digits(txn);
      final costMinor = _minor(cost, digits);
      final salvageMinor = _minor(salvage, digits);
      if (costMinor <= 0 || salvageMinor >= costMinor) {
        throw const FixedAssetException(FixedAssetException.invalidAmount);
      }
      final funding = fundingAccount.trim();
      await _assertRegisterAccounts(txn);
      await _assertFunding(txn, funding);
      await _assertOpen(txn, acquisitionDate);
      final day = _day(acquisitionDate);
      final id = await txn.insert('fixed_assets', {
        'name': n,
        'acquisition_date': day.toIso8601String(),
        'cost_minor': costMinor,
        'salvage_minor': salvageMinor,
        'useful_life_months': usefulLifeMonths,
        'method': 'straight_line',
        'asset_account': assetAccountCode,
        'accumulated_account': accumulatedAccountCode,
        'expense_account': expenseAccountCode,
        'funding_account': funding,
        'status': statusActive,
        'notes': notes?.trim().isEmpty ?? true ? null : notes!.trim(),
        'created_at': DateTime.now().toIso8601String(),
        'created_by': AccessContext.currentUserId,
      });
      final manualId = await ManualJournalService.writeInTxn(
        txn,
        date: day,
        memo: 'Fixed asset #$id: $n',
        kind: kindPurchase,
        lines: [
          JournalLineDraft(
            accountCode: assetAccountCode,
            debitMinor: costMinor,
          ),
          JournalLineDraft(accountCode: funding, creditMinor: costMinor),
        ],
      );
      await txn.update(
        'fixed_assets',
        {'purchase_manual_id': manualId},
        where: 'id = ?',
        whereArgs: [id],
      );
      await AuditService.instance.logEvent(
        txn,
        'fixed_asset_registered',
        entityType: 'fixed_asset',
        entityId: id,
        details:
            'name="$n" date=${periodKey(day)}-${day.day.toString().padLeft(2, '0')} '
            'cost_minor=$costMinor salvage_minor=$salvageMinor '
            'life_months=$usefulLifeMonths funding=$funding manual=$manualId',
      );
      return id;
    });
  }

  /// Posts every due monthly depreciation (month end on or before
  /// [through]) of the active assets (or only [assetId]). One transaction.
  static Future<DepreciationRunResult> depreciate({
    required DateTime through,
    int? assetId,
  }) async {
    AccessGuard.require(PermissionRegistry.assetsManage);
    final db = await DatabaseHelper.instance.database;
    await ChartOfAccountsService.load(executor: db);
    return db.transaction((txn) async {
      final rows = await txn.query(
        'fixed_assets',
        where: assetId == null ? 'status = ?' : 'status = ? AND id = ?',
        whereArgs: assetId == null ? [statusActive] : [statusActive, assetId],
        orderBy: 'id',
      );
      if (assetId != null && rows.isEmpty) {
        throw const FixedAssetException(FixedAssetException.notActive);
      }
      var entries = 0;
      var total = 0;
      for (final r in rows) {
        final (n, t) = await _catchUp(txn, r, _day(through));
        entries += n;
        total += t;
      }
      if (entries > 0) {
        await AuditService.instance.logEvent(
          txn,
          'fixed_asset_depreciation_posted',
          entityType: 'fixed_asset',
          entityId: assetId,
          details:
              'through=${_day(through).toIso8601String().substring(0, 10)} '
              'entries=$entries total_minor=$total',
        );
      }
      return DepreciationRunResult(entries, total);
    });
  }

  /// Posts the due months of one asset row through [through]. Returns
  /// (entries posted, total minor units).
  static Future<(int, int)> _catchUp(
    Transaction txn,
    Map<String, Object?> asset,
    DateTime through,
  ) async {
    final id = (asset['id'] as num).toInt();
    final start = DateTime.parse(asset['acquisition_date'] as String);
    final life = (asset['useful_life_months'] as num).toInt();
    final shares = schedule(
      (asset['cost_minor'] as num).toInt(),
      (asset['salvage_minor'] as num).toInt(),
      life,
    );
    final done =
        (await txn.rawQuery(
              'SELECT COUNT(*) c FROM fixed_asset_depreciation WHERE asset_id = ?',
              [id],
            )).first['c']
            as num;
    final lock = await _lockDay(txn);
    var entries = 0;
    var total = 0;
    for (var i = done.toInt(); i < shares.length; i++) {
      final end = monthEnd(start, i);
      if (end.isAfter(through)) break;
      var date = end;
      if (lock != null && !end.isAfter(lock)) {
        // Catch-up of a month inside a closed period: first open day.
        date = lock.add(const Duration(days: 1));
        date = DateTime(date.year, date.month, date.day);
        if (date.isAfter(through)) {
          throw PeriodClosedException(date: end, lockDate: lock);
        }
      }
      final period = periodKey(end);
      int? manualId;
      if (shares[i] > 0) {
        manualId = await ManualJournalService.writeInTxn(
          txn,
          date: date,
          memo: 'Depreciation #$id ${asset['name']} $period',
          kind: kindDepreciation,
          lines: [
            JournalLineDraft(
              accountCode: asset['expense_account'] as String,
              debitMinor: shares[i],
            ),
            JournalLineDraft(
              accountCode: asset['accumulated_account'] as String,
              creditMinor: shares[i],
            ),
          ],
        );
        entries++;
        total += shares[i];
      }
      await txn.insert('fixed_asset_depreciation', {
        'asset_id': id,
        'period': period,
        'amount_minor': shares[i],
        'entry_date': date.toIso8601String(),
        'manual_entry_id': manualId,
        'created_at': DateTime.now().toIso8601String(),
      });
    }
    return (entries, total);
  }

  static Future<Map<String, Object?>> _activeAsset(
    Transaction txn,
    int id,
  ) async {
    final rows = await txn.query(
      'fixed_assets',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw const FixedAssetException(FixedAssetException.notFound);
    }
    if (rows.first['status'] != statusActive) {
      throw const FixedAssetException(FixedAssetException.notActive);
    }
    return rows.first;
  }

  /// Disposes (sells or scraps) an asset on [date] for [proceeds] received
  /// into [proceedsAccount] (required when proceeds > 0). Depreciation is
  /// caught up through [date] first. Returns the disposal entry id.
  static Future<int> dispose(
    int assetId, {
    required DateTime date,
    double proceeds = 0,
    String? proceedsAccount,
  }) async {
    AccessGuard.require(PermissionRegistry.assetsManage);
    final db = await DatabaseHelper.instance.database;
    await ChartOfAccountsService.load(executor: db);
    return db.transaction((txn) async {
      final asset = await _activeAsset(txn, assetId);
      final digits = await _digits(txn);
      final proceedsMinor = _minor(proceeds, digits);
      final day = _day(date);
      final start = DateTime.parse(asset['acquisition_date'] as String);
      if (day.isBefore(start)) {
        throw const FixedAssetException(
          FixedAssetException.dateBeforeAcquisition,
        );
      }
      final last = (await txn.rawQuery(
        'SELECT MAX(entry_date) d FROM fixed_asset_depreciation '
        'WHERE asset_id = ?',
        [assetId],
      )).first['d'];
      if (last != null && DateTime.parse(last as String).isAfter(day)) {
        throw const FixedAssetException(
          FixedAssetException.dateBeforeDepreciation,
        );
      }
      if (proceedsMinor > 0) {
        await _assertProceeds(txn, (proceedsAccount ?? '').trim());
      }
      await _assertOpen(txn, day);
      await _catchUp(txn, asset, day);
      final accumulated =
          ((await txn.rawQuery(
                    'SELECT COALESCE(SUM(amount_minor), 0) s '
                    'FROM fixed_asset_depreciation WHERE asset_id = ?',
                    [assetId],
                  )).first['s']
                  as num)
              .toInt();
      final cost = (asset['cost_minor'] as num).toInt();
      final result = proceedsMinor + accumulated - cost; // >0 gain, <0 loss
      final lines = [
        if (proceedsMinor > 0)
          JournalLineDraft(
            accountCode: proceedsAccount!.trim(),
            debitMinor: proceedsMinor,
          ),
        if (accumulated > 0)
          JournalLineDraft(
            accountCode: asset['accumulated_account'] as String,
            debitMinor: accumulated,
          ),
        if (result < 0)
          JournalLineDraft(
            accountCode: asset['expense_account'] as String,
            debitMinor: -result,
          ),
        JournalLineDraft(
          accountCode: asset['asset_account'] as String,
          creditMinor: cost,
        ),
        if (result > 0)
          JournalLineDraft(
            accountCode: Accounts.otherIncome.code,
            creditMinor: result,
          ),
      ];
      final manualId = await ManualJournalService.writeInTxn(
        txn,
        date: day,
        memo: 'Disposal of fixed asset #$assetId ${asset['name']}',
        kind: kindDisposal,
        lines: lines,
      );
      await txn.update(
        'fixed_assets',
        {
          'status': statusDisposed,
          'disposal_date': day.toIso8601String(),
          'disposal_proceeds_minor': proceedsMinor,
          'disposal_account': proceedsMinor > 0
              ? proceedsAccount!.trim()
              : null,
          'disposal_manual_id': manualId,
        },
        where: 'id = ?',
        whereArgs: [assetId],
      );
      await AuditService.instance.logEvent(
        txn,
        'fixed_asset_disposed',
        entityType: 'fixed_asset',
        entityId: assetId,
        details:
            'date=${day.toIso8601String().substring(0, 10)} '
            'proceeds_minor=$proceedsMinor accumulated_minor=$accumulated '
            'cost_minor=$cost result_minor=$result manual=$manualId',
      );
      return manualId;
    });
  }

  /// Voids an asset registered by mistake (no depreciation posted yet):
  /// reverses its purchase entry at the original date.
  static Future<void> voidAsset(int assetId) async {
    AccessGuard.require(PermissionRegistry.assetsManage);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final asset = await _activeAsset(txn, assetId);
      final dep = await txn.query(
        'fixed_asset_depreciation',
        where: 'asset_id = ?',
        whereArgs: [assetId],
        limit: 1,
      );
      if (dep.isNotEmpty) {
        throw const FixedAssetException(FixedAssetException.hasDepreciation);
      }
      final purchase = (asset['purchase_manual_id'] as num?)?.toInt();
      int? reversal;
      if (purchase != null) {
        reversal = await ManualJournalService.reverseInTxn(
          txn,
          purchase,
          kind: kindVoid,
        );
      }
      await txn.update(
        'fixed_assets',
        {'status': statusVoided, 'void_manual_id': reversal},
        where: 'id = ?',
        whereArgs: [assetId],
      );
      await AuditService.instance.logEvent(
        txn,
        'fixed_asset_voided',
        entityType: 'fixed_asset',
        entityId: assetId,
        details: 'reversal=$reversal',
      );
    });
  }

  /// The register (newest first) with depreciation to date.
  static Future<List<FixedAsset>> list() async {
    AccessGuard.require(PermissionRegistry.assetsManage);
    final db = await DatabaseHelper.instance.database;
    final dep = {
      for (final r in await db.rawQuery(
        'SELECT asset_id, COALESCE(SUM(amount_minor), 0) s, COUNT(*) c '
        'FROM fixed_asset_depreciation GROUP BY asset_id',
      ))
        (r['asset_id'] as num).toInt(): (
          (r['s'] as num).toInt(),
          (r['c'] as num).toInt(),
        ),
    };
    return [
      for (final r in await db.query(
        'fixed_assets',
        orderBy: 'acquisition_date DESC, id DESC',
      ))
        FixedAsset(
          id: (r['id'] as num).toInt(),
          name: r['name'] as String,
          acquisitionDate: DateTime.parse(r['acquisition_date'] as String),
          costMinor: (r['cost_minor'] as num).toInt(),
          salvageMinor: (r['salvage_minor'] as num).toInt(),
          usefulLifeMonths: (r['useful_life_months'] as num).toInt(),
          assetAccount: r['asset_account'] as String,
          accumulatedAccount: r['accumulated_account'] as String,
          expenseAccount: r['expense_account'] as String,
          fundingAccount: r['funding_account'] as String,
          status: r['status'] as String,
          accumulatedMinor: dep[(r['id'] as num).toInt()]?.$1 ?? 0,
          monthsDepreciated: dep[(r['id'] as num).toInt()]?.$2 ?? 0,
          disposalDate: r['disposal_date'] == null
              ? null
              : DateTime.parse(r['disposal_date'] as String),
          disposalProceedsMinor: (r['disposal_proceeds_minor'] as num?)
              ?.toInt(),
          notes: r['notes'] as String?,
        ),
    ];
  }

  /// Accounts a purchase may be funded from (UI picker).
  static List<ChartAccount> fundingAccounts() => Accounts.chartRows
      .where(
        (a) =>
            a.isActive &&
            a.type != AccountType.revenue &&
            a.type != AccountType.expense &&
            !ManualJournalService.controlAccounts.contains(a.code) &&
            a.code != Accounts.vatInput.code &&
            !_registerAccounts.contains(a.code),
      )
      .toList();

  /// Accounts disposal proceeds may be received into (UI picker).
  static List<ChartAccount> proceedsAccounts() =>
      fundingAccounts().where((a) => a.type == AccountType.asset).toList();
}
