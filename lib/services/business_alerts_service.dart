import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import '../database/database_helper.dart';
import '../models/currency.dart';
import '../models/document_status.dart';
import '../utils/money_utils.dart';
import 'access/access_context.dart';
import 'access/access_guard.dart';
import 'access/audit_service.dart';
import 'access/permission_registry.dart';
import 'backup_service.dart';
import 'cheque_service.dart';
import 'installment_service.dart';

/// S2-10: kinds of local business alerts.
enum BusinessAlertType {
  overdueReceivables,
  lowStock,
  creditLimitExceeded,
  shiftLeftOpen,
  booksNotClosed,
  overdueInstallments, // S2-12
  chequesDue, // S2-14
  backupOverdue, // UX-1 X-09
}

/// One computed alert with the number of affected records.
class BusinessAlert {
  final BusinessAlertType type;
  final int count;

  /// For [BusinessAlertType.booksNotClosed]: the month end that should be
  /// closed. Otherwise null.
  final DateTime? date;

  const BusinessAlert(this.type, this.count, {this.date});
}

/// S2-10: alerts computed locally from the database on demand. No network,
/// no stored state besides the toggles in app_settings. Each alert is only
/// computed for users holding the permission of the data it reveals.
class BusinessAlertsService {
  BusinessAlertsService._();
  static final BusinessAlertsService instance = BusinessAlertsService._();

  /// Days after the invoice date an unpaid invoice counts as overdue
  /// (invoices have no due date). Setting `alert_overdue_days`.
  static const int defaultOverdueDays = 30;
  static const String overdueDaysSetting = 'alert_overdue_days';

  static String enabledSetting(BusinessAlertType t) =>
      'alert_${t.name}_enabled';

  /// Permission needed to see [t].
  static String permissionFor(BusinessAlertType t) => switch (t) {
    BusinessAlertType.overdueReceivables =>
      PermissionRegistry.reportsViewReceivables,
    BusinessAlertType.lowStock => PermissionRegistry.productsView,
    BusinessAlertType.creditLimitExceeded =>
      PermissionRegistry.contactsViewBalances,
    BusinessAlertType.shiftLeftOpen => PermissionRegistry.shiftsOpen,
    BusinessAlertType.booksNotClosed => PermissionRegistry.accountingPeriodLock,
    BusinessAlertType.overdueInstallments =>
      PermissionRegistry.reportsViewReceivables,
    BusinessAlertType.chequesDue => PermissionRegistry.chequesManage,
    BusinessAlertType.backupOverdue => PermissionRegistry.backupCreate,
  };

  /// UX-1 X-09: a backup older than this (or none, once there is data)
  /// raises [BusinessAlertType.backupOverdue].
  static const Duration backupMaxAge = Duration(days: 7);

  /// S2-R5: the credit-limit alert is recomputed at most this often per
  /// user (it needs one balance query per candidate customer).
  static const Duration creditLimitCacheTtl = Duration(minutes: 2);
  ({String user, DateTime at, int count})? _creditCache;

  /// Drops cached alert figures (tests; after bulk changes).
  void invalidateCache() => _creditCache = null;

  Future<bool> isEnabled(BusinessAlertType t, {DatabaseExecutor? txn}) async =>
      (await DatabaseHelper.instance.getSetting(enabledSetting(t), txn: txn)) !=
      'false';

  Future<int> overdueDays() async {
    final v = await DatabaseHelper.instance.getSetting(overdueDaysSetting);
    final n = int.tryParse(v ?? '');
    return (n == null || n < 1) ? defaultOverdueDays : n;
  }

  /// Turns one alert on/off. Requires `settings.manage`; audited.
  Future<void> setEnabled(BusinessAlertType t, bool enabled) async {
    AccessGuard.require(PermissionRegistry.settingsManage);
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      final old = await isEnabled(t, txn: txn);
      if (old == enabled) return;
      await DatabaseHelper.instance.setSetting(
        enabledSetting(t),
        enabled ? 'true' : 'false',
        txn: txn,
      );
      await AuditService.instance.logEvent(
        txn,
        'business_alert_toggled',
        entityType: 'setting',
        details: '${t.name}=$old->$enabled',
      );
    });
  }

  /// Sets the overdue threshold (1..3650 days). Requires `settings.manage`;
  /// audited.
  Future<void> setOverdueDays(int days) async {
    AccessGuard.require(PermissionRegistry.settingsManage);
    if (days < 1 || days > 3650) {
      throw ArgumentError.value(days, 'days');
    }
    final old = await overdueDays();
    if (old == days) return;
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      await DatabaseHelper.instance.setSetting(
        overdueDaysSetting,
        '$days',
        txn: txn,
      );
      await AuditService.instance.logEvent(
        txn,
        'business_alert_overdue_days_changed',
        entityType: 'setting',
        details: 'days=$old->$days',
      );
    });
  }

  /// Alerts with a count > 0 the current user may see, in enum order.
  Future<List<BusinessAlert>> compute({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final out = <BusinessAlert>[];
    for (final t in BusinessAlertType.values) {
      if (!AccessGuard.can(permissionFor(t))) continue;
      if (!await isEnabled(t)) continue;
      final a = await _compute(t, at);
      if (a != null && a.count > 0) out.add(a);
    }
    return out;
  }

  Future<BusinessAlert?> _compute(BusinessAlertType t, DateTime now) async {
    final helper = DatabaseHelper.instance;
    final db = await helper.database;
    switch (t) {
      case BusinessAlertType.overdueReceivables:
        final days = await overdueDays();
        final cutoff = DateTime(
          now.year,
          now.month,
          now.day,
        ).subtract(Duration(days: days));
        final r = await db.rawQuery(
          '''
          SELECT COUNT(*) AS n FROM documents
          WHERE type = 'invoice'
            AND status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
            AND remaining > 0.0001
            AND date < ?
          ''',
          [cutoff.toIso8601String()],
        );
        return BusinessAlert(t, (r.first['n'] as num?)?.toInt() ?? 0);
      case BusinessAlertType.lowStock:
        final r = await db.rawQuery('''
          SELECT COUNT(*) AS n FROM products
          WHERE type = 'product' AND is_active = 1
            AND min_stock > 0 AND stock_quantity <= min_stock
        ''');
        return BusinessAlert(t, (r.first['n'] as num?)?.toInt() ?? 0);
      case BusinessAlertType.creditLimitExceeded:
        // S2-R5: throttled (home reloads often) and set-based prefilter:
        // deposits only lower the open balance, so only customers whose
        // open invoices alone exceed the limit can be over it.
        final fp = await db.rawQuery('''
          SELECT (SELECT COALESCE(MAX(id), 0) FROM documents) AS d,
                 (SELECT COALESCE(MAX(id), 0) FROM document_payments) AS p,
                 (SELECT COALESCE(SUM(credit_limit), 0) FROM contacts) AS l
        ''');
        final user =
            '${identityHashCode(db)}|${AccessContext.currentUserId}|'
            '${fp.first['d']}|${fp.first['p']}|${fp.first['l']}';
        final cached = _creditCache;
        if (cached != null &&
            cached.user == user &&
            now.difference(cached.at).abs() < creditLimitCacheTtl) {
          return BusinessAlert(t, cached.count);
        }
        final rows = await db.rawQuery('''
          SELECT c.id FROM contacts c
          WHERE c.credit_limit IS NOT NULL
            AND (SELECT COALESCE(SUM(d.remaining), 0) FROM documents d
                 WHERE d.contact_id = c.id AND d.type = 'invoice'
                   AND d.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}'))
                > c.credit_limit
        ''');
        final b = await db.query(
          'businesses',
          columns: ['currency_code'],
          limit: 1,
        );
        final digits = Currency.decimalDigitsForCode(
          b.isNotEmpty ? b.first['currency_code'] as String? : null,
        );
        var n = 0;
        for (final c in rows) {
          final st = await helper.checkCreditLimit(c['id'] as int, 0);
          final limit = st.limit;
          if (limit != null &&
              MoneyUtils.toMinorUnits(st.openBalance, digits) >
                  MoneyUtils.toMinorUnits(limit, digits)) {
            n++;
          }
        }
        _creditCache = (user: user, at: now, count: n);
        return BusinessAlert(t, n);
      case BusinessAlertType.shiftLeftOpen:
        // Open shifts started before today: the current user's, or everyone's
        // with shifts.view_all.
        final startOfDay = DateTime(now.year, now.month, now.day);
        final all = AccessGuard.can(PermissionRegistry.shiftsViewAll);
        final r = await db.rawQuery(
          'SELECT COUNT(*) AS n FROM cash_shifts '
          'WHERE closed_at IS NULL AND opened_at < ?'
          '${all ? '' : ' AND opened_by = ?'}',
          [startOfDay.toIso8601String(), if (!all) AccessContext.currentUserId],
        );
        return BusinessAlert(t, (r.first['n'] as num?)?.toInt() ?? 0);
      case BusinessAlertType.booksNotClosed:
        // Remind to close the previous month once it has documents and the
        // period lock is still before its last day.
        final monthEnd = DateTime(now.year, now.month, 0);
        final closed = await helper.getBooksClosedThrough();
        if (closed != null && !closed.isBefore(monthEnd)) {
          return BusinessAlert(t, 0);
        }
        final from = closed?.add(const Duration(days: 1)).toIso8601String();
        // S2-R5: EXISTS over the date range (idx_documents_date), not COUNT.
        final r = await db.rawQuery(
          '''
          SELECT EXISTS (SELECT 1 FROM documents
          WHERE date < ?
            ${from == null ? '' : 'AND date >= ?'}
            AND status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
            AND type NOT IN ('quotation', 'custom')) AS n
          ''',
          [
            monthEnd.add(const Duration(days: 1)).toIso8601String(),
            if (from != null) from,
          ],
        );
        final docs = (r.first['n'] as num?)?.toInt() ?? 0;
        return BusinessAlert(t, docs > 0 ? 1 : 0, date: monthEnd);
      case BusinessAlertType.overdueInstallments:
        return BusinessAlert(
          t,
          await InstallmentService.instance.countOverdue(now: now),
        );
      case BusinessAlertType.chequesDue:
        return BusinessAlert(
          t,
          await ChequeService.instance.countDue(now: now),
        );
      case BusinessAlertType.backupOverdue:
        // Offline-only phone: losing it loses the data. Nothing to back up
        // yet -> no alert (no nagging on a fresh install).
        final hasData =
            (await db.rawQuery(
              'SELECT EXISTS(SELECT 1 FROM documents) AS e',
            )).first['e'] ==
            1;
        if (!hasData) return null;
        final last = await BackupService.getLastBackupTime();
        if (last != null && now.difference(last) <= backupMaxAge) return null;
        return BusinessAlert(t, 1, date: last);
    }
  }
}
