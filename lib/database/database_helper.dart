import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import '../models/business.dart';
import '../models/cash_shift.dart';
import '../models/contact.dart';
import '../models/currency.dart';
import '../models/payment_method.dart';
import '../models/product.dart';
import '../models/stock_movement.dart';
import '../models/document.dart';
import '../models/document_item.dart';
import '../models/document_payment.dart';
import '../models/document_status.dart';
import '../models/installment.dart' show InstallmentException;
import '../models/tax_profile.dart';
import '../models/app_notification.dart';
import '../models/diagnostic_report.dart';
import '../models/product_unit.dart';
import '../models/stocktake.dart';
import '../services/accounting/journal_draft.dart';
import '../services/accounting/journal_writer.dart';
import '../services/accounting/ledger.dart';
import '../services/accounting/stock_ledger.dart';
import '../services/inventory_costing_service.dart';
import '../services/payment_allocator.dart';
import '../services/return_allocator.dart';
import '../utils/arabic_search_utils.dart';
import '../core/catalog_events.dart';
import '../models/reference_pricing_types.dart';
import '../utils/format_utils.dart';
import '../utils/money_utils.dart';
import 'access_dao.dart';
import 'reference_pricing_dao.dart';
import '../services/access/access_context.dart';
import '../services/access/access_guard.dart';
import '../services/access/access_seeder.dart';
import '../services/access/audit_service.dart';
import '../services/price_history_service.dart';
import '../services/access/permission_registry.dart';
import '../services/access/session_manager.dart';
import '../models/digital_seal.dart';
import '../services/digital_seal_storage_service.dart';

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._privateConstructor();
  DatabaseHelper._privateConstructor();

  static const int dbVersion = 60;

  /// S2-R2: SQL condition (alias `dp` = document_payments) excluding the
  /// payment rows of returns (`return_credit` rows and their reversals):
  /// they settle a balance, no money moves. Refunds are read from the
  /// return document itself (its `paid` / `payment_method`).
  /// S2-06: also excludes customer-deposit applications (`deposit_applied`)
  /// and their reversals: the money was counted when the deposit receipt
  /// was taken.
  static const String nonReturnPaymentSql =
      "((dp.receipt_document_id IS NULL OR dp.receipt_document_id NOT IN "
      "(SELECT id FROM documents WHERE type IN ('sales_return', 'purchase_return'))) "
      "AND (dp.payment_origin IS NULL OR dp.payment_origin NOT IN "
      "('deposit_applied', 'deposit_reversal')))";

  static Database? _database;

  Future<Database> get database async {
    _database ??= await _initDatabase();
    return _database!;
  }

  Future<Database> _initDatabase() async {
    final path = join(await getDatabasesPath(), 'warqatek_free.db');
    return openDatabase(
      path,
      version: dbVersion,
      onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: _createTables,
      onUpgrade: _upgradeTables,
      onOpen: (db) async => runPostOpenMigrations(db),
    );
  }

  /// Runs idempotent post-open schema or permission repairs/migrations.
  /// Guarded so unexpected errors never block database initialization.
  static Future<void> runPostOpenMigrations(DatabaseExecutor db) async {
    try {
      await ensureSettlementKindMarker(db);
    } catch (e) {
      debugPrint('Settlement-kind marker backfill error: $e');
    }
    try {
      // S2-13: the history context lives only inside a transaction; never
      // carry one over (a stale 'restore' would suppress history rows).
      final t = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='price_history_context'",
      );
      if (t.isNotEmpty) await db.delete('price_history_context');
    } catch (e) {
      debugPrint('Price history context reset error: $e');
    }
    try {
      final appSettingsExists = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='app_settings'",
      );
      if (appSettingsExists.isEmpty) return;

      final rolePermsExists = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='role_permissions'",
      );
      if (rolePermsExists.isEmpty) return;

      final settingRows = await db.rawQuery(
        "SELECT value FROM app_settings WHERE key = 'receivables_permission_migrated' LIMIT 1",
      );
      final migrated =
          settingRows.isNotEmpty && settingRows.first['value'] == 'true';
      if (!migrated) {
        await AccessSeeder.migrateReceivablesPermissions(db);
        await db.rawInsert('''
          INSERT OR REPLACE INTO app_settings (key, value)
          VALUES ('receivables_permission_migrated', 'true')
          ''');
      }
    } catch (e) {
      debugPrint('Post-open migration error: $e');
    }
  }

  static const List<Map<String, dynamic>> _paymentMethodSeeds = [
    {
      'key': 'cash',
      'label_ar': 'نقداً',
      'label_en': 'Cash',
      'is_enabled': 1,
      'is_default': 1,
      'sort_order': 1,
      'is_predefined': 1,
    },
    {
      'key': 'bankak',
      'label_ar': 'بنكك',
      'label_en': 'Bankak',
      'is_enabled': 1,
      'is_default': 0,
      'sort_order': 2,
      'is_predefined': 1,
    },
    {
      'key': 'fawry',
      'label_ar': 'فوري',
      'label_en': 'Fawry',
      'is_enabled': 1,
      'is_default': 0,
      'sort_order': 3,
      'is_predefined': 1,
    },
    {
      'key': 'okash',
      'label_ar': 'أوكاش',
      'label_en': 'O-Cash',
      'is_enabled': 1,
      'is_default': 0,
      'sort_order': 4,
      'is_predefined': 1,
    },
    {
      'key': 'bank',
      'label_ar': 'تحويل بنكي',
      'label_en': 'Bank transfer',
      'is_enabled': 1,
      'is_default': 0,
      'sort_order': 5,
      'is_predefined': 1,
    },
    {
      'key': 'cheque',
      'label_ar': 'شيك',
      'label_en': 'Cheque',
      'is_enabled': 1,
      'is_default': 0,
      'sort_order': 6,
      'is_predefined': 1,
    },
  ];

  static Future<bool> _isPaymentMethodReferenced(
    DatabaseExecutor db,
    String key,
  ) async {
    try {
      final d = await db.rawQuery(
        'SELECT 1 FROM documents WHERE payment_method = ? LIMIT 1',
        [key],
      );
      if (d.isNotEmpty) return true;
    } catch (e) {
      if (!_isMissingTableError(e)) {
        // Unknown failure: assume the payment method IS referenced so it can
        // never be deleted/replaced on a guess.
        debugPrint('[Waraqatak] payment method usage check failed: $e');
        return true;
      }
    }
    try {
      final dp = await db.rawQuery(
        'SELECT 1 FROM document_payments WHERE payment_method = ? LIMIT 1',
        [key],
      );
      if (dp.isNotEmpty) return true;
    } catch (e) {
      if (!_isMissingTableError(e)) {
        debugPrint('[Waraqatak] payment method usage check failed: $e');
        return true;
      }
    }
    return false;
  }

  /// True for "no such table/column" (legacy schemas during migration).
  static bool _isMissingTableError(Object e) {
    final m = e.toString().toLowerCase();
    return m.contains('no such table') || m.contains('no such column');
  }

  /// Seeds or replaces the default payment methods:
  /// 1. Cash (نقداً) - selected by default (sort_order: 1)
  /// 2. Bankak (بنكك) - (sort_order: 2)
  /// 3. Fawry (فوري) - (sort_order: 3)
  /// 4. O-Cash (أوكاش) - (sort_order: 4)
  /// 5. Bank transfer (تحويل بنكي) - (sort_order: 5)
  /// 6. Cheque (شيك) - (sort_order: 6)
  ///
  /// Removes legacy seeded payment methods (deactivating them if referenced by existing records).
  /// Leaves user-added custom payment methods (is_predefined = 0) untouched.
  /// Runs idempotently without duplicate records on repeated invocations.
  static Future<void> replaceDefaultPaymentMethods(DatabaseExecutor db) async {
    const newKeys = {'cash', 'bankak', 'fawry', 'okash', 'bank', 'cheque'};

    // 1. Identify existing predefined payment methods
    final existingPredefined = await db.query(
      'payment_methods',
      where: 'is_predefined = 1',
    );

    for (final row in existingPredefined) {
      final key = row['key'] as String;
      if (!newKeys.contains(key)) {
        final inUse = await _isPaymentMethodReferenced(db, key);
        if (inUse) {
          // Deactivate/hide so old records and reports don't break
          await db.update(
            'payment_methods',
            {
              'is_enabled': 0,
              'is_default': 0,
              'sort_order': 900 + (row['sort_order'] as int? ?? 0),
            },
            where: 'key = ?',
            whereArgs: [key],
          );
        } else {
          // Unused legacy predefined method: remove
          await db.delete(
            'payment_methods',
            where: 'key = ?',
            whereArgs: [key],
          );
        }
      }
    }

    // 2. Clear default flag on existing predefined methods
    await db.update('payment_methods', {
      'is_default': 0,
    }, where: 'is_predefined = 1');

    // 3. Seed / upsert the 6 new defaults in exact order (sort_order 1 to 6)
    for (final seed in _paymentMethodSeeds) {
      final existing = await db.query(
        'payment_methods',
        where: 'key = ?',
        whereArgs: [seed['key']],
        limit: 1,
      );

      if (existing.isEmpty) {
        await db.insert('payment_methods', seed);
      } else {
        await db.update(
          'payment_methods',
          {
            'label_ar': seed['label_ar'],
            'label_en': seed['label_en'],
            'is_enabled': seed['is_enabled'],
            'is_default': seed['is_default'],
            'sort_order': seed['sort_order'],
            'is_predefined': 1,
          },
          where: 'key = ?',
          whereArgs: [seed['key']],
        );
      }
    }
  }

  static Future<void> _seedPaymentMethods(DatabaseExecutor db) async {
    await replaceDefaultPaymentMethods(db);
  }

  Future<void> _createTables(Database db, int version) async {
    await db.execute('''
      CREATE TABLE payment_methods (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        key TEXT UNIQUE NOT NULL,
        label_ar TEXT NOT NULL,
        label_en TEXT NOT NULL,
        is_enabled INTEGER NOT NULL DEFAULT 0,
        is_default INTEGER NOT NULL DEFAULT 0,
        sort_order INTEGER NOT NULL DEFAULT 0,
        is_predefined INTEGER NOT NULL DEFAULT 1
      )
    ''');
    await _seedPaymentMethods(db);

    await db.execute('''
      CREATE TABLE tax_profiles (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        type TEXT DEFAULT 'vat',
        rate REAL DEFAULT 0,
        is_active INTEGER DEFAULT 1,
        is_default INTEGER DEFAULT 0,
        calculation_mode TEXT DEFAULT 'exclusive',
        notes TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE businesses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        owner_name TEXT NOT NULL,
        phone TEXT NOT NULL,
        address TEXT NOT NULL,
        email TEXT,
        logo_path TEXT,
        currency_code TEXT DEFAULT 'SDG',
        tax_rate REAL DEFAULT 0,
        legal_name TEXT,
        tax_id TEXT,
        tax_reg TEXT,
        commercial_reg TEXT,
        branch TEXT,
        taxes_enabled INTEGER DEFAULT 0,
        prices_include_tax INTEGER DEFAULT 0,
        default_tax_profile_id INTEGER,
        wholesale_pricing_enabled INTEGER NOT NULL DEFAULT 0,
        invoice_title TEXT,
        legal_footer TEXT,
        currency_locked_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE contacts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        phone TEXT,
        email TEXT,
        address TEXT,
        notes TEXT,
        type TEXT DEFAULT 'customer',
        pricing_category TEXT NOT NULL DEFAULT 'retail',
        active INTEGER DEFAULT 1,
        legal_name TEXT,
        tax_id TEXT,
        created_at TEXT,
        updated_at TEXT,
        credit_limit REAL
      )
    ''');

    await db.execute('''
      CREATE TABLE products (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        type TEXT DEFAULT 'product',
        code TEXT,
        barcode TEXT,
        unit TEXT,
        sale_price REAL DEFAULT 0,
        wholesale_price REAL,
        wholesale_min_quantity REAL,
        purchase_price REAL DEFAULT 0,
        stock_quantity REAL DEFAULT 0,
        min_stock REAL DEFAULT 0,
        is_taxable INTEGER DEFAULT 1,
        is_active INTEGER DEFAULT 1,
        notes TEXT,
        category TEXT,
        tax_profile_id INTEGER,
        average_cost REAL,
        cost_status TEXT DEFAULT 'unknown',
        price_currency TEXT,
        reference_sale_price REAL,
        reference_wholesale_price REAL,
        reference_purchase_price REAL,
        image_path TEXT,
        created_at TEXT,
        updated_at TEXT
      )
    ''');
    await db.execute('CREATE INDEX idx_products_name ON products(name)');
    if (version >= 27) {
      await db.execute(
        "CREATE UNIQUE INDEX IF NOT EXISTS idx_products_barcode_unique ON products(barcode) WHERE barcode IS NOT NULL AND barcode != ''",
      );
    } else {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_products_barcode ON products(barcode)',
      );
    }
    await db.execute(
      'CREATE INDEX idx_products_category ON products(category)',
    );
    await db.execute(
      'CREATE INDEX idx_products_price_currency ON products(price_currency)',
    );

    await db.execute('''
      CREATE TABLE product_units (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER NOT NULL,
        unit_name TEXT NOT NULL,
        conversion_factor REAL NOT NULL,
        sale_price REAL,
        wholesale_price REAL,
        is_default_sale INTEGER DEFAULT 0,
        reference_sale_price REAL,
        reference_wholesale_price REAL,
        reference_currency TEXT,
        FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_product_units_product ON product_units(product_id)',
    );

    await db.execute('''
      CREATE TABLE exchange_rates (
        code TEXT PRIMARY KEY,
        name_ar TEXT NOT NULL,
        name_en TEXT,
        symbol TEXT NOT NULL,
        rate REAL NOT NULL,
        is_active INTEGER NOT NULL DEFAULT 1,
        is_custom INTEGER NOT NULL DEFAULT 0,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE stock_movements (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER NOT NULL,
        type TEXT NOT NULL,
        quantity REAL NOT NULL,
        reference_document_id INTEGER,
        date TEXT NOT NULL,
        notes TEXT,
        unit_cost REAL,
        total_cost REAL,
        cost_status TEXT DEFAULT 'unknown',
        provenance TEXT,
        reason TEXT,
        target_movement_id INTEGER,
        FOREIGN KEY (product_id) REFERENCES products(id),
        FOREIGN KEY (reference_document_id) REFERENCES documents(id) ON DELETE SET NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_stock_movements_product ON stock_movements(product_id)',
    );
    await db.execute(
      'CREATE INDEX idx_stock_movements_cost ON stock_movements(cost_status)',
    );
    await db.execute(
      'CREATE INDEX idx_stock_movements_ref_doc ON stock_movements(reference_document_id)',
    );
    await db.execute(
      'CREATE INDEX idx_stock_movements_date ON stock_movements(date)',
    );

    await db.execute('''
      CREATE TABLE documents (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        type TEXT NOT NULL,
        document_number TEXT NOT NULL,
        date TEXT NOT NULL,
        contact_id INTEGER,
        recipient_name TEXT,
        recipient_phone TEXT,
        reference TEXT,
        subtotal REAL DEFAULT 0,
        discount REAL DEFAULT 0,
        tax_rate REAL DEFAULT 0,
        tax_amount REAL DEFAULT 0,
        total REAL DEFAULT 0,
        paid REAL DEFAULT 0,
        remaining REAL DEFAULT 0,
        payment_method TEXT,
        valid_until TEXT,
        notes TEXT,
        related_document_id INTEGER,
        status TEXT DEFAULT 'issued',
        currency_code TEXT DEFAULT 'SDG',
        original_document_id INTEGER,
        FOREIGN KEY (contact_id) REFERENCES contacts (id),
        FOREIGN KEY (related_document_id) REFERENCES documents (id)
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_documents_contact ON documents(contact_id)',
    );
    await db.execute(
      'CREATE INDEX idx_documents_related ON documents(related_document_id)',
    );
    await db.execute(
      'CREATE INDEX idx_documents_type_status_date ON documents(type, status, date)',
    );
    await db.execute(
      'CREATE INDEX idx_documents_original ON documents(original_document_id)',
    );
    await ensureExpenseCategories(db); // S2-05 (table, seeds, category_id)
    await ensureCashShifts(db); // S2-08 (table + documents.shift_id)
    await ensureInstallments(db); // S2-12
    await ensureCheques(db); // S2-14
    await ensureEquityKindColumn(db); // S3-07
    if (version >= 27) {
      await db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_documents_type_docnum_unique ON documents(type, document_number)',
      );
    }

    await db.execute('''
      CREATE TABLE document_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        document_id INTEGER NOT NULL,
        product_id INTEGER,
        description TEXT NOT NULL,
        quantity REAL NOT NULL,
        price REAL NOT NULL,
        total REAL NOT NULL,
        taxable INTEGER DEFAULT 1,
        tax_rate REAL,
        unit_cost REAL,
        total_cost REAL,
        pricing_category TEXT,
        sale_unit TEXT,
        unit_conversion_factor REAL DEFAULT 1.0,
        base_quantity REAL,
        provisional_unit_cost REAL,
        original_item_id INTEGER,
        FOREIGN KEY (document_id) REFERENCES documents (id) ON DELETE CASCADE,
        FOREIGN KEY (product_id) REFERENCES products (id)
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_document_items_doc ON document_items(document_id)',
    );
    await db.execute(
      'CREATE INDEX idx_document_items_prod ON document_items(product_id)',
    );

    await db.execute('''
      CREATE TABLE document_counters (
        type TEXT PRIMARY KEY,
        next_number INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE document_payments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        document_id INTEGER NOT NULL,
        amount REAL NOT NULL,
        payment_method TEXT,
        date TEXT NOT NULL,
        notes TEXT,
        receipt_document_id INTEGER,
        payment_origin TEXT,
        reference TEXT,
        FOREIGN KEY (document_id) REFERENCES documents (id) ON DELETE CASCADE,
        FOREIGN KEY (receipt_document_id) REFERENCES documents (id)
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_document_payments_doc ON document_payments(document_id)',
    );
    await db.execute(
      'CREATE INDEX idx_document_payments_receipt ON document_payments(receipt_document_id)',
    );
    await db.execute(
      'CREATE INDEX idx_document_payments_date ON document_payments(date)',
    );
    await db.execute(
      'CREATE INDEX idx_document_payments_origin ON document_payments(payment_origin)',
    );
    await ensureDepositReversalColumn(db); // S2-06
    await ensureDepositReversalIndex(db); // S2-R4

    await db.execute('''
      CREATE TABLE audit_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        action TEXT NOT NULL,
        entity_type TEXT,
        entity_id INTEGER,
        details TEXT,
        timestamp TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS cached_notifications (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER UNIQUE NOT NULL,
        title TEXT NOT NULL,
        body TEXT NOT NULL,
        category TEXT NOT NULL,
        action_url TEXT,
        target_audience TEXT,
        published_at TEXT NOT NULL,
        expires_at TEXT,
        is_read INTEGER NOT NULL DEFAULT 0,
        read_at TEXT,
        synced_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_cached_notif_server ON cached_notifications(server_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_cached_notif_read ON cached_notifications(is_read)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS diagnostic_reports (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        report_uuid TEXT UNIQUE NOT NULL,
        app_version TEXT NOT NULL,
        platform TEXT NOT NULL,
        os_version TEXT NOT NULL,
        exception_type TEXT NOT NULL,
        sanitized_message TEXT,
        sanitized_stack_trace TEXT,
        operation TEXT NOT NULL,
        occurred_at TEXT NOT NULL,
        created_at TEXT NOT NULL,
        retry_count INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_diag_uuid ON diagnostic_reports(report_uuid)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_diag_created ON diagnostic_reports(created_at)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS stocktake_sessions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        session_number TEXT UNIQUE NOT NULL,
        status TEXT NOT NULL,
        started_at TEXT NOT NULL,
        completed_at TEXT,
        notes TEXT,
        category_filter TEXT,
        total_items INTEGER DEFAULT 0,
        matched_items INTEGER DEFAULT 0,
        discrepant_items INTEGER DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_stocktake_sessions_status ON stocktake_sessions(status)',
    );
    await ensureStocktakeApprovalColumns(db); // S2-09

    await db.execute('''
      CREATE TABLE IF NOT EXISTS stocktake_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        session_id INTEGER NOT NULL,
        product_id INTEGER NOT NULL,
        baseline_quantity REAL NOT NULL,
        counted_quantity REAL,
        reconciled_system_quantity REAL,
        variance REAL,
        unit_cost REAL,
        notes TEXT,
        status TEXT NOT NULL DEFAULT 'pending',
        FOREIGN KEY (session_id) REFERENCES stocktake_sessions(id) ON DELETE CASCADE,
        FOREIGN KEY (product_id) REFERENCES products(id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_stocktake_items_session ON stocktake_items(session_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_stocktake_items_product ON stocktake_items(product_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_audit_log_action ON audit_log(action)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_audit_log_timestamp ON audit_log(timestamp)',
    );

    // Double-entry accounting backbone tables (Phase 1)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS accounts (
        code TEXT PRIMARY KEY,
        name_ar TEXT NOT NULL,
        name_en TEXT NOT NULL,
        type TEXT NOT NULL,
        normal_side TEXT NOT NULL,
        is_system INTEGER NOT NULL DEFAULT 1
      )
    ''');
    await seedAccounts(db);
    await ensureChartOfAccounts(db); // S3-01

    await db.execute('''
      CREATE TABLE IF NOT EXISTS journal_entries (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entry_no TEXT NOT NULL UNIQUE,
        effective_date TEXT NOT NULL,
        posted_at TEXT NOT NULL,
        source_type TEXT NOT NULL,
        source_id INTEGER,
        revision INTEGER NOT NULL DEFAULT 1,
        memo TEXT,
        reverses_entry_id INTEGER REFERENCES journal_entries(id),
        origin TEXT NOT NULL DEFAULT 'live',
        settlement_kind TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_journal_entries_date ON journal_entries(effective_date)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_journal_entries_source ON journal_entries(source_type, source_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_journal_entries_origin ON journal_entries(origin)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS journal_lines (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entry_id INTEGER NOT NULL REFERENCES journal_entries(id) ON DELETE CASCADE,
        account_code TEXT NOT NULL REFERENCES accounts(code),
        debit_minor INTEGER NOT NULL DEFAULT 0,
        credit_minor INTEGER NOT NULL DEFAULT 0,
        product_id INTEGER REFERENCES products(id) ON DELETE SET NULL,
        contact_id INTEGER REFERENCES contacts(id) ON DELETE SET NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_journal_lines_entry ON journal_lines(entry_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_journal_lines_account ON journal_lines(account_code)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_journal_lines_product ON journal_lines(product_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_journal_lines_contact ON journal_lines(contact_id)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');
    await seedDefaultSettings(db);
    await ensurePriceHistory(db); // S2-13
    await ensureStage2ReviewSchema(db); // S2-R5 (after all tables)
    await ensurePaymentMethodAccounts(db); // S3-03
    await ensureStage2R6Schema(db); // S2-R6
    await ensureBankReconciliation(db); // S3-04
    await ensureManualJournal(db); // S3-06
    await ensureFixedAssets(db); // S3-12
    await ensureBudgets(db); // S3-13

    if (version >= 29) {
      await AccessDao.createAccessControlTables(db);
      await AccessDao.ensureAttributionColumns(db);
      await AccessDao.seedAccessControlDefaults(db);
    }

    if (version >= 30) {
      await AccessDao.createSecurityTriggers(db);
    }

    if (version >= 32) {
      await _createDigitalSealsTables(db);
    }
  }

  @visibleForTesting
  Future<void> createTablesForTest(Database db, [int version = dbVersion]) =>
      _createTables(db, version);

  @visibleForTesting
  Future<void> upgradeTablesForTest(
    DatabaseExecutor db,
    int oldVersion,
    int newVersion,
  ) => _upgradeTables(db, oldVersion, newVersion);

  Future<void> _upgradeTables(
    DatabaseExecutor db,
    int oldVersion,
    int newVersion,
  ) async {
    Future<bool> columnExists(String table, String column) async {
      final columns = await db.rawQuery('PRAGMA table_info($table)');
      return columns.any((c) => c['name'] == column);
    }

    Future<bool> tableExists(String table) async {
      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name = ?",
        [table],
      );
      return tables.isNotEmpty;
    }

    if (oldVersion < 2) {
      if (!await columnExists('documents', 'payment_method')) {
        await db.execute(
          'ALTER TABLE documents ADD COLUMN payment_method TEXT',
        );
      }
      if (!await columnExists('documents', 'valid_until')) {
        await db.execute('ALTER TABLE documents ADD COLUMN valid_until TEXT');
      }
    }

    if (oldVersion < 3) {
      if (!await columnExists('businesses', 'logo_path')) {
        await db.execute('ALTER TABLE businesses ADD COLUMN logo_path TEXT');
      }
    }

    if (oldVersion < 4) {
      if (!await columnExists('businesses', 'currency_code')) {
        await db.execute(
          "ALTER TABLE businesses ADD COLUMN currency_code TEXT DEFAULT 'SDG'",
        );
      }
      if (!await columnExists('documents', 'currency_code')) {
        await db.execute(
          "ALTER TABLE documents ADD COLUMN currency_code TEXT DEFAULT 'SDG'",
        );
      }
    }

    if (oldVersion < 5) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS document_payments (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          document_id INTEGER NOT NULL,
          amount REAL NOT NULL,
          payment_method TEXT,
          date TEXT NOT NULL,
          notes TEXT,
          FOREIGN KEY (document_id) REFERENCES documents (id) ON DELETE CASCADE
        )
      ''');

      await db.execute("""
        UPDATE documents SET status =
          CASE
            WHEN type = 'invoice' AND paid >= total THEN 'paid'
            WHEN type = 'invoice' AND paid > 0      THEN 'partially_paid'
            ELSE 'issued'
          END
        WHERE status = 'active'
      """);
    }

    if (oldVersion < 6) {
      if (!await columnExists('document_payments', 'receipt_document_id')) {
        await db.execute(
          'ALTER TABLE document_payments ADD COLUMN receipt_document_id INTEGER',
        );
      }
    }

    if (oldVersion < 7) {
      if (!await columnExists('products', 'type')) {
        await db.execute(
          "ALTER TABLE products ADD COLUMN type TEXT DEFAULT 'product'",
        );
      }
      if (!await columnExists('products', 'barcode')) {
        await db.execute('ALTER TABLE products ADD COLUMN barcode TEXT');
      }
      if (!await columnExists('products', 'unit')) {
        await db.execute('ALTER TABLE products ADD COLUMN unit TEXT');
      }
      if (!await columnExists('products', 'is_active')) {
        await db.execute(
          'ALTER TABLE products ADD COLUMN is_active INTEGER DEFAULT 1',
        );
      }
      if (!await columnExists('products', 'created_at')) {
        await db.execute('ALTER TABLE products ADD COLUMN created_at TEXT');
      }
      if (!await columnExists('products', 'updated_at')) {
        await db.execute('ALTER TABLE products ADD COLUMN updated_at TEXT');
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_products_name ON products(name)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_products_barcode ON products(barcode)',
      );
    }

    if (oldVersion < 8) {
      if (!await columnExists('contacts', 'email')) {
        await db.execute('ALTER TABLE contacts ADD COLUMN email TEXT');
      }
      if (!await columnExists('contacts', 'notes')) {
        await db.execute('ALTER TABLE contacts ADD COLUMN notes TEXT');
      }
      if (!await columnExists('contacts', 'active')) {
        await db.execute(
          'ALTER TABLE contacts ADD COLUMN active INTEGER DEFAULT 1',
        );
      }
      if (!await columnExists('contacts', 'created_at')) {
        await db.execute('ALTER TABLE contacts ADD COLUMN created_at TEXT');
      }
      if (!await columnExists('contacts', 'updated_at')) {
        await db.execute('ALTER TABLE contacts ADD COLUMN updated_at TEXT');
      }

      await db.execute('''
        CREATE TABLE IF NOT EXISTS stock_movements (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          product_id INTEGER NOT NULL,
          type TEXT NOT NULL,
          quantity REAL NOT NULL,
          reference_document_id INTEGER,
          date TEXT NOT NULL,
          notes TEXT,
          FOREIGN KEY (product_id) REFERENCES products(id),
          FOREIGN KEY (reference_document_id) REFERENCES documents(id) ON DELETE SET NULL
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_stock_movements_product ON stock_movements(product_id)',
      );
    }

    if (oldVersion < 9) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS audit_log (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          action TEXT NOT NULL,
          entity_type TEXT,
          entity_id INTEGER,
          details TEXT,
          timestamp TEXT NOT NULL
        )
      ''');
    }

    if (oldVersion < 10) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS tax_profiles (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          name TEXT NOT NULL,
          type TEXT DEFAULT 'vat',
          rate REAL DEFAULT 0,
          is_active INTEGER DEFAULT 1,
          is_default INTEGER DEFAULT 0,
          calculation_mode TEXT DEFAULT 'exclusive',
          notes TEXT
        )
      ''');
      // businesses: legal identity + tax config + document settings
      for (final col in [
        "ALTER TABLE businesses ADD COLUMN legal_name TEXT",
        "ALTER TABLE businesses ADD COLUMN tax_id TEXT",
        "ALTER TABLE businesses ADD COLUMN tax_reg TEXT",
        "ALTER TABLE businesses ADD COLUMN commercial_reg TEXT",
        "ALTER TABLE businesses ADD COLUMN branch TEXT",
        "ALTER TABLE businesses ADD COLUMN taxes_enabled INTEGER DEFAULT 0",
        "ALTER TABLE businesses ADD COLUMN prices_include_tax INTEGER DEFAULT 0",
        "ALTER TABLE businesses ADD COLUMN default_tax_profile_id INTEGER",
        "ALTER TABLE businesses ADD COLUMN invoice_title TEXT",
        "ALTER TABLE businesses ADD COLUMN legal_footer TEXT",
      ]) {
        try {
          await db.execute(col);
        } on DatabaseException catch (_) {
          // Column already exists on this install — ignore and continue.
        }
      }
      // contacts: legal identity
      for (final col in [
        "ALTER TABLE contacts ADD COLUMN legal_name TEXT",
        "ALTER TABLE contacts ADD COLUMN tax_id TEXT",
      ]) {
        try {
          await db.execute(col);
        } on DatabaseException catch (_) {
          // Column already exists on this install — ignore and continue.
        }
      }
      // products: tax profile link
      if (!await columnExists('products', 'tax_profile_id')) {
        await db.execute(
          'ALTER TABLE products ADD COLUMN tax_profile_id INTEGER',
        );
      }
      // document_items: tax rate snapshot
      if (!await columnExists('document_items', 'tax_rate')) {
        await db.execute('ALTER TABLE document_items ADD COLUMN tax_rate REAL');
      }
    }

    if (oldVersion < 11) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS payment_methods (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          key TEXT UNIQUE NOT NULL,
          label_ar TEXT NOT NULL,
          label_en TEXT NOT NULL,
          is_enabled INTEGER NOT NULL DEFAULT 0,
          is_default INTEGER NOT NULL DEFAULT 0,
          sort_order INTEGER NOT NULL DEFAULT 0,
          is_predefined INTEGER NOT NULL DEFAULT 1
        )
      ''');
      await _seedPaymentMethods(db);

      // Migrate enabled predefined methods from SharedPreferences
      final prefs = await SharedPreferences.getInstance();
      final enabledKeys = prefs.getStringList('payment_methods');
      if (enabledKeys != null && enabledKeys.isNotEmpty) {
        await db.update('payment_methods', {
          'is_enabled': 0,
          'is_default': 0,
        }, where: 'is_predefined = 1');
        bool firstSet = false;
        for (final key in enabledKeys) {
          if (key.startsWith('custom_')) continue;
          await db.update(
            'payment_methods',
            {'is_enabled': 1, 'is_default': firstSet ? 0 : 1},
            where: 'key = ?',
            whereArgs: [key],
          );
          firstSet = true;
        }
      }

      // Migrate custom methods from SharedPreferences
      final customRaw = prefs.getString('custom_payment_methods_v1');
      if (customRaw != null && customRaw.isNotEmpty) {
        try {
          final customMap = jsonDecode(customRaw) as Map<String, dynamic>;
          int sortOrder = 100;
          for (final entry in customMap.entries) {
            await db.insert('payment_methods', {
              'key': entry.key,
              'label_ar': entry.value.toString(),
              'label_en': entry.value.toString(),
              'is_enabled': 1,
              'is_default': 0,
              'sort_order': sortOrder++,
              'is_predefined': 0,
            }, conflictAlgorithm: ConflictAlgorithm.ignore);
          }
        } on FormatException catch (_) {
          // Legacy prefs blob is corrupt — skip custom-method migration.
        } on TypeError catch (_) {
          // Legacy prefs blob has unexpected shape — skip.
        }
      }

      // Ensure at least one default exists (fall back to cash)
      final defaults = await db.query(
        'payment_methods',
        where: 'is_default = 1',
        limit: 1,
      );
      if (defaults.isEmpty) {
        await db.update(
          'payment_methods',
          {'is_default': 1, 'is_enabled': 1},
          where: 'key = ?',
          whereArgs: ['cash'],
        );
      }

      await prefs.remove('payment_methods');
      await prefs.remove('custom_payment_methods_v1');
    }

    if (oldVersion < 12) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS cached_notifications (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          server_id INTEGER UNIQUE NOT NULL,
          title TEXT NOT NULL,
          body TEXT NOT NULL,
          category TEXT NOT NULL,
          action_url TEXT,
          target_audience TEXT,
          published_at TEXT NOT NULL,
          expires_at TEXT,
          is_read INTEGER NOT NULL DEFAULT 0,
          read_at TEXT,
          synced_at TEXT NOT NULL
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_cached_notif_server ON cached_notifications(server_id)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_cached_notif_read ON cached_notifications(is_read)',
      );
    }

    if (oldVersion < 13) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS diagnostic_reports (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          report_uuid TEXT UNIQUE NOT NULL,
          app_version TEXT NOT NULL,
          platform TEXT NOT NULL,
          os_version TEXT NOT NULL,
          exception_type TEXT NOT NULL,
          sanitized_message TEXT,
          sanitized_stack_trace TEXT,
          operation TEXT NOT NULL,
          occurred_at TEXT NOT NULL,
          created_at TEXT NOT NULL,
          retry_count INTEGER NOT NULL DEFAULT 0
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_diag_uuid ON diagnostic_reports(report_uuid)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_diag_created ON diagnostic_reports(created_at)',
      );
    }

    if (oldVersion < 14) {
      if (!await columnExists('products', 'category')) {
        await db.execute('ALTER TABLE products ADD COLUMN category TEXT');
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_products_category ON products(category)',
      );
    }

    if (oldVersion < 15) {
      if (!await columnExists('products', 'average_cost')) {
        await db.execute('ALTER TABLE products ADD COLUMN average_cost REAL');
      }
      if (!await columnExists('products', 'cost_status')) {
        await db.execute(
          "ALTER TABLE products ADD COLUMN cost_status TEXT DEFAULT 'unknown'",
        );
      }
      if (!await columnExists('stock_movements', 'unit_cost')) {
        await db.execute(
          'ALTER TABLE stock_movements ADD COLUMN unit_cost REAL',
        );
      }
      if (!await columnExists('stock_movements', 'total_cost')) {
        await db.execute(
          'ALTER TABLE stock_movements ADD COLUMN total_cost REAL',
        );
      }
      if (!await columnExists('stock_movements', 'cost_status')) {
        await db.execute(
          "ALTER TABLE stock_movements ADD COLUMN cost_status TEXT DEFAULT 'unknown'",
        );
      }
      if (!await columnExists('stock_movements', 'provenance')) {
        await db.execute(
          'ALTER TABLE stock_movements ADD COLUMN provenance TEXT',
        );
      }
      if (!await columnExists('document_items', 'unit_cost')) {
        await db.execute(
          'ALTER TABLE document_items ADD COLUMN unit_cost REAL',
        );
      }
      if (!await columnExists('document_items', 'total_cost')) {
        await db.execute(
          'ALTER TABLE document_items ADD COLUMN total_cost REAL',
        );
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_stock_movements_cost ON stock_movements(cost_status)',
      );

      await _migrateLegacyCosting(db);
    }

    if (oldVersion < 16) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS stocktake_sessions (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          session_number TEXT UNIQUE NOT NULL,
          status TEXT NOT NULL,
          started_at TEXT NOT NULL,
          completed_at TEXT,
          notes TEXT,
          category_filter TEXT,
          total_items INTEGER DEFAULT 0,
          matched_items INTEGER DEFAULT 0,
          discrepant_items INTEGER DEFAULT 0,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_stocktake_sessions_status ON stocktake_sessions(status)',
      );

      await db.execute('''
        CREATE TABLE IF NOT EXISTS stocktake_items (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          session_id INTEGER NOT NULL,
          product_id INTEGER NOT NULL,
          baseline_quantity REAL NOT NULL,
          counted_quantity REAL,
          reconciled_system_quantity REAL,
          variance REAL,
          unit_cost REAL,
          notes TEXT,
          status TEXT NOT NULL DEFAULT 'pending',
          FOREIGN KEY (session_id) REFERENCES stocktake_sessions(id) ON DELETE CASCADE,
          FOREIGN KEY (product_id) REFERENCES products(id)
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_stocktake_items_session ON stocktake_items(session_id)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_stocktake_items_product ON stocktake_items(product_id)',
      );
      if (await columnExists('audit_log', 'action')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_audit_log_action ON audit_log(action)',
        );
      }
      if (await columnExists('audit_log', 'timestamp')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_audit_log_timestamp ON audit_log(timestamp)',
        );
      }
    }

    if (oldVersion < 17 && newVersion >= 17) {
      // v1.1.3 hotfix: Re-run the historical invoice item costing repair for
      // databases that were upgraded to v15/v16 before step 6 of
      // _migrateLegacyCosting (invoice item cost reconstruction) was
      // introduced, or where that step left recoverable items as NULL.
      //
      // This migration is strictly additive and idempotent:
      //   - It only writes to rows where total_cost IS NULL.
      //   - It never replaces a non-NULL cost.
      //   - It never invents cost values; it only uses defensible purchase
      //     evidence already present in the database.
      //   - It runs inside the existing _upgradeTables transaction so a
      //     crash mid-migration will not leave partial data.
      await _repairInvoiceItemCosts(db);
    }

    if (oldVersion < 18 && newVersion >= 18) {
      // Performance indexes for foreign keys, cascading deletes, and common queries
      if (await columnExists('documents', 'contact_id')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_documents_contact ON documents(contact_id)',
        );
      }
      if (await columnExists('documents', 'related_document_id')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_documents_related ON documents(related_document_id)',
        );
      }
      if (await columnExists('documents', 'type') &&
          await columnExists('documents', 'status') &&
          await columnExists('documents', 'date')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_documents_type_status_date ON documents(type, status, date)',
        );
      }
      if (await columnExists('document_items', 'document_id')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_document_items_doc ON document_items(document_id)',
        );
      }
      if (await columnExists('document_items', 'product_id')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_document_items_prod ON document_items(product_id)',
        );
      }
      if (await columnExists('document_payments', 'document_id')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_document_payments_doc ON document_payments(document_id)',
        );
      }
      if (await columnExists('document_payments', 'receipt_document_id')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_document_payments_receipt ON document_payments(receipt_document_id)',
        );
      }
      if (await columnExists('document_payments', 'date')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_document_payments_date ON document_payments(date)',
        );
      }
      if (await columnExists('stock_movements', 'reference_document_id')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_stock_movements_ref_doc ON stock_movements(reference_document_id)',
        );
      }
      if (await columnExists('stock_movements', 'date')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_stock_movements_date ON stock_movements(date)',
        );
      }

      // Safe legacy stock reconciliation: create opening movement only for clean legacy
      // products that have stock > 0 but ZERO stock movements recorded in history.
      await _reconcileLegacyOpeningStock(db);
    }

    if (oldVersion < 19 && newVersion >= 19) {
      if (await tableExists('document_payments')) {
        if (!await columnExists('document_payments', 'payment_origin')) {
          await db.execute(
            'ALTER TABLE document_payments ADD COLUMN payment_origin TEXT',
          );
        }
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_document_payments_origin ON document_payments(payment_origin)',
        );
      }
    }

    if (oldVersion < 20 && newVersion >= 20) {
      await _repairLegacyCostingReplay(db);
    }

    if (oldVersion < 21 && newVersion >= 21) {
      if (!await columnExists('businesses', 'currency_locked_at')) {
        await db.execute(
          'ALTER TABLE businesses ADD COLUMN currency_locked_at TEXT',
        );
      }
      await backfillCurrencyLockIfNeeded(db);
    }

    if (oldVersion < 22 && newVersion >= 22) {
      if (!await columnExists('businesses', 'wholesale_pricing_enabled')) {
        await db.execute(
          'ALTER TABLE businesses ADD COLUMN wholesale_pricing_enabled INTEGER NOT NULL DEFAULT 0',
        );
      }
      if (!await columnExists('products', 'wholesale_price')) {
        await db.execute(
          'ALTER TABLE products ADD COLUMN wholesale_price REAL',
        );
      }
      if (!await columnExists('products', 'wholesale_min_quantity')) {
        await db.execute(
          'ALTER TABLE products ADD COLUMN wholesale_min_quantity REAL',
        );
      }
      if (!await columnExists('contacts', 'pricing_category')) {
        await db.execute(
          "ALTER TABLE contacts ADD COLUMN pricing_category TEXT NOT NULL DEFAULT 'retail'",
        );
      }
      if (!await columnExists('document_items', 'pricing_category')) {
        await db.execute(
          'ALTER TABLE document_items ADD COLUMN pricing_category TEXT',
        );
      }
    }

    if (oldVersion < 23 && newVersion >= 23) {
      if (!await tableExists('product_units')) {
        await db.execute('''
          CREATE TABLE product_units (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            product_id INTEGER NOT NULL,
            unit_name TEXT NOT NULL,
            conversion_factor REAL NOT NULL,
            sale_price REAL,
            wholesale_price REAL,
            is_default_sale INTEGER DEFAULT 0,
            FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE CASCADE
          )
        ''');
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_product_units_product ON product_units(product_id)',
        );
      }
      if (!await columnExists('document_items', 'sale_unit')) {
        await db.execute(
          'ALTER TABLE document_items ADD COLUMN sale_unit TEXT',
        );
      }
      if (!await columnExists('document_items', 'unit_conversion_factor')) {
        await db.execute(
          'ALTER TABLE document_items ADD COLUMN unit_conversion_factor REAL DEFAULT 1.0',
        );
      }
      if (!await columnExists('document_items', 'base_quantity')) {
        await db.execute(
          'ALTER TABLE document_items ADD COLUMN base_quantity REAL',
        );
      }
      await db.rawUpdate('''
        UPDATE document_items
        SET unit_conversion_factor = 1.0,
            base_quantity = quantity
        WHERE unit_conversion_factor IS NULL OR base_quantity IS NULL
      ''');
    }

    if (oldVersion < 24 && newVersion >= 24) {
      await replaceDefaultPaymentMethods(db);
    }

    if (oldVersion < 25 && newVersion >= 25) {
      if (!await tableExists('accounts')) {
        await db.execute('''
          CREATE TABLE accounts (
            code TEXT PRIMARY KEY,
            name_ar TEXT NOT NULL,
            name_en TEXT NOT NULL,
            type TEXT NOT NULL,
            normal_side TEXT NOT NULL,
            is_system INTEGER NOT NULL DEFAULT 1
          )
        ''');
      }
      await seedAccounts(db);

      if (!await tableExists('journal_entries')) {
        await db.execute('''
          CREATE TABLE journal_entries (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            entry_no TEXT NOT NULL UNIQUE,
            effective_date TEXT NOT NULL,
            posted_at TEXT NOT NULL,
            source_type TEXT NOT NULL,
            source_id INTEGER,
            revision INTEGER NOT NULL DEFAULT 1,
            memo TEXT,
            reverses_entry_id INTEGER REFERENCES journal_entries(id),
            origin TEXT NOT NULL DEFAULT 'live'
          )
        ''');
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_journal_entries_date ON journal_entries(effective_date)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_journal_entries_source ON journal_entries(source_type, source_id)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_journal_entries_origin ON journal_entries(origin)',
        );
      }

      if (!await tableExists('journal_lines')) {
        await db.execute('''
          CREATE TABLE journal_lines (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            entry_id INTEGER NOT NULL REFERENCES journal_entries(id) ON DELETE CASCADE,
            account_code TEXT NOT NULL REFERENCES accounts(code),
            debit_minor INTEGER NOT NULL DEFAULT 0,
            credit_minor INTEGER NOT NULL DEFAULT 0,
            product_id INTEGER REFERENCES products(id) ON DELETE SET NULL,
            contact_id INTEGER REFERENCES contacts(id) ON DELETE SET NULL
          )
        ''');
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_journal_lines_entry ON journal_lines(entry_id)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_journal_lines_account ON journal_lines(account_code)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_journal_lines_product ON journal_lines(product_id)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_journal_lines_contact ON journal_lines(contact_id)',
        );
      }

      if (!await tableExists('app_settings')) {
        await db.execute('''
          CREATE TABLE app_settings (
            key TEXT PRIMARY KEY,
            value TEXT
          )
        ''');
      }
      await seedDefaultSettings(db);

      if (await tableExists('stock_movements')) {
        if (!await columnExists('stock_movements', 'reason')) {
          await db.execute(
            'ALTER TABLE stock_movements ADD COLUMN reason TEXT',
          );
        }
        if (!await columnExists('stock_movements', 'target_movement_id')) {
          await db.execute(
            'ALTER TABLE stock_movements ADD COLUMN target_movement_id INTEGER',
          );
        }
      }
    }

    if (oldVersion < 26 && newVersion >= 26) {
      await _upgradeToReferenceCurrencySchema(db);
    }

    // v26 was used by feat/reference-currency-pricing; this migration is v27.
    if (oldVersion < 27 && newVersion >= 27) {
      // 1. Products barcode cleanup & unique index
      if (await tableExists('products')) {
        await db.execute(
          "UPDATE products SET barcode = NULL WHERE barcode IS NOT NULL AND TRIM(barcode) = ''",
        );

        final dupBarcodes = await db.rawQuery('''
          SELECT barcode, COUNT(*) AS cnt
          FROM products
          WHERE barcode IS NOT NULL AND barcode != ''
          GROUP BY barcode
          HAVING cnt > 1
        ''');

        for (final row in dupBarcodes) {
          final bc = row['barcode'] as String;
          final prodRows = await db.query(
            'products',
            columns: ['id'],
            where: 'barcode = ?',
            whereArgs: [bc],
            orderBy: 'id ASC',
          );
          for (int i = 1; i < prodRows.length; i++) {
            final pId = prodRows[i]['id'] as int;
            final newBc = '${bc}_dup_$pId';
            await db.update(
              'products',
              {'barcode': newBc},
              where: 'id = ?',
              whereArgs: [pId],
            );
            await db.insert('audit_log', {
              'action': 'migration_v27_resolve_duplicate_barcode',
              'entity_type': 'product',
              'entity_id': pId,
              'details': 'Renamed duplicate barcode "$bc" to "$newBc"',
              'timestamp': DateTime.now().toIso8601String(),
            });
          }
        }

        await db.execute('DROP INDEX IF EXISTS idx_products_barcode');
        await db.execute(
          "CREATE UNIQUE INDEX IF NOT EXISTS idx_products_barcode_unique ON products(barcode) WHERE barcode IS NOT NULL AND barcode != ''",
        );
      }

      // 2. Documents (type, document_number) cleanup & unique index
      if (await tableExists('documents')) {
        final dupDocNums = await db.rawQuery('''
          SELECT type, document_number, COUNT(*) AS cnt
          FROM documents
          GROUP BY type, document_number
          HAVING cnt > 1
        ''');

        for (final row in dupDocNums) {
          final dType = row['type'] as String;
          final dNum = row['document_number'] as String;
          final docRows = await db.query(
            'documents',
            columns: ['id'],
            where: 'type = ? AND document_number = ?',
            whereArgs: [dType, dNum],
            orderBy: 'id ASC',
          );
          for (int i = 1; i < docRows.length; i++) {
            final dId = docRows[i]['id'] as int;
            final newDNum = '${dNum}_dup_$dId';
            await db.update(
              'documents',
              {'document_number': newDNum},
              where: 'id = ?',
              whereArgs: [dId],
            );
            await db.insert('audit_log', {
              'action': 'migration_v27_resolve_duplicate_document_number',
              'entity_type': 'document',
              'entity_id': dId,
              'details':
                  'Renamed duplicate document number "$dNum" to "$newDNum" for type "$dType"',
              'timestamp': DateTime.now().toIso8601String(),
            });
          }
        }

        await db.execute(
          'CREATE UNIQUE INDEX IF NOT EXISTS idx_documents_type_docnum_unique ON documents(type, document_number)',
        );
      }
    }

    if (oldVersion < 28 && newVersion >= 28) {
      await _upgradeToReferenceCurrencySchema(db);
    }

    if (oldVersion < 29 && newVersion >= 29) {
      await AccessDao.upgradeToSchemaV29(db);
    }

    if (oldVersion < 30 && newVersion >= 30) {
      await AccessDao.upgradeToSchemaV30(db);
    }

    if (oldVersion < 31 && newVersion >= 31) {
      if (!await columnExists('products', 'image_path')) {
        await db.execute('ALTER TABLE products ADD COLUMN image_path TEXT');
      }
    }

    if (oldVersion < 32 && newVersion >= 32) {
      await _upgradeToDigitalSealsSchema(db);
    }

    if (oldVersion < 33 && newVersion >= 33) {
      await _upgradeToProductImageBasenameSchema(db);
    }

    if (oldVersion < 34 && newVersion >= 34) {
      await _upgradeToCustomerDepositsAccountSchema(db);
    }

    if (oldVersion < 35 && newVersion >= 35) {
      await ensureSettlementKindMarker(db);
    }

    if (oldVersion < 36 && newVersion >= 36) {
      await ensureProvisionalUnitCostColumn(db);
    }

    if (oldVersion < 37 && newVersion >= 37) {
      await ensureRoundingDifferenceAccount(db);
    }

    if (oldVersion < 38 && newVersion >= 38) {
      await ensureReferenceColumns(db);
    }

    if (oldVersion < 39 && newVersion >= 39) {
      await ensureReturnLinkColumns(db);
      await ensureReturnPermissions(db);
    }

    if (oldVersion < 40 && newVersion >= 40) {
      await ensureCreditLimitColumn(db);
    }

    if (oldVersion < 41 && newVersion >= 41) {
      await ensureExpenseCategories(db);
    }

    if (oldVersion < 42 && newVersion >= 42) {
      await ensureDepositReversalColumn(db);
    }

    if (oldVersion < 43 && newVersion >= 43) {
      await ensureCashShifts(db);
    }

    if (oldVersion < 44 && newVersion >= 44) {
      await ensureStocktakeApprovalColumns(db);
    }

    if (oldVersion < 45 && newVersion >= 45) {
      await ensureDepositReversalIndex(db);
      await ensureStage2Permissions(db);
    }

    if (oldVersion < 46 && newVersion >= 46) {
      await ensureInstallments(db);
      await grantPermissionLike(
        db,
        PermissionRegistry.installmentsManage,
        PermissionRegistry.salesApplyDeposit,
      );
    }

    if (oldVersion < 47 && newVersion >= 47) {
      await ensurePriceHistory(db);
    }

    if (oldVersion < 48 && newVersion >= 48) {
      await ensureCheques(db);
      await grantPermissionLike(
        db,
        PermissionRegistry.chequesManage,
        PermissionRegistry.vouchersCreate,
      );
    }

    if (oldVersion < 49 && newVersion >= 49) {
      await ensureStage2ReviewSchema(db);
    }

    if (oldVersion < 50 && newVersion >= 50) {
      await ensureChartOfAccounts(db);
    }

    if (oldVersion < 51 && newVersion >= 51) {
      // S3-02: least privilege - only holders of the period lock (the
      // accounting administrators) receive chart management.
      await grantPermissionLike(
        db,
        PermissionRegistry.accountsManage,
        PermissionRegistry.accountingPeriodLock,
      );
    }

    if (oldVersion < 52 && newVersion >= 52) {
      await ensurePaymentMethodAccounts(db);
    }

    if (oldVersion < 53 && newVersion >= 53) {
      await ensureStage2R6Schema(db);
    }

    if (oldVersion < 54 && newVersion >= 54) {
      await ensureBankReconciliation(db);
      // S3-04: least privilege - chart administrators reconcile.
      await grantPermissionLike(
        db,
        PermissionRegistry.accountsReconcile,
        PermissionRegistry.accountsManage,
      );
    }

    if (oldVersion < 55 && newVersion >= 55) {
      // S3-06: no grant to existing custom roles (owner + accountant
      // template only, via AccessSeeder).
      await ensureManualJournal(db);
    }

    if (oldVersion < 56 && newVersion >= 56) {
      // S3-07: system accounts 3200/3300 + documents.equity_kind.
      await ensureChartOfAccounts(db);
      await ensureEquityKindColumn(db);
    }

    if (oldVersion < 57 && newVersion >= 57) {
      // S3-08: manual_journal_entries.kind ('opening') + least-privilege
      // grant to roles that can close accounting periods.
      await ensureManualJournal(db);
      await grantPermissionLike(
        db,
        PermissionRegistry.accountsOpeningBalances,
        PermissionRegistry.accountingPeriodLock,
      );
    }

    if (oldVersion < 58 && newVersion >= 58) {
      // S3-09: system account 3400 retained earnings + year-end permission
      // for roles that can close accounting periods.
      await ensureChartOfAccounts(db);
      await grantPermissionLike(
        db,
        PermissionRegistry.accountingYearEnd,
        PermissionRegistry.accountingPeriodLock,
      );
    }

    if (oldVersion < 59 && newVersion >= 59) {
      // S3-12: fixed assets + accounts 1500/1590/6300; least privilege
      // grant to roles that may post manual journal entries.
      await ensureFixedAssets(db);
      await grantPermissionLike(
        db,
        PermissionRegistry.assetsManage,
        PermissionRegistry.journalManual,
      );
    }

    if (oldVersion < 60 && newVersion >= 60) {
      // S3-13: budgets; editors = chart administrators.
      await ensureBudgets(db);
      await grantPermissionLike(
        db,
        PermissionRegistry.budgetsManage,
        PermissionRegistry.accountsManage,
      );
    }
  }

  /// S2-R6: an active installment plan splits the invoice balance at plan
  /// time; changing the total would make the
  /// derived "paid" amounts wrong. Refused until the plan is cancelled.
  Future<void> _assertNoInstallmentPlanTotalChange(
    DatabaseExecutor txn,
    Document doc,
  ) async {
    if (doc.id == null) return;
    final t = await txn.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='installment_plans'",
    );
    if (t.isEmpty) return;
    final plan = await txn.rawQuery(
      "SELECT 1 FROM installment_plans WHERE document_id = ? AND status = 'active' LIMIT 1",
      [doc.id],
    );
    if (plan.isEmpty) return;
    final old = await txn.query(
      'documents',
      columns: ['total', 'currency_code', 'status'],
      where: 'id = ?',
      whereArgs: [doc.id],
    );
    if (old.isEmpty) return;
    final digits = Currency.decimalDigitsForCode(
      old.first['currency_code'] as String?,
    );
    final oldTotal = MoneyUtils.toMinorUnits(
      (old.first['total'] as num?)?.toDouble() ?? 0,
      digits,
    );
    if (oldTotal != MoneyUtils.toMinorUnits(doc.total, digits)) {
      throw const InstallmentException(InstallmentException.planBlocksEdit);
    }
  }

  /// S2-R6: re-stamps a payment row's recorded_at (amount edited in place).
  /// S3-R1 (P2): re-stamps a draft's `recorded_at` when it is issued.
  static Future<void> _restampDocumentTxn(DatabaseExecutor txn, int id) async {
    final cols = await txn.rawQuery('PRAGMA table_info(documents)');
    if (!cols.any((c) => c['name'] == 'recorded_at')) return;
    await txn.rawUpdate(
      'UPDATE documents SET recorded_at = $recordedAtNowSql WHERE id = ?',
      [id],
    );
  }

  static Future<void> _restampPaymentTxn(DatabaseExecutor txn, int id) async {
    final cols = await txn.rawQuery('PRAGMA table_info(document_payments)');
    if (!cols.any((c) => c['name'] == 'recorded_at')) return;
    await txn.rawUpdate(
      'UPDATE document_payments SET recorded_at = $recordedAtNowSql '
      'WHERE id = ?',
      [id],
    );
  }

  /// S2-R6 (additive, idempotent):
  /// - `cash_shifts.opened_recorded_at` / `closed_recorded_at`: shift
  ///   window bounds on the same SQLite clock as the `recorded_at` stamps
  ///   (Dart's local time and SQLite 'localtime' can differ on Android).
  /// - price history of `average_cost`: only explicit changes (a writer set
  ///   the history context); automatic average-cost moves on every
  ///   purchase/stock movement are no longer logged (table growth).
  static Future<void> ensureStage2R6Schema(DatabaseExecutor db) async {
    final cs = await db.rawQuery('PRAGMA table_info(cash_shifts)');
    if (cs.isNotEmpty) {
      for (final c in const ['opened_recorded_at', 'closed_recorded_at']) {
        if (!cs.any((r) => r['name'] == c)) {
          await db.execute('ALTER TABLE cash_shifts ADD COLUMN $c TEXT');
        }
      }
    }
    final ph = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='price_history'",
    );
    if (ph.isNotEmpty) await ensurePriceHistory(db);
  }

  /// S3-04: bank/wallet reconciliation. Additive and idempotent; never
  /// touches the journal:
  /// - `reconciliation_sessions`: one statement per account and date
  ///   (opening/closing statement balance in minor units, frozen book and
  ///   cleared figures at finalize). At most one open session per account.
  /// - `reconciliation_statement_lines`: statement lines typed or imported.
  /// - `reconciliation_items`: book transactions ticked as cleared, keyed
  ///   by a stable transaction key; unique per account (an item clears once).
  static Future<void> ensureBankReconciliation(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS reconciliation_sessions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        account_code TEXT NOT NULL,
        statement_date TEXT NOT NULL,
        opening_balance_minor INTEGER NOT NULL DEFAULT 0,
        statement_balance_minor INTEGER NOT NULL,
        status TEXT NOT NULL DEFAULT 'open',
        book_balance_minor INTEGER,
        cleared_balance_minor INTEGER,
        difference_minor INTEGER,
        created_at TEXT NOT NULL,
        created_by TEXT,
        finalized_at TEXT,
        finalized_by TEXT
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_reconciliation_one_open '
      "ON reconciliation_sessions(account_code) WHERE status = 'open'",
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS reconciliation_statement_lines (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        session_id INTEGER NOT NULL,
        line_date TEXT NOT NULL,
        amount_minor INTEGER NOT NULL,
        reference TEXT,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_reconciliation_lines_session '
      'ON reconciliation_statement_lines(session_id)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS reconciliation_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        session_id INTEGER NOT NULL,
        account_code TEXT NOT NULL,
        item_key TEXT NOT NULL,
        item_date TEXT NOT NULL,
        amount_minor INTEGER NOT NULL,
        created_at TEXT NOT NULL,
        created_by TEXT
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_reconciliation_items_key '
      'ON reconciliation_items(account_code, item_key)',
    );
  }

  /// S3-07: `documents.equity_kind` ('drawing' on a standalone expense
  /// voucher = Dr 3200 owner drawings; 'contribution' on a standalone
  /// receipt = Cr 3300 owner contributions). Additive, idempotent.
  static Future<void> ensureEquityKindColumn(DatabaseExecutor db) async {
    final cols = await db.rawQuery('PRAGMA table_info(documents)');
    if (cols.isNotEmpty && !cols.any((c) => c['name'] == 'equity_kind')) {
      await db.execute('ALTER TABLE documents ADD COLUMN equity_kind TEXT');
    }
  }

  /// S3-06: manual journal entries. The source of truth (like documents for
  /// the other entries): the derived ledger and the backfill rebuild the
  /// journal entry (`source_type = 'manual'`, `source_id` = id) from these
  /// rows, so a rebuild never loses them. Append-only: a correction is a
  /// new row with `reverses_manual_id` (lines flipped, original date).
  static Future<void> ensureManualJournal(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS manual_journal_entries (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entry_date TEXT NOT NULL,
        memo TEXT NOT NULL,
        reverses_manual_id INTEGER,
        journal_entry_id INTEGER,
        created_at TEXT NOT NULL,
        created_by TEXT,
        kind TEXT
      )
    ''');
    // S3-08: kind = 'opening' for opening-balance entries (cash/bank).
    final cols = await db.rawQuery('PRAGMA table_info(manual_journal_entries)');
    if (!cols.any((c) => c['name'] == 'kind')) {
      await db.execute(
        'ALTER TABLE manual_journal_entries ADD COLUMN kind TEXT',
      );
    }
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_manual_journal_reverses '
      'ON manual_journal_entries(reverses_manual_id) '
      'WHERE reverses_manual_id IS NOT NULL',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS manual_journal_lines (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        manual_entry_id INTEGER NOT NULL,
        account_code TEXT NOT NULL,
        debit_minor INTEGER NOT NULL DEFAULT 0,
        credit_minor INTEGER NOT NULL DEFAULT 0,
        contact_id INTEGER
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_manual_journal_lines_entry '
      'ON manual_journal_lines(manual_entry_id)',
    );
  }

  /// Wall-clock stamp in the exact format of the `recorded_at` triggers
  /// (S2-R5), so mapping changes compare with document stamps as text.
  static const String recordedAtNowSql =
      "strftime('%Y-%m-%dT%H:%M:%f', 'now', 'localtime')";

  /// S3-03: account per payment method. Additive and idempotent:
  /// - `payment_method_account_history` (append-only in practice): each
  ///   change of a method's money account, effective for documents whose
  ///   `recorded_at` is at or after `effective_at`. Empty = legacy rule
  ///   (cash -> 1110, others -> 1120), so old data and figures are unchanged.
  /// - `payment_methods.account_code`: the account currently in force (for
  ///   display), always re-synced from the history (latest row) or the
  ///   legacy default, also after a restore.
  static Future<void> ensurePaymentMethodAccounts(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS payment_method_account_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        method_key TEXT NOT NULL,
        account_code TEXT NOT NULL,
        effective_at TEXT NOT NULL,
        changed_by TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_pm_account_history '
      'ON payment_method_account_history(method_key, effective_at)',
    );
    final cols = await db.rawQuery('PRAGMA table_info(payment_methods)');
    if (cols.isEmpty) return;
    if (!cols.any((c) => c['name'] == 'account_code')) {
      await db.execute(
        'ALTER TABLE payment_methods ADD COLUMN account_code TEXT',
      );
    }
    await db.rawUpdate(
      '''
      UPDATE payment_methods SET account_code = COALESCE(
        (SELECT h.account_code FROM payment_method_account_history h
         WHERE h.method_key = payment_methods.key
         ORDER BY h.effective_at DESC, h.id DESC LIMIT 1),
        CASE WHEN key = 'cash' THEN ? ELSE ? END)
    ''',
      [Accounts.cash.code, Accounts.bank.code],
    );
  }

  /// S3-01: table-driven chart of accounts. Additive and idempotent:
  /// `accounts.parent` + `accounts.is_active` (default 1), every system
  /// account of [Accounts.all] present (INSERT OR IGNORE, names never
  /// overwritten) and flagged `is_system = 1`. User rows are untouched.
  /// Skipped when the table does not exist.
  static Future<void> ensureChartOfAccounts(DatabaseExecutor db) async {
    final cols = await db.rawQuery('PRAGMA table_info(accounts)');
    if (cols.isEmpty) return;
    if (!cols.any((c) => c['name'] == 'parent')) {
      await db.execute('ALTER TABLE accounts ADD COLUMN parent TEXT');
    }
    if (!cols.any((c) => c['name'] == 'is_active')) {
      await db.execute(
        'ALTER TABLE accounts ADD COLUMN is_active INTEGER NOT NULL DEFAULT 1',
      );
    }
    // S3-R2: system codes added after users could create their own accounts
    // (S3-02) never take over a user's existing row: it keeps its name,
    // user status and active flag; the clash is recorded for diagnostics.
    const lateSystemCodes = {'3200', '3300', '3400'};
    final clashes = [
      for (final r in await db.query(
        'accounts',
        columns: ['code'],
        where:
            'is_system = 0 AND code IN '
            '(${lateSystemCodes.map((c) => "'$c'").join(',')})',
      ))
        r['code'] as String,
    ];
    if (clashes.isNotEmpty &&
        (await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' "
          "AND name='app_settings'",
        )).isNotEmpty) {
      await db.insert('app_settings', {
        'key': 'system_account_conflicts',
        'value': clashes.join(','),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await seedAccounts(db);
    for (final a in Accounts.all) {
      // Every constant must exist even if the named seed list lags behind.
      await db.insert('accounts', {
        'code': a.code,
        'name_ar': a.code,
        'name_en': a.code,
        'type': a.type.name,
        'normal_side': a.debitNormal ? 'debit' : 'credit',
        'is_system': 1,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    final codes = Accounts.all
        .where((a) => !clashes.contains(a.code))
        .map((a) => "'${a.code}'")
        .join(',');
    await db.rawUpdate(
      'UPDATE accounts SET is_system = 1, is_active = 1 '
      'WHERE code IN ($codes) AND (is_system != 1 OR is_active != 1)',
    );
  }

  /// S2-R5 (additive, idempotent):
  /// - `recorded_at` on documents and document_payments, stamped with the
  ///   wall-clock insert time by AFTER INSERT triggers (every writer), so
  ///   cash shifts count money by when it was recorded, not by the business
  ///   date (back-dated vouchers/edits). Existing rows stay NULL (shift
  ///   window falls back to the business date).
  /// - `stocktake_items.counted_by` (who entered each count).
  /// - index on documents(date) for date-range scans (alerts, reports).
  static Future<void> ensureStage2ReviewSchema(DatabaseExecutor db) async {
    for (final t in const ['documents', 'document_payments']) {
      final cols = await db.rawQuery('PRAGMA table_info($t)');
      if (cols.isEmpty) continue;
      if (!cols.any((c) => c['name'] == 'recorded_at')) {
        await db.execute('ALTER TABLE $t ADD COLUMN recorded_at TEXT');
      }
      await db.execute('''
        CREATE TRIGGER IF NOT EXISTS trg_${t}_recorded_at
        AFTER INSERT ON $t
        WHEN NEW.recorded_at IS NULL
        BEGIN
          UPDATE $t SET recorded_at = strftime('%Y-%m-%dT%H:%M:%f', 'now', 'localtime')
          WHERE id = NEW.id;
        END
      ''');
    }
    final st = await db.rawQuery('PRAGMA table_info(stocktake_items)');
    if (st.isNotEmpty && !st.any((c) => c['name'] == 'counted_by')) {
      await db.execute(
        'ALTER TABLE stocktake_items ADD COLUMN counted_by TEXT',
      );
    }
    final d = await db.rawQuery('PRAGMA table_info(documents)');
    if (d.isNotEmpty) {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_documents_date ON documents(date)',
      );
    }
  }

  /// S2-14: post-dated cheques register. Registering a cheque writes no
  /// money; clearing records a normal payment (receipt / voucher via
  /// [recordPaymentInTxn] or FIFO) and stores its document ids. No FOREIGN
  /// KEY clauses (restore inserts rows in id order). Idempotent.
  static Future<void> ensureCheques(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS cheques (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        direction TEXT NOT NULL,
        contact_id INTEGER NOT NULL,
        cheque_number TEXT NOT NULL,
        bank_name TEXT,
        amount REAL NOT NULL,
        due_date TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending',
        document_id INTEGER,
        notes TEXT,
        payment_document_ids TEXT,
        created_at TEXT NOT NULL,
        created_by TEXT,
        cleared_at TEXT,
        cleared_by TEXT,
        bounced_at TEXT,
        bounced_by TEXT,
        cancelled_at TEXT,
        cancelled_by TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_cheques_status_due '
      'ON cheques(status, due_date)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_cheques_contact ON cheques(contact_id)',
    );
  }

  /// Product columns tracked by `price_history` (S2-13).
  static const List<String> priceHistoryFields = [
    'sale_price',
    'purchase_price',
    'wholesale_price',
    'average_cost',
  ];

  /// S2-13: append-only `price_history` written by AFTER UPDATE triggers on
  /// `products` (one row per changed tracked column, same transaction as
  /// the change, whatever code path made it). `price_history_context`
  /// (single row id=1) carries source/reason/user set by the writer
  /// (`PriceHistoryService.withContext`). UPDATE on history is refused;
  /// DELETE only while the context source is 'restore'. Idempotent; only
  /// columns present on this DB get a trigger.
  static Future<void> ensurePriceHistory(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS price_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER NOT NULL,
        field TEXT NOT NULL,
        old_value REAL,
        new_value REAL,
        changed_at TEXT NOT NULL,
        source TEXT,
        reason TEXT,
        user_id TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_price_history_product '
      'ON price_history(product_id, id)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS price_history_context (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        source TEXT,
        reason TEXT,
        user_id TEXT
      )
    ''');
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_price_history_no_update
      BEFORE UPDATE ON price_history
      BEGIN
        SELECT RAISE(ABORT, 'price_history is append-only');
      END
    ''');
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_price_history_no_delete
      BEFORE DELETE ON price_history
      WHEN COALESCE((SELECT source FROM price_history_context WHERE id = 1), '') != 'restore'
      BEGIN
        SELECT RAISE(ABORT, 'price_history is append-only');
      END
    ''');
    final cols = await db.rawQuery('PRAGMA table_info(products)');
    // S2-R6: average cost moves automatically on every purchase; only log it
    // when a writer set the context (manual edit, bulk, undo, rates).
    await db.execute(
      'DROP TRIGGER IF EXISTS trg_products_history_average_cost',
    );
    for (final f in priceHistoryFields) {
      if (!cols.any((c) => c['name'] == f)) continue;
      final name = f == 'average_cost'
          ? 'trg_products_history_average_cost_explicit'
          : 'trg_products_history_$f';
      final explicitOnly = f == 'average_cost'
          ? 'AND (SELECT source FROM price_history_context WHERE id = 1) IS NOT NULL'
          : '';
      await db.execute('''
        CREATE TRIGGER IF NOT EXISTS $name
        AFTER UPDATE OF $f ON products
        WHEN OLD.$f IS NOT NEW.$f
          AND COALESCE((SELECT source FROM price_history_context WHERE id = 1), '') != 'restore'
          $explicitOnly
        BEGIN
          INSERT INTO price_history
            (product_id, field, old_value, new_value, changed_at, source, reason, user_id)
          VALUES (
            NEW.id, '$f', OLD.$f, NEW.$f, strftime('%Y-%m-%dT%H:%M:%f', 'now', 'localtime'),
            (SELECT source FROM price_history_context WHERE id = 1),
            (SELECT reason FROM price_history_context WHERE id = 1),
            (SELECT user_id FROM price_history_context WHERE id = 1)
          );
        END
      ''');
    }
  }

  /// Grants [newKey] once to every role holding [sourceKey] and copies user
  /// overrides of [sourceKey] (same effect) to [newKey], so existing custom
  /// roles and per-user grants/denials keep equivalent authority. Run from a
  /// versioned migration only (not on open) so later revocations stick.
  static Future<void> grantPermissionLike(
    DatabaseExecutor db,
    String newKey,
    String sourceKey,
  ) async {
    Future<bool> has(String t) async => (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
      [t],
    )).isNotEmpty;
    if (await has('role_permissions')) {
      await db.rawInsert(
        '''
        INSERT OR IGNORE INTO role_permissions (role_id, permission_key)
        SELECT DISTINCT role_id, ? FROM role_permissions WHERE permission_key = ?
        ''',
        [newKey, sourceKey],
      );
    }
    if (await has('user_permission_overrides')) {
      await db.rawInsert(
        '''
        INSERT OR IGNORE INTO user_permission_overrides (user_id, permission_key, effect)
        SELECT DISTINCT user_id, ?, effect FROM user_permission_overrides
        WHERE permission_key = ?
        ''',
        [newKey, sourceKey],
      );
    }
  }

  /// S2-12: installment plans on credit invoices. A plan covers the open
  /// balance of the invoice when it was created (`total_amount`); what is
  /// paid on each installment is derived from the invoice's remaining
  /// balance (oldest first), never stored. At most one active plan per
  /// invoice (partial unique index). No FOREIGN KEY clauses (restore inserts
  /// rows in id order). Idempotent.
  static Future<void> ensureInstallments(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS installment_plans (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        document_id INTEGER NOT NULL,
        contact_id INTEGER,
        total_amount REAL NOT NULL,
        installment_count INTEGER NOT NULL,
        frequency TEXT NOT NULL DEFAULT 'monthly',
        first_due_date TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'active',
        note TEXT,
        created_at TEXT NOT NULL,
        created_by TEXT,
        cancelled_at TEXT,
        cancelled_by TEXT
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_installment_plans_one_active '
      "ON installment_plans(document_id) WHERE status = 'active'",
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS installments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        plan_id INTEGER NOT NULL,
        seq INTEGER NOT NULL,
        due_date TEXT NOT NULL,
        amount REAL NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending'
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_installments_plan_seq '
      'ON installments(plan_id, seq)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_installments_due ON installments(due_date)',
    );
  }

  /// S2-R4: index on `document_payments.reverses_payment_id` (deposit
  /// reversal lookups). Idempotent.
  static Future<void> ensureDepositReversalIndex(DatabaseExecutor db) async {
    final cols = await db.rawQuery('PRAGMA table_info(document_payments)');
    if (!cols.any((c) => c['name'] == 'reverses_payment_id')) return;
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_document_payments_reverses '
      'ON document_payments(reverses_payment_id)',
    );
  }

  /// S2-R4: grants the permissions added in S2-04..S2-08 to existing roles
  /// holding the matching older permission (template roles are seeded only
  /// on fresh installs). Runs once at v45 so later revocations stick.
  /// Mapping mirrors the templates: refund -> apply deposit (accountant,
  /// manager), sales.delete -> credit override and contacts.delete -> set
  /// credit limit (manager), vouchers.create -> expense categories,
  /// sales.create -> open/close shift, reports.view_financials -> all shifts.
  static Future<void> ensureStage2Permissions(DatabaseExecutor db) async {
    // S2-R5: least privilege. Only mappings where the old permission already
    // implies the same authority; user overrides are copied too. Sensitive
    // extras (credit-limit override, expense categories) are not granted
    // automatically any more: owners assign them explicitly. DBs already
    // past v45 keep what they received (revoking could remove deliberate
    // assignments).
    const grants = [
      (PermissionRegistry.salesApplyDeposit, PermissionRegistry.salesRefund),
      (
        PermissionRegistry.contactsSetCreditLimit,
        PermissionRegistry.contactsDelete,
      ),
      (PermissionRegistry.shiftsOpen, PermissionRegistry.salesCreate),
      (PermissionRegistry.shiftsClose, PermissionRegistry.salesCreate),
      (
        PermissionRegistry.shiftsViewAll,
        PermissionRegistry.reportsViewFinancials,
      ),
    ];
    for (final g in grants) {
      await grantPermissionLike(db, g.$1, g.$2);
    }
  }

  /// S2-09: additive maker/checker columns on `stocktake_sessions`
  /// (`submitted_by/at`, `approved_by/at`). Status 'submitted' is a new
  /// value, no DDL. Idempotent; skipped when the table does not exist.
  static Future<void> ensureStocktakeApprovalColumns(
    DatabaseExecutor db,
  ) async {
    final cols = await db.rawQuery('PRAGMA table_info(stocktake_sessions)');
    if (cols.isEmpty) return;
    for (final c in const [
      'submitted_by',
      'submitted_at',
      'approved_by',
      'approved_at',
    ]) {
      if (!cols.any((x) => x['name'] == c)) {
        await db.execute('ALTER TABLE stocktake_sessions ADD COLUMN $c TEXT');
      }
    }
  }

  /// S2-08: cashier shifts (`cash_shifts`) and the additive
  /// `documents.shift_id` (set on POS sales only while `require_open_shift`
  /// is on). One open shift per user is enforced by a partial unique index.
  /// Reporting only, no journal posting. Idempotent.
  static Future<void> ensureCashShifts(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS cash_shifts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        opened_by TEXT NOT NULL,
        opened_by_name TEXT,
        opened_at TEXT NOT NULL,
        opening_cash REAL NOT NULL DEFAULT 0,
        closed_at TEXT,
        closed_by TEXT,
        counted_cash REAL,
        expected_cash REAL,
        difference REAL,
        note TEXT,
        origin_device_id TEXT
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_cash_shifts_one_open '
      'ON cash_shifts(opened_by) WHERE closed_at IS NULL',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_cash_shifts_opened_at '
      'ON cash_shifts(opened_at)',
    );
    final cols = await db.rawQuery('PRAGMA table_info(documents)');
    if (cols.isNotEmpty && !cols.any((c) => c['name'] == 'shift_id')) {
      await db.execute('ALTER TABLE documents ADD COLUMN shift_id INTEGER');
    }
  }

  /// S2-06: additive nullable `document_payments.reverses_payment_id`
  /// linking a `deposit_reversal` row to the `deposit_applied` row it
  /// cancels. No FOREIGN KEY (restores insert rows in id order). Idempotent.
  static Future<void> ensureDepositReversalColumn(DatabaseExecutor db) async {
    final cols = await db.rawQuery('PRAGMA table_info(document_payments)');
    if (cols.isEmpty) return;
    if (!cols.any((c) => c['name'] == 'reverses_payment_id')) {
      await db.execute(
        'ALTER TABLE document_payments ADD COLUMN reverses_payment_id INTEGER',
      );
    }
  }

  /// S2-05: expense categories (seeded AR+EN defaults, user-addable) and the
  /// additive `documents.category_id`. Reporting only: journal posting of
  /// expense vouchers is unchanged (6100). Idempotent.
  static Future<void> ensureExpenseCategories(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS expense_categories (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        code TEXT UNIQUE,
        name_ar TEXT NOT NULL,
        name_en TEXT NOT NULL,
        is_active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT
      )
    ''');
    const seeds = [
      ('rent', 'إيجار', 'Rent'),
      ('salaries', 'رواتب وأجور', 'Salaries & wages'),
      ('utilities', 'كهرباء ومياه', 'Utilities'),
      ('transport', 'نقل ومواصلات', 'Transport'),
      ('communication', 'اتصالات وإنترنت', 'Phone & internet'),
      ('maintenance', 'صيانة', 'Maintenance'),
      ('supplies', 'مستلزمات ومكتبية', 'Supplies'),
      ('other', 'مصروفات أخرى', 'Other expenses'),
    ];
    for (final s in seeds) {
      await db.rawInsert(
        'INSERT OR IGNORE INTO expense_categories (code, name_ar, name_en) '
        'VALUES (?, ?, ?)',
        [s.$1, s.$2, s.$3],
      );
    }
    final cols = await db.rawQuery('PRAGMA table_info(documents)');
    if (cols.isNotEmpty && !cols.any((c) => c['name'] == 'category_id')) {
      await db.execute('ALTER TABLE documents ADD COLUMN category_id INTEGER');
    }
  }

  /// S2-04: additive nullable `contacts.credit_limit` (NULL = no limit).
  /// Idempotent; existing contacts keep no limit.
  static Future<void> ensureCreditLimitColumn(DatabaseExecutor db) async {
    final cols = await db.rawQuery('PRAGMA table_info(contacts)');
    if (cols.isEmpty) return;
    if (!cols.any((c) => c['name'] == 'credit_limit')) {
      await db.execute('ALTER TABLE contacts ADD COLUMN credit_limit REAL');
    }
  }

  /// S2-01: additive links from a return to its original document and line.
  /// No FOREIGN KEY clause (restores insert rows in id order without
  /// remapping). Idempotent.
  static Future<void> ensureReturnLinkColumns(DatabaseExecutor db) async {
    const columns = {
      'documents': 'original_document_id',
      'document_items': 'original_item_id',
    };
    for (final e in columns.entries) {
      final cols = await db.rawQuery('PRAGMA table_info(${e.key})');
      if (cols.isEmpty) continue;
      if (!cols.any((c) => c['name'] == e.value)) {
        await db.execute('ALTER TABLE ${e.key} ADD COLUMN ${e.value} INTEGER');
      }
      if (e.key == 'documents') {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_documents_original ON documents(original_document_id)',
        );
      }
    }
  }

  /// S2-01: grants the new return permissions to every role that already
  /// holds the matching cancel permission (a return is a partial reversal),
  /// so existing custom roles keep equivalent authority. Idempotent.
  static Future<void> ensureReturnPermissions(DatabaseExecutor db) async {
    final t = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='role_permissions'",
    );
    if (t.isEmpty) return;
    const grants = {
      PermissionRegistry.salesReturn: PermissionRegistry.salesCancel,
      PermissionRegistry.purchasesReturn: PermissionRegistry.purchasesCancel,
    };
    for (final g in grants.entries) {
      await db.rawInsert(
        '''
        INSERT OR IGNORE INTO role_permissions (role_id, permission_key)
        SELECT role_id, ? FROM role_permissions WHERE permission_key = ?
        ''',
        [g.key, g.value],
      );
    }
  }

  /// S1-16: additive payment/receipt reference number columns. Idempotent.
  static Future<void> ensureReferenceColumns(DatabaseExecutor db) async {
    for (final table in ['document_payments', 'documents']) {
      final cols = await db.rawQuery('PRAGMA table_info($table)');
      if (cols.isEmpty) continue;
      if (!cols.any((c) => c['name'] == 'reference')) {
        await db.execute('ALTER TABLE $table ADD COLUMN reference TEXT');
      }
    }
  }

  /// S1-12: system account 5900 receiving explicit rounding differences.
  /// Additive and idempotent (INSERT OR IGNORE).
  static Future<void> ensureRoundingDifferenceAccount(
    DatabaseExecutor db,
  ) async {
    final t = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='accounts'",
    );
    if (t.isEmpty) return;
    await db.insert('accounts', {
      'code': '5900',
      'name_ar': 'فروقات التقريب',
      'name_en': 'Rounding differences',
      'type': 'expense',
      'normal_side': 'debit',
      'is_system': 1,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  /// S1-09/S1-10: additive column holding the estimated unit cost of lines
  /// sold beyond stock. Idempotent.
  static Future<void> ensureProvisionalUnitCostColumn(
    DatabaseExecutor db,
  ) async {
    final cols = await db.rawQuery('PRAGMA table_info(document_items)');
    if (cols.isEmpty) return;
    if (!cols.any((c) => c['name'] == 'provisional_unit_cost')) {
      await db.execute(
        'ALTER TABLE document_items ADD COLUMN provisional_unit_cost REAL',
      );
    }
  }

  /// S1-07: durable marker distinguishing upfront settlement journal entries
  /// (keyed by document id) from standalone payment entries (keyed by payment
  /// row id). Additive column + idempotent backfill; safe to call repeatedly
  /// (also on every open and after a restore of an older backup).
  static Future<void> ensureSettlementKindMarker(DatabaseExecutor db) async {
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='journal_entries'",
    );
    if (tables.isEmpty) return;
    final cols = await db.rawQuery('PRAGMA table_info(journal_entries)');
    if (!cols.any((c) => c['name'] == 'settlement_kind')) {
      await db.execute(
        'ALTER TABLE journal_entries ADD COLUMN settlement_kind TEXT',
      );
    }
    // Reversal entries inherit the kind of the entry they reverse.
    await db.rawUpdate('''
      UPDATE journal_entries SET settlement_kind = 'upfront'
      WHERE settlement_kind IS NULL AND source_type = 'payment'
        AND (origin = 'legacy_backfill' OR memo LIKE 'Settlement for %')
    ''');
    await db.rawUpdate('''
      UPDATE journal_entries SET settlement_kind = 'standalone'
      WHERE settlement_kind IS NULL AND source_type = 'payment'
        AND memo LIKE 'Payment on %'
    ''');
    await db.rawUpdate('''
      UPDATE journal_entries SET settlement_kind = (
        SELECT o.settlement_kind FROM journal_entries o
        WHERE o.id = journal_entries.reverses_entry_id)
      WHERE settlement_kind IS NULL AND reverses_entry_id IS NOT NULL
        AND source_type = 'payment'
    ''');
  }

  static Future<void> _upgradeToCustomerDepositsAccountSchema(
    DatabaseExecutor db,
  ) async {
    await db.insert('accounts', {
      'code': '2130',
      'name_ar': 'دفعات مقدمة من العملاء',
      'name_en': 'Customer deposits',
      'type': 'liability',
      'normal_side': 'credit',
      'is_system': 1,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  static Future<void> _upgradeToProductImageBasenameSchema(
    DatabaseExecutor db,
  ) async {
    final rows = await db.rawQuery(
      "SELECT id, image_path FROM products WHERE image_path IS NOT NULL AND image_path != ''",
    );
    for (final row in rows) {
      final id = row['id'];
      final rawPath = row['image_path'] as String?;
      if (rawPath != null &&
          (rawPath.contains('/') || rawPath.contains(r'\'))) {
        final filename = basename(rawPath);
        await db.rawUpdate('UPDATE products SET image_path = ? WHERE id = ?', [
          filename,
          id,
        ]);
      }
    }
  }

  static Future<void> _createDigitalSealsTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS digital_assets (
        id TEXT PRIMARY KEY,
        business_id INTEGER NOT NULL,
        type TEXT NOT NULL,
        filename TEXT NOT NULL,
        format TEXT NOT NULL,
        width INTEGER NOT NULL,
        height INTEGER NOT NULL,
        bytes_length INTEGER NOT NULL,
        created_at TEXT NOT NULL,
        is_deleted INTEGER NOT NULL DEFAULT 0,
        FOREIGN KEY (business_id) REFERENCES businesses (id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_digital_assets_business ON digital_assets(business_id)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS business_seal_configs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER NOT NULL,
        seal_type TEXT NOT NULL,
        asset_id TEXT,
        is_enabled INTEGER NOT NULL DEFAULT 0,
        start_ratio REAL NOT NULL,
        top_ratio REAL NOT NULL,
        width_ratio REAL NOT NULL,
        aspect_ratio REAL NOT NULL DEFAULT 1.0,
        opacity REAL NOT NULL,
        page_rule TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        UNIQUE(business_id, seal_type),
        FOREIGN KEY (business_id) REFERENCES businesses (id),
        FOREIGN KEY (asset_id) REFERENCES digital_assets (id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_business_seal_configs_business ON business_seal_configs(business_id)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS document_seal_snapshots (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        document_id INTEGER NOT NULL UNIQUE,
        business_id INTEGER NOT NULL,
        snapshot_data TEXT NOT NULL,
        created_at TEXT NOT NULL,
        FOREIGN KEY (document_id) REFERENCES documents (id) ON DELETE CASCADE,
        FOREIGN KEY (business_id) REFERENCES businesses (id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_document_seal_snapshots_doc ON document_seal_snapshots(document_id)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS document_seal_snapshot_assets (
        snapshot_id INTEGER NOT NULL,
        asset_id TEXT NOT NULL,
        PRIMARY KEY (snapshot_id, asset_id),
        FOREIGN KEY (snapshot_id) REFERENCES document_seal_snapshots (id) ON DELETE CASCADE,
        FOREIGN KEY (asset_id) REFERENCES digital_assets (id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_snapshot_assets_asset ON document_seal_snapshot_assets(asset_id)',
    );
  }

  static Future<void> _upgradeToDigitalSealsSchema(DatabaseExecutor db) async {
    await _createDigitalSealsTables(db);
  }

  static Future<void> _upgradeToReferenceCurrencySchema(
    DatabaseExecutor db,
  ) async {
    Future<bool> columnExists(String table, String column) async {
      final columns = await db.rawQuery('PRAGMA table_info($table)');
      return columns.any((c) => c['name'] == column);
    }

    Future<bool> tableExists(String table) async {
      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name = ?",
        [table],
      );
      return tables.isNotEmpty;
    }

    if (await tableExists('products')) {
      if (!await columnExists('products', 'price_currency')) {
        await db.execute('ALTER TABLE products ADD COLUMN price_currency TEXT');
      }
      if (!await columnExists('products', 'reference_sale_price')) {
        await db.execute(
          'ALTER TABLE products ADD COLUMN reference_sale_price REAL',
        );
      }
      if (!await columnExists('products', 'reference_wholesale_price')) {
        await db.execute(
          'ALTER TABLE products ADD COLUMN reference_wholesale_price REAL',
        );
      }
      if (!await columnExists('products', 'reference_purchase_price')) {
        await db.execute(
          'ALTER TABLE products ADD COLUMN reference_purchase_price REAL',
        );
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_products_price_currency ON products(price_currency)',
      );
    }

    if (await tableExists('product_units')) {
      if (!await columnExists('product_units', 'reference_sale_price')) {
        await db.execute(
          'ALTER TABLE product_units ADD COLUMN reference_sale_price REAL',
        );
      }
      if (!await columnExists('product_units', 'reference_wholesale_price')) {
        await db.execute(
          'ALTER TABLE product_units ADD COLUMN reference_wholesale_price REAL',
        );
      }
      if (!await columnExists('product_units', 'reference_currency')) {
        await db.execute(
          'ALTER TABLE product_units ADD COLUMN reference_currency TEXT',
        );
      }
    }

    if (!await tableExists('exchange_rates')) {
      await db.execute('''
        CREATE TABLE exchange_rates (
          code TEXT PRIMARY KEY,
          name_ar TEXT NOT NULL,
          name_en TEXT,
          symbol TEXT NOT NULL,
          rate REAL NOT NULL,
          is_active INTEGER NOT NULL DEFAULT 1,
          is_custom INTEGER NOT NULL DEFAULT 0,
          updated_at TEXT NOT NULL
        )
      ''');
    }
  }

  static Future<void> backfillCurrencyLockIfNeeded(DatabaseExecutor db) async {
    final bRows = await db.rawQuery(
      'SELECT id, currency_locked_at FROM businesses LIMIT 1',
    );
    if (bRows.isEmpty) return;
    if (bRows.first['currency_locked_at'] != null) return;

    final docRows = await db.rawQuery(
      "SELECT 1 FROM documents WHERE status != '${DocumentStatus.draft}' LIMIT 1",
    );
    final payRows = await db.rawQuery(
      'SELECT 1 FROM document_payments LIMIT 1',
    );
    final smRows = await db.rawQuery(
      'SELECT 1 FROM stock_movements WHERE quantity != 0 LIMIT 1',
    );

    if (docRows.isNotEmpty || payRows.isNotEmpty || smRows.isNotEmpty) {
      final now = DateTime.now().toIso8601String();
      await db.rawUpdate(
        'UPDATE businesses SET currency_locked_at = ? WHERE currency_locked_at IS NULL',
        [now],
      );
    }
  }

  /// S3-12: fixed-asset system accounts (seeded in the `accounts` table,
  /// not in `Accounts.all`): 1500 fixed assets, 1590 accumulated
  /// depreciation (contra asset), 6300 depreciation expense.
  static const List<Map<String, Object>> fixedAssetAccountSeeds = [
    {
      'code': '1500',
      'name_ar': 'الأصول الثابتة',
      'name_en': 'Fixed assets',
      'type': 'asset',
      'normal_side': 'debit',
    },
    {
      'code': '1590',
      'name_ar': 'مجمع الإهلاك',
      'name_en': 'Accumulated depreciation',
      'type': 'asset',
      'normal_side': 'credit',
    },
    {
      'code': '6300',
      'name_ar': 'مصروف الإهلاك',
      'name_en': 'Depreciation expense',
      'type': 'expense',
      'normal_side': 'debit',
    },
  ];

  /// S3-12: fixed assets (additive, idempotent).
  /// - `fixed_assets`: register (cost/salvage in minor units, straight-line
  ///   life in months, account codes, status active/disposed/voided, the
  ///   manual journal entries that posted it).
  /// - `fixed_asset_depreciation`: one row per asset and month (`YYYY-MM`,
  ///   unique), pointing at its manual journal entry (NULL when the month's
  ///   share rounds to zero minor units).
  /// - accounts 1500/1590/6300 (INSERT OR IGNORE: an existing row with that
  ///   code is kept untouched, D-S3-R2).
  /// Journal entries are manual entries (`kind 'asset_*'`), so the derived
  /// ledger / backfill / rebuild include them like any manual entry.
  static Future<void> ensureFixedAssets(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS fixed_assets (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        acquisition_date TEXT NOT NULL,
        cost_minor INTEGER NOT NULL,
        salvage_minor INTEGER NOT NULL DEFAULT 0,
        useful_life_months INTEGER NOT NULL,
        method TEXT NOT NULL DEFAULT 'straight_line',
        asset_account TEXT NOT NULL DEFAULT '1500',
        accumulated_account TEXT NOT NULL DEFAULT '1590',
        expense_account TEXT NOT NULL DEFAULT '6300',
        funding_account TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'active',
        purchase_manual_id INTEGER,
        disposal_date TEXT,
        disposal_proceeds_minor INTEGER,
        disposal_account TEXT,
        disposal_manual_id INTEGER,
        void_manual_id INTEGER,
        notes TEXT,
        created_at TEXT NOT NULL,
        created_by TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS fixed_asset_depreciation (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        asset_id INTEGER NOT NULL,
        period TEXT NOT NULL,
        amount_minor INTEGER NOT NULL,
        entry_date TEXT NOT NULL,
        manual_entry_id INTEGER,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_fixed_asset_dep_period '
      'ON fixed_asset_depreciation(asset_id, period)',
    );
    final acc = await db.rawQuery('PRAGMA table_info(accounts)');
    if (acc.isEmpty) return;
    for (final a in fixedAssetAccountSeeds) {
      await db.insert('accounts', {
        ...a,
        'is_system': 1,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    // S3-R2 rule: a user's own row with one of these codes is kept as is.
  }

  /// S3-13: yearly budget per revenue/expense account and month (planning
  /// data, never posted; additive, idempotent).
  static Future<void> ensureBudgets(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS budget_lines (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        year INTEGER NOT NULL,
        account_code TEXT NOT NULL,
        month INTEGER NOT NULL,
        amount_minor INTEGER NOT NULL,
        updated_at TEXT,
        updated_by TEXT
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_budget_lines_key '
      'ON budget_lines(year, account_code, month)',
    );
  }

  /// Seeds standard 13-account chart into accounts table if not already present.
  static Future<void> seedAccounts(DatabaseExecutor db) async {
    const systemAccounts = [
      {
        'code': '1110',
        'name_ar': 'الصندوق (النقدية)',
        'name_en': 'Cash on hand',
        'type': 'asset',
        'normal_side': 'debit',
        'is_system': 1,
      },
      {
        'code': '1120',
        'name_ar': 'البنوك والمحافظ الإلكترونية',
        'name_en': 'Bank & e-wallets',
        'type': 'asset',
        'normal_side': 'debit',
        'is_system': 1,
      },
      {
        'code': '1130',
        'name_ar': 'العملاء (ذمم مدينة)',
        'name_en': 'Accounts receivable',
        'type': 'asset',
        'normal_side': 'debit',
        'is_system': 1,
      },
      {
        'code': '1140',
        'name_ar': 'المخزون',
        'name_en': 'Inventory',
        'type': 'asset',
        'normal_side': 'debit',
        'is_system': 1,
      },
      {
        'code': '1150',
        'name_ar': 'ضريبة مستردة (مدخلات)',
        'name_en': 'Tax receivable (input)',
        'type': 'asset',
        'normal_side': 'debit',
        'is_system': 1,
      },
      {
        'code': '2110',
        'name_ar': 'الموردون (ذمم دائنة)',
        'name_en': 'Accounts payable',
        'type': 'liability',
        'normal_side': 'credit',
        'is_system': 1,
      },
      {
        'code': '2120',
        'name_ar': 'ضريبة مستحقة (مخرجات)',
        'name_en': 'Tax payable (output)',
        'type': 'liability',
        'normal_side': 'credit',
        'is_system': 1,
      },
      {
        'code': '2130',
        'name_ar': 'دفعات مقدمة من العملاء',
        'name_en': 'Customer deposits',
        'type': 'liability',
        'normal_side': 'credit',
        'is_system': 1,
      },
      {
        'code': '3100',
        'name_ar': 'رأس المال / أرصدة افتتاحية',
        'name_en': 'Opening balance equity',
        'type': 'equity',
        'normal_side': 'credit',
        'is_system': 1,
      },
      {
        'code': '3200',
        'name_ar': 'مسحوبات المالك',
        'name_en': 'Owner drawings',
        'type': 'equity',
        'normal_side': 'credit',
        'is_system': 1,
      },
      {
        'code': '3300',
        'name_ar': 'مساهمات رأس المال',
        'name_en': 'Capital contributions',
        'type': 'equity',
        'normal_side': 'credit',
        'is_system': 1,
      },
      {
        'code': '3400',
        'name_ar': 'الأرباح المحتجزة',
        'name_en': 'Retained earnings',
        'type': 'equity',
        'normal_side': 'credit',
        'is_system': 1,
      },
      {
        'code': '4100',
        'name_ar': 'إيرادات المبيعات',
        'name_en': 'Sales revenue',
        'type': 'revenue',
        'normal_side': 'credit',
        'is_system': 1,
      },
      {
        'code': '4900',
        'name_ar': 'إيرادات أخرى',
        'name_en': 'Other income',
        'type': 'revenue',
        'normal_side': 'credit',
        'is_system': 1,
      },
      {
        'code': '5100',
        'name_ar': 'تكلفة البضاعة المباعة',
        'name_en': 'Cost of goods sold',
        'type': 'expense',
        'normal_side': 'debit',
        'is_system': 1,
      },
      {
        'code': '5200',
        'name_ar': 'عجز وتسويات المخزون',
        'name_en': 'Inventory adjustments',
        'type': 'expense',
        'normal_side': 'debit',
        'is_system': 1,
      },
      {
        'code': '6100',
        'name_ar': 'المصروفات التشغيلية',
        'name_en': 'Operating expenses',
        'type': 'expense',
        'normal_side': 'debit',
        'is_system': 1,
      },
      {
        'code': '5900',
        'name_ar': 'فروقات التقريب',
        'name_en': 'Rounding differences',
        'type': 'expense',
        'normal_side': 'debit',
        'is_system': 1,
      },
    ];

    for (final acc in systemAccounts) {
      await db.insert(
        'accounts',
        acc,
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
  }

  /// Seeds default app settings into app_settings table if not already present.
  static Future<void> seedDefaultSettings(DatabaseExecutor db) async {
    const defaults = {
      'journal_shadow_write': 'true',
      'journal_reports_enabled': 'false',
    };
    for (final entry in defaults.entries) {
      await db.insert('app_settings', {
        'key': entry.key,
        'value': entry.value,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
  }

  /// Retrieves a value from app_settings by key.
  Future<String?> getSetting(String key, {DatabaseExecutor? txn}) async {
    final exec = txn ?? (await database);
    final rows = await exec.query(
      'app_settings',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['value'] as String?;
  }

  /// Inserts or updates a value in app_settings.
  Future<void> setSetting(
    String key,
    String? value, {
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? (await database);
    await exec.insert('app_settings', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Flag indicating whether shadow posting to the journal is active (default true).
  Future<bool> isJournalShadowWriteEnabled({DatabaseExecutor? txn}) async {
    final val = await getSetting('journal_shadow_write', txn: txn);
    return val == null || val.toLowerCase() == 'true';
  }

  /// Flag indicating whether reporting displays persisted journal data (default false).
  Future<bool> isJournalReportsEnabled({DatabaseExecutor? txn}) async {
    final val = await getSetting('journal_reports_enabled', txn: txn);
    return val != null && val.toLowerCase() == 'true';
  }

  /// Returns the period lock cutoff date, if any.
  Future<DateTime?> getBooksClosedThrough({DatabaseExecutor? txn}) async {
    final val = await getSetting('books_closed_through', txn: txn);
    if (val == null || val.isEmpty) return null;
    return DateTime.tryParse(val);
  }

  /// Sets or clears the period lock cutoff date.
  Future<void> setBooksClosedThrough(
    DateTime? date, {
    DatabaseExecutor? txn,
  }) async {
    AccessGuard.require(PermissionRegistry.accountingPeriodLock);
    Future<void> apply(DatabaseExecutor exec) async {
      final oldValue = await getSetting('books_closed_through', txn: exec);
      final newValue = date?.toIso8601String().substring(0, 10);
      await setSetting('books_closed_through', newValue, txn: exec);
      // S1-03: every change of the lock is audited atomically with the change.
      await logAuditEvent(
        'period_lock_changed',
        entityType: 'accounting_period',
        details: jsonEncode({'old': oldValue, 'new': newValue}),
        txn: exec,
      );
    }

    if (txn != null) {
      await apply(txn);
    } else {
      final db = await database;
      await db.transaction(apply);
    }
  }

  /// Checks if a given transaction date is closed by the period lock.
  Future<bool> isPeriodClosed(DateTime date, {DatabaseExecutor? txn}) async {
    final lockDate = await getBooksClosedThrough(txn: txn);
    if (lockDate == null) return false;
    final entryDay = DateTime(date.year, date.month, date.day);
    final lockDay = DateTime(lockDate.year, lockDate.month, lockDate.day);
    return !entryDay.isAfter(lockDay);
  }

  /// Asserts that a transaction date is open. Throws [StateError] if closed.
  Future<void> assertPeriodOpen(DateTime date, {DatabaseExecutor? txn}) async {
    if (await isPeriodClosed(date, txn: txn)) {
      final lockDate = await getBooksClosedThrough(txn: txn);
      final dateStr = lockDate != null
          ? '${lockDate.year.toString().padLeft(4, '0')}-${lockDate.month.toString().padLeft(2, '0')}-${lockDate.day.toString().padLeft(2, '0')}'
          : '';
      throw StateError('Accounting period is closed through $dateStr');
    }
  }

  static Future<void> _lockCurrencyTxn(DatabaseExecutor txn) async {
    final now = DateTime.now().toIso8601String();
    await txn.rawUpdate(
      'UPDATE businesses SET currency_locked_at = ? WHERE currency_locked_at IS NULL',
      [now],
    );
  }

  /// Trims a user-typed reference number; blank becomes null.
  static String? normalizeReference(String? value) {
    final v = value?.trim();
    return (v == null || v.isEmpty) ? null : v;
  }

  static Future<int> _insertDocumentPaymentTxn(
    DatabaseExecutor txn,
    Map<String, Object?> values,
  ) async {
    final copy = Map<String, Object?>.from(values);
    copy['created_by'] ??= AccessContext.currentUserId;
    copy['origin_device_id'] ??= AccessContext.currentDeviceId;
    final id = await txn.insert('document_payments', copy);
    final amount = (values['amount'] as num?)?.toDouble() ?? 0.0;
    if (amount > 0) {
      await _lockCurrencyTxn(txn);
    }
    return id;
  }

  static Future<bool> _isCurrencyLockedTxn(
    DatabaseExecutor txn,
    Business business,
  ) async {
    if (business.isCurrencyLocked) return true;

    final docRows = await txn.rawQuery(
      "SELECT 1 FROM documents WHERE status != '${DocumentStatus.draft}' LIMIT 1",
    );
    if (docRows.isNotEmpty) return true;

    final payRows = await txn.rawQuery(
      'SELECT 1 FROM document_payments LIMIT 1',
    );
    if (payRows.isNotEmpty) return true;

    final smRows = await txn.rawQuery(
      'SELECT 1 FROM stock_movements WHERE quantity != 0 LIMIT 1',
    );
    return smRows.isNotEmpty;
  }

  static Future<void> _reconcileLegacyOpeningStock(DatabaseExecutor db) async {
    final columns = await db.rawQuery('PRAGMA table_info(products)');
    final hasCreatedAt = columns.any((c) => c['name'] == 'created_at');
    final createdAtCol = hasCreatedAt ? 'p.created_at' : 'NULL AS created_at';
    final productsWithMissingOpening = await db.rawQuery('''
      SELECT p.id, p.stock_quantity, $createdAtCol
      FROM products p
      LEFT JOIN stock_movements sm ON sm.product_id = p.id
      WHERE (p.type = 'product' OR p.type IS NULL)
        AND p.stock_quantity > 0.0001
        AND sm.id IS NULL
    ''');

    if (productsWithMissingOpening.isEmpty) return;

    for (final row in productsWithMissingOpening) {
      final pid = row['id'] as int;
      final qty = (row['stock_quantity'] as num).toDouble();
      final createdAtStr = row['created_at'] as String?;

      // Query earliest finalized inventory-affecting document (invoice or purchase).
      // Drafts, quotations, vouchers, and cancelled documents never affect stock.
      final productDocRows = await db.rawQuery(
        '''
        SELECT MIN(d.date) AS min_date
        FROM document_items di
        JOIN documents d ON d.id = di.document_id
        WHERE di.product_id = ?
          AND d.type IN ('invoice', 'purchase')
          AND d.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
      ''',
        [pid],
      );
      final productEarliestDocStr = productDocRows.isNotEmpty
          ? productDocRows.first['min_date'] as String?
          : null;

      final String movementDate;
      if (productEarliestDocStr != null && productEarliestDocStr.isNotEmpty) {
        // Document exists. Determine same-day or preceding calendar date:
        final docDatePart = productEarliestDocStr.length >= 10
            ? productEarliestDocStr.substring(0, 10)
            : productEarliestDocStr;
        final createdDatePart =
            (createdAtStr != null && createdAtStr.length >= 10)
            ? createdAtStr.substring(0, 10)
            : null;

        if (createdDatePart != null &&
            createdDatePart.compareTo(docDatePart) < 0) {
          // Authentic catalog creation date occurred on a calendar day before first transaction.
          movementDate = createdAtStr!;
        } else {
          // Opening stock belongs to the earliest document's calendar day.
          // Anchor to T00:00:00.000 on that same day, preserving timezone suffix.
          movementDate = _startOfCalendarDay(productEarliestDocStr);
        }
      } else if (createdAtStr != null && createdAtStr.isNotEmpty) {
        // Authentic catalog creation date exists with zero conflicting documents.
        movementDate = createdAtStr;
      } else {
        // No defensible historical date exists (NULL created_at and zero finalized documents).
        // Defer reconciliation for this product: preserve stock_quantity and unknown cost
        // without fabricating timestamps or substituting Unix epoch / migration time.
        continue;
      }

      await db.insert('stock_movements', {
        'product_id': pid,
        'type': StockMovement.typeOpening,
        'quantity': qty,
        'reference_document_id': null,
        'date': movementDate,
        'notes': 'Legacy opening stock reconciliation',
        'unit_cost': null,
        'total_cost': null,
        'cost_status': StockMovement.costStatusUnknown,
        'provenance': 'migration_legacy_opening',
      });
    }
  }

  /// Formats the start of the calendar day (T00:00:00.000) for a given ISO date string,
  /// preserving any explicit trailing timezone suffix ('Z', '+HH:MM', '-HH:MM').
  static String _startOfCalendarDay(String dateStr) {
    final trimmed = dateStr.trim();
    final tIdx = trimmed.indexOf('T');
    if (tIdx < 0) {
      return '${trimmed}T00:00:00.000';
    }
    final datePart = trimmed.substring(0, tIdx);
    final timeAndZone = trimmed.substring(tIdx + 1);

    String tzSuffix = '';
    if (timeAndZone.endsWith('Z')) {
      tzSuffix = 'Z';
    } else {
      final plusIdx = timeAndZone.indexOf('+');
      final minusIdx = timeAndZone.lastIndexOf('-');
      if (plusIdx >= 0) {
        tzSuffix = timeAndZone.substring(plusIdx);
      } else if (minusIdx >= 0) {
        tzSuffix = timeAndZone.substring(minusIdx);
      }
    }
    return '${datePart}T00:00:00.000$tzSuffix';
  }

  Future<void> _migrateLegacyCosting(DatabaseExecutor db) async {
    // Idempotency note: All UPDATE statements use WHERE guards that exclude
    // rows already repaired (cost_status != 'unknown' OR unit_cost IS NOT NULL),
    // so running this migration twice is safe.

    // 1. Reconstruct purchase movements from linked purchase document items.
    //    Only update rows that still have no cost recorded (idempotent).
    final purchaseMovements = await db.rawQuery('''
      SELECT sm.id AS movement_id, sm.product_id, sm.quantity, sm.reference_document_id,
             di.price AS item_price
      FROM stock_movements sm
      INNER JOIN documents d ON d.id = sm.reference_document_id AND d.type = 'purchase'
      INNER JOIN document_items di ON di.document_id = d.id AND di.product_id = sm.product_id
      WHERE sm.type = 'purchase' AND sm.reference_document_id IS NOT NULL
        AND (sm.unit_cost IS NULL OR sm.cost_status = '${StockMovement.costStatusUnknown}')
    ''');

    for (final pm in purchaseMovements) {
      final mid = pm['movement_id'] as int;
      final price = (pm['item_price'] as num?)?.toDouble() ?? 0.0;
      final qty = (pm['quantity'] as num?)?.toDouble() ?? 0.0;
      if (price > 0) {
        await db.update(
          'stock_movements',
          {
            'unit_cost': price,
            'total_cost': qty * price,
            'cost_status': StockMovement.costStatusReconstructed,
            'provenance': 'purchase_document_item',
          },
          where: 'id = ?',
          whereArgs: [mid],
        );
      }
    }

    // 2. Reconstruct purchase document_items cost fields (idempotent: only
    //    update rows where unit_cost is still null).
    await db.rawUpdate('''
      UPDATE document_items
      SET unit_cost = price, total_cost = quantity * price
      WHERE document_id IN (SELECT id FROM documents WHERE type = 'purchase')
        AND unit_cost IS NULL
    ''');

    // 3. Mark opening movements without cost basis as unknown (idempotent).
    await db.rawUpdate('''
      UPDATE stock_movements
      SET cost_status = '${StockMovement.costStatusUnknown}', provenance = 'legacy_opening'
      WHERE type = '${StockMovement.typeOpening}' AND (cost_status = 'unknown' OR cost_status IS NULL)
        AND unit_cost IS NULL
    ''');

    // 4. Mark legacy sale and cancellation movements as unknown (idempotent).
    await db.rawUpdate('''
      UPDATE stock_movements
      SET cost_status = '${StockMovement.costStatusUnknown}', provenance = 'legacy_sale'
      WHERE type = '${StockMovement.typeSale}' AND (cost_status = 'unknown' OR cost_status IS NULL)
        AND unit_cost IS NULL
    ''');
    await db.rawUpdate('''
      UPDATE stock_movements
      SET cost_status = '${StockMovement.costStatusUnknown}', provenance = 'legacy_cancellation'
      WHERE type = '${StockMovement.typeCancellation}' AND (cost_status = 'unknown' OR cost_status IS NULL)
        AND unit_cost IS NULL
    ''');

    // 5. Products: reconstruct current average cost for products with demonstrably
    // clean, solvent history. Otherwise, leave or mark as unknown.
    final products = await db.query(
      'products',
      columns: ['id', 'stock_quantity'],
    );
    for (final p in products) {
      final pid = p['id'] as int;
      final stock = (p['stock_quantity'] as num?)?.toDouble() ?? 0.0;
      if (stock <= 0) continue;

      final reconstructedAvg = await _reconstructProductCostBasis(
        db,
        pid,
        stock,
      );
      if (reconstructedAvg != null) {
        await db.update(
          'products',
          {
            'average_cost': reconstructedAvg,
            'cost_status': Product.costStatusKnown,
          },
          where: 'id = ?',
          whereArgs: [pid],
        );
      } else {
        await db.update(
          'products',
          {'average_cost': null, 'cost_status': Product.costStatusUnknown},
          where: 'id = ?',
          whereArgs: [pid],
        );
      }
    }

    // Historical invoice document_items repair is handled exclusively by
    // _repairInvoiceItemCosts in the v17 migration branch. This prevents legacy
    // step 6 from prematurely populating invoice costs with catalog averages
    // during a direct v14-to-v17 upgrade.
  }

  /// Safely replays stock movements for a product to compute its perpetual
  /// moving weighted-average cost.
  ///
  /// Invariants:
  /// 1. Replays costs only when the complete movement history is demonstrably clean,
  ///    solvent, and reconciles with physical stock.
  /// 2. If any movement has missing or unknown cost, returns null (indeterminate).
  ///    Zero-cost (0.0) is accepted ONLY when explicitly marked with cost_status='known'.
  ///    Negative costs are rejected.
  /// 3. If running stock drops below zero at any point, returns null (overselling / date ambiguity).
  /// 4. If purchase cancellation makes valuation negative (prevVal < removedCost), returns null (insolvent).
  /// 5. For sale cancellations (mQty > 0), preserves current runtime behavior (restores quantity
  ///    without applying an unverified weighted-average return policy).
  /// 6. If final replayed stock differs from physical stock_quantity, returns null (unexplained discrepancy).
  static Future<double?> _reconstructProductCostBasis(
    DatabaseExecutor db,
    int productId,
    double currentStock,
  ) async {
    if (currentStock <= 0) return null;

    final invalidOrUnknownCount =
        Sqflite.firstIntValue(
          await db.rawQuery(
            '''
      SELECT COUNT(*) FROM stock_movements
      WHERE product_id = ?
        AND (
          cost_status = '${StockMovement.costStatusUnknown}'
          OR cost_status IS NULL
          OR unit_cost IS NULL
          OR unit_cost < 0
          OR (unit_cost = 0 AND cost_status != '${StockMovement.costStatusKnown}')
        )
    ''',
            [productId],
          ),
        ) ??
        0;

    if (invalidOrUnknownCount > 0) return null;

    final movements = await db.rawQuery(
      '''
      SELECT id, type, quantity, unit_cost, total_cost, cost_status
      FROM stock_movements
      WHERE product_id = ?
      ORDER BY date ASC, id ASC
    ''',
      [productId],
    );

    if (movements.isEmpty) return null;

    // Temporal ordering invariant: verify movement IDs are monotonically
    // non-decreasing across the date-ordered sequence.
    // If an entry created later in real time (higher id) has an earlier date
    // than a previously created entry, a backdated insertion occurred and
    // chronological consistency cannot be proven unambiguously.
    int? prevId;
    for (final m in movements) {
      final mId = m['id'] as int;
      if (prevId != null && mId < prevId) {
        return null; // Ambiguous historical execution order: reject replay.
      }
      prevId = mId;
    }

    double runningStock = 0.0;
    double? runningAvg;

    for (final m in movements) {
      final mType = m['type'] as String;
      final mQty = (m['quantity'] as num).toDouble();
      final mCost = (m['unit_cost'] as num?)?.toDouble();
      final tCost = (m['total_cost'] as num?)?.toDouble();

      if (mType == StockMovement.typePurchase ||
          (mType == StockMovement.typeOpening && mQty > 0) ||
          (mType == StockMovement.typeAdjustment && mQty > 0)) {
        if (mCost == null || mCost < 0) return null;
        runningAvg = InventoryCostingService.calculateNewWeightedAverage(
          currentStock: runningStock,
          currentAvgCost: runningAvg,
          incomingQty: mQty,
          incomingUnitCost: mCost,
        );
        runningStock += mQty;
      } else if (mType == StockMovement.typeSale ||
          (mType == StockMovement.typeAdjustment && mQty < 0)) {
        runningStock += mQty; // mQty is negative
        if (runningStock < -0.0001) {
          // Historical negative stock: timeline is ambiguous or oversold
          return null;
        }
        if (runningStock.abs() <= 0.0001) {
          runningStock = 0.0;
          runningAvg = null;
        }
      } else if (mType == StockMovement.typeCancellation) {
        if (mQty > 0) {
          // Sale cancellation: restore quantity without applying a new return policy
          runningStock += mQty;
        } else if (mQty < 0) {
          // Purchase cancellation / reversal
          final removedQty = -mQty;
          final removedCost = tCost != null
              ? tCost.abs()
              : (removedQty * (mCost ?? 0.0));
          final newStock = runningStock - removedQty;
          if (newStock < -0.0001) {
            return null;
          }
          if (newStock.abs() <= 0.0001) {
            runningStock = 0.0;
            runningAvg = null;
          } else {
            final prevVal = runningStock * (runningAvg ?? 0.0);
            if (prevVal - removedCost < -0.001) {
              // Insolvent valuation: subsequent transactions consumed the purchase value
              return null;
            }
            final remainVal = (prevVal - removedCost).clamp(
              0.0,
              double.infinity,
            );
            runningAvg = remainVal / newStock;
            runningStock = newStock;
          }
        }
      } else {
        // Unknown movement type
        return null;
      }
    }

    // Final reconciliation check: movement net sum must explain physical stock
    if ((runningStock - currentStock).abs() > 0.01) {
      return null;
    }
    if (runningAvg == null || runningAvg < 0) {
      return null;
    }

    return runningAvg;
  }

  /// Migration v20: Narrow, fail-safe repair of historical product average_cost.
  ///
  /// Targets candidate products with evidence of legacy migration defects:
  /// - Products with cancellations, adjustments, or legacy opening stock (from v18 or pre-v15).
  /// - Products with average_cost populated despite having unknown-cost movements.
  ///
  /// Invariants:
  /// - Replays only when temporal monotonicity and solvent history are proven.
  /// - If reconstruction fails due to temporal ambiguity, preserves existing live-maintained cost.
  /// - Sets average_cost = NULL and cost_status = 'unknown' ONLY when concrete evidence
  ///   of a defect exists (e.g. populated average_cost with unknown-cost movements).
  /// - Preserves physical stock_quantity.
  /// - Does NOT modify movements, documents, document_items, or document_payments.
  static Future<void> _repairLegacyCostingReplay(DatabaseExecutor db) async {
    final candidateProducts = await db.rawQuery('''
      SELECT p.id, p.stock_quantity, p.average_cost, p.cost_status,
        CASE WHEN EXISTS (
          SELECT 1 FROM stock_movements sm_unk
          WHERE sm_unk.product_id = p.id
            AND (
              sm_unk.cost_status = '${StockMovement.costStatusUnknown}'
              OR sm_unk.cost_status IS NULL
              OR sm_unk.unit_cost IS NULL
              OR sm_unk.unit_cost < 0
              OR (sm_unk.unit_cost = 0 AND sm_unk.cost_status != '${StockMovement.costStatusKnown}')
            )
        ) THEN 1 ELSE 0 END AS has_unknown_movements
      FROM products p
      WHERE (p.type = 'product' OR p.type IS NULL)
        AND p.stock_quantity > 0.0001
        AND (
          EXISTS (
            SELECT 1 FROM stock_movements sm
            WHERE sm.product_id = p.id
              AND (
                sm.type IN ('${StockMovement.typeCancellation}', '${StockMovement.typeAdjustment}')
                OR sm.provenance IN ('legacy_opening', 'migration_legacy_opening')
              )
          )
          OR (
            p.average_cost IS NOT NULL AND EXISTS (
              SELECT 1 FROM stock_movements sm_unk
              WHERE sm_unk.product_id = p.id
                AND (
                  sm_unk.cost_status = '${StockMovement.costStatusUnknown}'
                  OR sm_unk.cost_status IS NULL
                  OR sm_unk.unit_cost IS NULL
                  OR sm_unk.unit_cost < 0
                  OR (sm_unk.unit_cost = 0 AND sm_unk.cost_status != '${StockMovement.costStatusKnown}')
                )
            )
          )
        )
    ''');

    if (candidateProducts.isEmpty) return;

    for (final cp in candidateProducts) {
      final pid = cp['id'] as int;
      final stock = (cp['stock_quantity'] as num).toDouble();
      final currentAvg = (cp['average_cost'] as num?)?.toDouble();
      final currentStatus =
          cp['cost_status'] as String? ?? Product.costStatusUnknown;
      final hasProvenDefect = (cp['has_unknown_movements'] as int? ?? 0) == 1;

      final reconstructed = await _reconstructProductCostBasis(db, pid, stock);

      if (reconstructed != null) {
        if (currentAvg == null ||
            (currentAvg - reconstructed).abs() > 0.0001 ||
            currentStatus != Product.costStatusKnown) {
          await db.update(
            'products',
            {
              'average_cost': reconstructed,
              'cost_status': Product.costStatusKnown,
            },
            where: 'id = ?',
            whereArgs: [pid],
          );
        }
      } else if (hasProvenDefect) {
        // Concrete evidence of defect (average_cost populated despite unknown movements):
        // safely mark unknown, preserving physical stock_quantity.
        if (currentAvg != null || currentStatus != Product.costStatusUnknown) {
          await db.update(
            'products',
            {'average_cost': null, 'cost_status': Product.costStatusUnknown},
            where: 'id = ?',
            whereArgs: [pid],
          );
        }
      }
      // If reconstructed == null due to temporal ambiguity without a proven defect,
      // preserve the existing live-maintained average_cost and cost_status.
    }
  }

  /// Narrowly-scoped, idempotent repair of historical invoice document_items
  /// that are still missing unit_cost / total_cost after legacy migrations.
  ///
  /// Called from the v17 migration so that:
  ///   - Users upgrading from v14 (pre-costing) receive the safe repair once.
  ///   - Users upgrading from v15/v16 receive the repair without re-running v15.
  ///
  /// Reconstruction rules (IAS 2 moving weighted average):
  ///   (a) Calculate moving weighted-average cost across all finalized purchases
  ///       strictly on or before the invoice date (date <= docDate).
  ///   (b) If an opening stock movement exists with a known unit cost on or
  ///       before docDate, it enters the pool at that known cost.
  ///   (c) If an opening stock or adjustment with UNKNOWN cost exists on or before
  ///       docDate, the true weighted average cannot be established without
  ///       guessing, so the cost remains NULL (unknown).
  ///   (d) Never use purchases dated after the invoice date.
  ///   (e) Never use today's products.average_cost as a historical fallback.
  ///
  /// Cross-table consistency:
  ///   - Repaired document_items update their corresponding sale stock_movements
  ///     by primary key ID, matching by quantity to avoid collision on multi-line
  ///     invoices referencing the same product.
  ///   - stock_movements.total_cost is computed as ABS(quantity) * unitCost.
  ///   - Existing non-NULL / known costs are never overwritten.
  static Future<void> _repairInvoiceItemCosts(DatabaseExecutor db) async {
    // Fetch uncosted invoice items (product-linked, positive quantity,
    // non-draft, non-cancelled).
    final uncostedItems = await db.rawQuery('''
      SELECT di.id AS item_id, di.product_id, di.quantity,
             d.id AS doc_id, d.date AS doc_date
      FROM document_items di
      INNER JOIN documents d ON d.id = di.document_id
      WHERE d.type = 'invoice'
        AND d.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
        AND di.product_id IS NOT NULL
        AND di.quantity > 0
        AND di.total_cost IS NULL
    ''');

    if (uncostedItems.isEmpty) return; // Nothing to repair — fast exit.

    // Audit log header (best-effort; failure must not abort the migration).
    try {
      await db.insert('audit_log', {
        'action': 'v17_costing_repair_start',
        'entity_type': 'migration',
        'entity_id': null,
        'details': 'Repairing ${uncostedItems.length} uncosted invoice item(s)',
        'timestamp': DateTime.now().toIso8601String(),
      });
    } catch (_) {}

    int repairedCount = 0;

    for (final row in uncostedItems) {
      final itemId = row['item_id'] as int;
      final productId = row['product_id'] as int;
      final docId = row['doc_id'] as int;
      final qty = (row['quantity'] as num).toDouble();
      final docDate = row['doc_date'] as String;

      double? reconstructedUnitCost;

      // 1. Check if any incoming stock movement with unknown cost occurred on or
      //    before the invoice date (e.g. uncosted legacy opening stock, uncosted
      //    adjustment, or uncosted sale cancellation return).
      //    If so, the cost basis of the inventory pool is unknown and cannot be
      //    calculated without fabrication.
      final hasUnknownIncoming =
          (Sqflite.firstIntValue(
                await db.rawQuery(
                  '''
        SELECT COUNT(*) FROM stock_movements
        WHERE product_id = ?
          AND quantity > 0
          AND type IN ('${StockMovement.typeOpening}', '${StockMovement.typeAdjustment}', '${StockMovement.typeCancellation}')
          AND (cost_status = '${StockMovement.costStatusUnknown}' OR cost_status IS NULL OR unit_cost IS NULL OR unit_cost < 0 OR (unit_cost = 0 AND cost_status != '${StockMovement.costStatusKnown}'))
          AND date <= ?
      ''',
                  [productId, docDate],
                ),
              ) ??
              0) >
          0;

      if (!hasUnknownIncoming) {
        // 2. Query all finalized purchases strictly on or before docDate in chronological order.
        final purchasesBefore = await db.rawQuery(
          '''
          SELECT di_p.quantity, di_p.price AS unit_cost, d_p.date AS doc_date
          FROM document_items di_p
          INNER JOIN documents d_p ON d_p.id = di_p.document_id
          WHERE d_p.type = 'purchase'
            AND d_p.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
            AND di_p.product_id = ?
            AND d_p.date <= ?
            AND di_p.price > 0
          ORDER BY d_p.date ASC, d_p.id ASC
        ''',
          [productId, docDate],
        );

        // 3. Query all other incoming stock movements with known unit cost on or before docDate
        //    (opening stock, positive adjustments, and positive returns/cancellations).
        final otherIncomingBefore = await db.rawQuery(
          '''
          SELECT quantity, unit_cost, date
          FROM stock_movements
          WHERE product_id = ?
            AND quantity > 0
            AND type IN ('${StockMovement.typeOpening}', '${StockMovement.typeAdjustment}', '${StockMovement.typeCancellation}')
            AND cost_status = '${StockMovement.costStatusKnown}'
            AND unit_cost IS NOT NULL
            AND unit_cost >= 0
            AND date <= ?
          ORDER BY date ASC, id ASC
        ''',
          [productId, docDate],
        );

        final allIncomingCosts = <double>[
          ...purchasesBefore.map((p) => (p['unit_cost'] as num).toDouble()),
          ...otherIncomingBefore.map((o) => (o['unit_cost'] as num).toDouble()),
        ];

        if (allIncomingCosts.isNotEmpty) {
          final firstPrice = allIncomingCosts.first;
          // Check if all incoming inventory batches on or before docDate had the identical unit price.
          // If batches had varying prices (or different adjustment / opening costs), moving weighted
          // average cannot be verified without complete chronological replay of intermediate sales
          // and stockouts. In that case, we leave reconstructedUnitCost = NULL.
          final allSamePrice = allIncomingCosts.every(
            (c) => (c - firstPrice).abs() < 0.001,
          );
          if (allSamePrice && firstPrice > 0) {
            reconstructedUnitCost = firstPrice;
          }
        }
      }

      // If no defensible historical evidence exists on or before docDate,
      // reconstructedUnitCost remains NULL. Never fall back to products.average_cost.

      if (reconstructedUnitCost != null && reconstructedUnitCost > 0) {
        // Reconcile corresponding stock_movement unambiguously:
        final itemCountForProduct =
            (Sqflite.firstIntValue(
              await db.rawQuery(
                '''
          SELECT COUNT(*) FROM document_items
          WHERE document_id = ? AND product_id = ?
        ''',
                [docId, productId],
              ),
            ) ??
            0);

        final candidateMovements = await db.rawQuery(
          '''
          SELECT id, quantity
          FROM stock_movements
          WHERE reference_document_id = ?
            AND product_id = ?
            AND type = '${StockMovement.typeSale}'
            AND (cost_status = '${StockMovement.costStatusUnknown}' OR unit_cost IS NULL)
          ORDER BY id ASC
        ''',
          [docId, productId],
        );

        int? targetMovementId;
        if (itemCountForProduct == 1 && candidateMovements.length == 1) {
          final mQty =
              ((candidateMovements.first['quantity'] as num).toDouble()).abs();
          // Unambiguous 1-to-1 match ONLY if movement quantity matches invoice line quantity
          // exactly (verifying the line was fully deducted from stock, NOT oversold).
          if ((mQty - qty).abs() < 0.001) {
            targetMovementId = candidateMovements.first['id'] as int;
          }
        } else if (itemCountForProduct > 1 && candidateMovements.isNotEmpty) {
          // Multiple invoice lines exist for this product.
          // Match ONLY if there is an exact, unique quantity match:
          // 1. Exactly one candidate movement has ABS(quantity) == qty.
          // 2. Exactly one line item for this product on this invoice has quantity == qty.
          final exactQtyMatches = candidateMovements
              .where(
                (m) =>
                    (((m['quantity'] as num).toDouble()).abs() - qty).abs() <
                    0.001,
              )
              .toList();
          final linesWithThisQty =
              (Sqflite.firstIntValue(
                await db.rawQuery(
                  '''
            SELECT COUNT(*) FROM document_items
            WHERE document_id = ? AND product_id = ? AND quantity = ?
          ''',
                  [docId, productId, qty],
                ),
              ) ??
              0);

          if (exactQtyMatches.length == 1 && linesWithThisQty == 1) {
            targetMovementId = exactQtyMatches.first['id'] as int;
          }
        }

        // Only update document_items IF a corresponding stock movement was successfully
        // and unambiguously reconciled. If stock was oversold or movement is ambiguous,
        // leave total_cost = NULL so the reporting layer treats the sale as untrusted.
        if (targetMovementId != null) {
          await db.update(
            'document_items',
            {
              'unit_cost': reconstructedUnitCost,
              'total_cost': qty * reconstructedUnitCost,
            },
            where: 'id = ? AND total_cost IS NULL',
            whereArgs: [itemId],
          );

          await db.rawUpdate(
            '''
            UPDATE stock_movements
            SET unit_cost = ?,
                total_cost = ABS(quantity) * ?,
                cost_status = '${StockMovement.costStatusReconstructed}',
                provenance = 'v17_invoice_repair'
            WHERE id = ?
              AND (cost_status = '${StockMovement.costStatusUnknown}' OR unit_cost IS NULL)
          ''',
            [reconstructedUnitCost, reconstructedUnitCost, targetMovementId],
          );

          repairedCount++;
        }
      }
      // If no dated basis found, leave total_cost = NULL (unknown — correct state).
    }

    // Audit log summary.
    try {
      await db.insert('audit_log', {
        'action': 'v17_costing_repair_complete',
        'entity_type': 'migration',
        'entity_id': null,
        'details':
            'Repaired $repairedCount of ${uncostedItems.length} item(s); '
            '${uncostedItems.length - repairedCount} remain unresolvable (unknown)',
        'timestamp': DateTime.now().toIso8601String(),
      });
    } catch (_) {}
  }

  // ========== Business ==========
  Future<int> insertBusiness(Business b) async {
    AccessGuard.require(PermissionRegistry.settingsManage);
    final db = await database;
    final map = b.toMap();
    map['updated_by'] = AccessContext.currentUserId;
    return db.insert('businesses', map);
  }

  Future<Business?> getFirstBusiness({DatabaseExecutor? txn}) async {
    final exec = txn ?? (await database);
    final maps = await exec.query('businesses', limit: 1);
    if (maps.isEmpty) return null;
    return Business.fromMap(maps.first);
  }

  Future<bool> isCurrencyLocked() async {
    final db = await database;
    final b = await getFirstBusiness();
    if (b == null) return false;
    return _isCurrencyLockedTxn(db, b);
  }

  Future<int> updateBusiness(Business b) async {
    AccessGuard.require(PermissionRegistry.settingsManage);
    final db = await database;
    return db.transaction((txn) async {
      final currentRows = await txn.query(
        'businesses',
        where: 'id = ?',
        whereArgs: [b.id],
        limit: 1,
      );
      if (currentRows.isEmpty) return 0;

      final current = Business.fromMap(currentRows.first);
      if (current.currencyCode != b.currencyCode) {
        if (await ReferencePricingDao.blocksBaseCurrencyChange(txn)) {
          throw const ReferencePricingException(
            ReferencePricingError.baseCurrencyChangeBlocked,
            'Base currency cannot be changed when exchange rates or reference products exist.',
          );
        }
        final isLocked = await _isCurrencyLockedTxn(txn, current);
        if (isLocked) {
          throw StateError(
            'Business currency is permanent and cannot be modified after '
            'financial transactions or stock movements are recorded.',
          );
        }
      }

      final map = b.toMap();
      map['updated_by'] = AccessContext.currentUserId;
      return txn.update('businesses', map, where: 'id = ?', whereArgs: [b.id]);
    });
  }

  // ========== Digital Seals (Stamps & Signatures) ==========

  Future<void> insertDigitalAsset(
    DigitalSealAsset asset, {
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? (await database);
    await exec.insert(
      'digital_assets',
      asset.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<DigitalSealAsset?> getDigitalAsset(
    String id, {
    int? businessId,
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? (await database);
    final whereClause = businessId != null
        ? 'id = ? AND business_id = ?'
        : 'id = ?';
    final whereArgs = businessId != null ? [id, businessId] : [id];
    final rows = await exec.query(
      'digital_assets',
      where: whereClause,
      whereArgs: whereArgs,
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return DigitalSealAsset.fromMap(rows.first);
  }

  Future<List<DigitalSealAsset>> getDigitalAssetsForBusiness(
    int businessId, {
    SealType? type,
    bool includeDeleted = false,
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? (await database);
    String where = 'business_id = ?';
    final args = <dynamic>[businessId];
    if (type != null) {
      where += ' AND type = ?';
      args.add(type.name);
    }
    if (!includeDeleted) {
      where += ' AND is_deleted = 0';
    }
    final rows = await exec.query(
      'digital_assets',
      where: where,
      whereArgs: args,
      orderBy: 'created_at DESC',
    );
    return rows.map((r) => DigitalSealAsset.fromMap(r)).toList();
  }

  Future<void> softDeleteDigitalAsset(
    String id, {
    required int businessId,
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? (await database);
    await exec.update(
      'digital_assets',
      {'is_deleted': 1},
      where: 'id = ? AND business_id = ?',
      whereArgs: [id, businessId],
    );
  }

  Future<DigitalSealConfig?> getBusinessSealConfig(
    int businessId,
    SealType type, {
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? (await database);
    final rows = await exec.query(
      'business_seal_configs',
      where: 'business_id = ? AND seal_type = ?',
      whereArgs: [businessId, type.name],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return DigitalSealConfig.fromMap(rows.first, type);
  }

  Future<void> saveBusinessSealConfig(
    int businessId,
    DigitalSealConfig config, {
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? (await database);
    if (config.assetId != null && config.assetId!.isNotEmpty) {
      final assetRows = await exec.query(
        'digital_assets',
        columns: ['id'],
        where: 'id = ? AND business_id = ?',
        whereArgs: [config.assetId, businessId],
        limit: 1,
      );
      if (assetRows.isEmpty) {
        throw ArgumentError(
          'Security violation: Asset (${config.assetId}) does not belong to business ($businessId).',
        );
      }
    }

    final map = config.toMap();
    map['business_id'] = businessId;
    map['updated_at'] = DateTime.now().toIso8601String();

    await exec.insert(
      'business_seal_configs',
      map,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<DocumentSealSnapshot?> getDocumentSealSnapshot(
    int documentId, {
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? (await database);
    final rows = await exec.query(
      'document_seal_snapshots',
      where: 'document_id = ?',
      whereArgs: [documentId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return DocumentSealSnapshot.fromRow(rows.first);
  }

  Future<void> captureDocumentSealSnapshotTxn(
    DatabaseExecutor txn, {
    required int documentId,
    required int businessId,
  }) async {
    final existing = await txn.query(
      'document_seal_snapshots',
      columns: ['id'],
      where: 'document_id = ?',
      whereArgs: [documentId],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      return; // Immutable: never overwrite historical snapshot
    }

    final configs = await txn.query(
      'business_seal_configs',
      where: 'business_id = ? AND is_enabled = 1 AND asset_id IS NOT NULL',
      whereArgs: [businessId],
    );

    DigitalSealConfig? stampConfig;
    DigitalSealConfig? sigConfig;
    final referencedAssetIds = <String>[];

    for (final row in configs) {
      final typeStr = row['seal_type'] as String?;
      final assetId = row['asset_id'] as String?;
      if (assetId == null || assetId.isEmpty) continue;

      final assetRows = await txn.query(
        'digital_assets',
        columns: ['id', 'width', 'height'],
        where: 'id = ? AND business_id = ?',
        whereArgs: [assetId, businessId],
        limit: 1,
      );
      if (assetRows.isEmpty) continue;

      final config = DigitalSealConfig.fromMap(row);
      if (typeStr == SealType.stamp.name) {
        stampConfig = config;
        referencedAssetIds.add(assetId);
      } else if (typeStr == SealType.signature.name) {
        sigConfig = config;
        referencedAssetIds.add(assetId);
      }
    }

    if (stampConfig == null && sigConfig == null) {
      return;
    }

    final now = DateTime.now();
    final snapshotJson = DocumentSealSnapshot.serializeData(
      businessId: businessId,
      issuedAt: now,
      stamp: stampConfig,
      signature: sigConfig,
    );

    final snapshotId = await txn.insert('document_seal_snapshots', {
      'document_id': documentId,
      'business_id': businessId,
      'snapshot_data': snapshotJson,
      'created_at': now.toIso8601String(),
    });

    for (final assetId in referencedAssetIds) {
      await txn.insert('document_seal_snapshot_assets', {
        'snapshot_id': snapshotId,
        'asset_id': assetId,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
  }

  Future<int> cleanupUnreferencedAssets({
    int? businessId,
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? (await database);
    String where = 'is_deleted = 1';
    final args = <dynamic>[];
    if (businessId != null) {
      where += ' AND business_id = ?';
      args.add(businessId);
    }

    final candidates = await exec.query(
      'digital_assets',
      columns: ['id', 'filename'],
      where: where,
      whereArgs: args.isEmpty ? null : args,
    );

    int deletedCount = 0;
    for (final c in candidates) {
      final assetId = c['id'] as String;
      final filename = c['filename'] as String;

      final configRefRows = await exec.rawQuery(
        'SELECT COUNT(*) as c FROM business_seal_configs WHERE asset_id = ?',
        [assetId],
      );
      final configRefs = Sqflite.firstIntValue(configRefRows) ?? 0;
      if (configRefs > 0) continue;

      final snapshotRefRows = await exec.rawQuery(
        'SELECT COUNT(*) as c FROM document_seal_snapshot_assets WHERE asset_id = ?',
        [assetId],
      );
      final snapshotRefs = Sqflite.firstIntValue(snapshotRefRows) ?? 0;
      if (snapshotRefs > 0) continue;

      await DigitalSealStorageService.deleteAssetFile(filename);
      await exec.delete(
        'digital_assets',
        where: 'id = ?',
        whereArgs: [assetId],
      );
      deletedCount++;
    }
    return deletedCount;
  }

  // ========== Contacts ==========
  Future<int> insertContact(Contact c) async {
    AccessGuard.require(PermissionRegistry.contactsManage);
    final db = await database;
    final now = DateTime.now().toIso8601String();
    final map = c.toMap();
    map['created_at'] ??= now;
    map['updated_at'] ??= now;
    map['created_by'] ??= AccessContext.currentUserId;
    map['updated_by'] ??= AccessContext.currentUserId;
    map['origin_device_id'] ??= AccessContext.currentDeviceId;
    return db.insert('contacts', map);
  }

  Future<int> updateContact(Contact c) async {
    AccessGuard.require(PermissionRegistry.contactsManage);
    final db = await database;
    final map = c.toMap();
    map['updated_at'] = DateTime.now().toIso8601String();
    map['updated_by'] = AccessContext.currentUserId;
    return db.update('contacts', map, where: 'id = ?', whereArgs: [c.id]);
  }

  Future<int> countContactDocuments(int id) async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM documents WHERE contact_id = ?',
      [id],
    );
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  Future<int> deleteContact(int id) async {
    AccessGuard.require(PermissionRegistry.contactsDelete);
    final db = await database;
    return db.transaction((txn) async {
      final rows = await txn.rawQuery(
        'SELECT COUNT(*) AS c FROM documents WHERE contact_id = ?',
        [id],
      );
      final count = (rows.first['c'] as num?)?.toInt() ?? 0;
      if (count > 0) {
        throw StateError('Cannot delete contact referenced in documents');
      }
      return txn.delete('contacts', where: 'id = ?', whereArgs: [id]);
    });
  }

  Future<void> setContactActive(int id, {required bool active}) async {
    AccessGuard.require(PermissionRegistry.contactsManage);
    final db = await database;
    await db.update(
      'contacts',
      {
        'active': active ? 1 : 0,
        'updated_at': DateTime.now().toIso8601String(),
        'updated_by': AccessContext.currentUserId,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<List<Contact>> getAllContacts({
    String? type,
    bool activeOnly = false,
  }) async {
    final db = await database;
    final conditions = <String>[];
    final args = <Object?>[];
    if (type != null) {
      conditions.add('type = ?');
      args.add(type);
    }
    if (activeOnly) {
      conditions.add('active = 1');
    }
    final where = conditions.isEmpty ? null : conditions.join(' AND ');
    final maps = await db.query(
      'contacts',
      where: where,
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'name',
    );
    return maps.map((e) => Contact.fromMap(e)).toList();
  }

  Future<List<Contact>> searchContacts(
    String query, {
    String? type,
    bool activeOnly = false,
  }) async {
    final db = await database;
    final normalizedQuery = ArabicSearchUtils.normalize(query);
    final normName = ArabicSearchUtils.sqlNormalize('name');
    String where = '($normName LIKE ? OR phone LIKE ?)';
    final args = ['%$normalizedQuery%', '%$normalizedQuery%'];
    if (type != null && type.isNotEmpty) {
      where += ' AND type = ?';
      args.add(type);
    }
    if (activeOnly) {
      where += ' AND active = 1';
    }
    final maps = await db.query(
      'contacts',
      where: where,
      whereArgs: args,
      orderBy: 'name',
      limit: 10,
    );
    return maps.map((e) => Contact.fromMap(e)).toList();
  }

  Future<Contact?> getContactById(int id) async {
    final db = await database;
    final maps = await db.query('contacts', where: 'id = ?', whereArgs: [id]);
    if (maps.isEmpty) return null;
    return Contact.fromMap(maps.first);
  }

  Future<double> getContactOutstanding(
    int contactId,
    String docType, {
    String? currencyCode,
  }) async {
    final db = await database;
    final where = StringBuffer(
      "contact_id = ? AND type = ? AND status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')",
    );
    final args = <Object?>[contactId, docType];
    if (currencyCode != null) {
      where.write(' AND currency_code = ?');
      args.add(currencyCode);
    }
    final rows = await db.rawQuery('''
      SELECT COALESCE(SUM(remaining), 0) AS outstanding
      FROM documents
      WHERE $where
    ''', args);
    return (rows.first['outstanding'] as num?)?.toDouble() ?? 0;
  }

  /// Returns outstanding balances grouped by currency code for a given contact and docType.
  /// Never sums amounts across distinct currencies into one nominal total.
  Future<Map<String, double>> getContactOutstandingByCurrency(
    int contactId,
    String docType,
  ) async {
    final db = await database;
    final rows = await db.rawQuery(
      '''
      SELECT currency_code, COALESCE(SUM(remaining), 0) AS outstanding
      FROM documents
      WHERE contact_id = ? AND type = ? AND status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
      GROUP BY currency_code
      HAVING outstanding > 0
    ''',
      [contactId, docType],
    );
    final map = <String, double>{};
    for (final r in rows) {
      final code = (r['currency_code'] as String?) ?? 'SDG';
      final val = (r['outstanding'] as num?)?.toDouble() ?? 0.0;
      if (val > 0) {
        map[code] = val;
      }
    }
    return map;
  }

  // ========== Expense categories (S2-05) ==========
  Future<List<Map<String, Object?>>> getExpenseCategories({
    bool activeOnly = true,
  }) async {
    final db = await database;
    return db.query(
      'expense_categories',
      where: activeOnly ? 'is_active = 1' : null,
      orderBy: 'id',
    );
  }

  /// Adds a user category. Requires `expenses.manage_categories`; audited.
  Future<int> insertExpenseCategory({
    required String nameAr,
    required String nameEn,
  }) async {
    AccessGuard.require(PermissionRegistry.expensesManageCategories);
    final ar = nameAr.trim();
    final en = nameEn.trim();
    if (ar.isEmpty && en.isEmpty) {
      throw ArgumentError('Category name is required');
    }
    final db = await database;
    return db.transaction((txn) async {
      final id = await txn.insert('expense_categories', {
        'name_ar': ar.isEmpty ? en : ar,
        'name_en': en.isEmpty ? ar : en,
        'is_active': 1,
        'created_at': DateTime.now().toIso8601String(),
      });
      await AuditService.instance.logEvent(
        txn,
        'expense_category_created',
        entityType: 'expense_category',
        entityId: id,
        details: 'name_ar="$ar" name_en="$en"',
      );
      return id;
    });
  }

  /// Hides/shows a category in the picker (history keeps it). Audited.
  Future<void> setExpenseCategoryActive(int id, {required bool active}) async {
    AccessGuard.require(PermissionRegistry.expensesManageCategories);
    final db = await database;
    await db.transaction((txn) async {
      final n = await txn.update(
        'expense_categories',
        {'is_active': active ? 1 : 0},
        where: 'id = ?',
        whereArgs: [id],
      );
      if (n == 0) throw StateError('Expense category not found');
      await AuditService.instance.logEvent(
        txn,
        'expense_category_active_changed',
        entityType: 'expense_category',
        entityId: id,
        details: 'active=$active',
      );
    });
  }

  /// Totals of standalone (no supplier) issued expense vouchers in
  /// [from]..[to] (inclusive dates) per category; `category_id` NULL rows
  /// are uncategorized. Supplier payments (vouchers with a contact) settle
  /// payables and are not expenses, so they are excluded.
  Future<List<Map<String, Object?>>> getExpenseTotalsByCategory({
    DateTime? from,
    DateTime? to,
  }) async {
    final db = await database;
    final where = StringBuffer(
      "d.type = 'expense_voucher' AND d.contact_id IS NULL "
      "AND d.equity_kind IS NULL " // S3-07: owner drawings are not expenses
      "AND d.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')",
    );
    final args = <Object?>[];
    if (from != null) {
      where.write(' AND substr(d.date, 1, 10) >= ?');
      args.add(from.toIso8601String().substring(0, 10));
    }
    if (to != null) {
      where.write(' AND substr(d.date, 1, 10) <= ?');
      args.add(to.toIso8601String().substring(0, 10));
    }
    return db.rawQuery('''
      SELECT d.category_id AS category_id, c.name_ar AS name_ar,
             c.name_en AS name_en, COUNT(*) AS count,
             COALESCE(SUM(d.paid), 0) AS total
      FROM documents d
      LEFT JOIN expense_categories c ON c.id = d.category_id
      WHERE $where
      GROUP BY d.category_id
      ORDER BY total DESC
    ''', args);
  }

  // ========== Returns in reports (S2-15) ==========
  /// app_settings key: 'true' = sales/purchase totals on the dashboard,
  /// period summary and VAT/discount report are net of issued returns
  /// (credit/debit notes) dated in the period. Default off: figures as
  /// before S2-15 (returns only in the journal and as their own documents).
  static const String returnsInReportsSetting = 'returns_in_reports_enabled';

  Future<bool> isReturnsInReportsEnabled({DatabaseExecutor? txn}) async =>
      (await getSetting(returnsInReportsSetting, txn: txn)) == 'true';

  /// Requires `settings.manage`; audited.
  Future<void> setReturnsInReports(bool enabled) async {
    AccessGuard.require(PermissionRegistry.settingsManage);
    final db = await database;
    await db.transaction((txn) async {
      final old = await isReturnsInReportsEnabled(txn: txn);
      if (old == enabled) return;
      await setSetting(
        returnsInReportsSetting,
        enabled ? 'true' : 'false',
        txn: txn,
      );
      await AuditService.instance.logEvent(
        txn,
        'returns_in_reports_changed',
        entityType: 'setting',
        details: 'enabled=$old->$enabled',
      );
    });
  }

  // ========== Cash shifts (S2-08) ==========
  /// app_settings key: 'true' = POS sales need an open shift of the seller
  /// and are linked to it (default off: no check, no link).
  static const String requireOpenShiftSetting = 'require_open_shift';

  Future<bool> isOpenShiftRequired({DatabaseExecutor? txn}) async =>
      (await getSetting(requireOpenShiftSetting, txn: txn)) == 'true';

  Future<void> setRequireOpenShift(bool required) async {
    AccessGuard.require(PermissionRegistry.settingsManage);
    final db = await database;
    await db.transaction((txn) async {
      final old = await isOpenShiftRequired(txn: txn);
      if (old == required) return;
      await setSetting(
        requireOpenShiftSetting,
        required ? 'true' : 'false',
        txn: txn,
      );
      await AuditService.instance.logEvent(
        txn,
        'require_open_shift_changed',
        entityType: 'setting',
        details: 'required=$old->$required',
      );
    });
  }

  /// The open shift of [userId] (default: the current user), if any.
  Future<CashShift?> getOpenCashShift({
    String? userId,
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? await database;
    final rows = await exec.query(
      'cash_shifts',
      where: 'opened_by = ? AND closed_at IS NULL',
      whereArgs: [userId ?? AccessContext.currentUserId],
      limit: 1,
    );
    return rows.isEmpty ? null : CashShift.fromMap(rows.first);
  }

  /// Opens a shift for the current user. Requires `shifts.open`; one open
  /// shift per user; audited.
  Future<int> openCashShift({required double openingCash, String? note}) async {
    AccessGuard.require(PermissionRegistry.shiftsOpen);
    MoneyUtils.requireValid(openingCash, 'openingCash');
    if (openingCash < 0) {
      throw const CashShiftException(CashShiftException.invalidAmount);
    }
    final userId = AccessContext.currentUserId;
    final db = await database;
    return db.transaction((txn) async {
      if (await getOpenCashShift(userId: userId, txn: txn) != null) {
        throw const CashShiftException(CashShiftException.alreadyOpen);
      }
      final digits = await _baseCurrencyDigits(txn);
      final opening = MoneyUtils.round(openingCash, digits);
      final id = await txn.insert('cash_shifts', {
        'opened_by': userId,
        'opened_by_name': AccessContext.currentUserName,
        'opened_at': DateTime.now().toIso8601String(),
        'opening_cash': opening,
        'note': normalizeReference(note),
        'origin_device_id': AccessContext.currentDeviceId,
      });
      // S2-R6: window bound on the recorded_at clock.
      await txn.rawUpdate(
        'UPDATE cash_shifts SET opened_recorded_at = $recordedAtNowSql '
        'WHERE id = ?',
        [id],
      );
      await AuditService.instance.logEvent(
        txn,
        'cash_shift_opened',
        entityType: 'cash_shift',
        entityId: id,
        details: 'opening_cash=$opening',
      );
      return id;
    });
  }

  /// Cash (method `cash`, base currency) received and paid out by the
  /// shift's user between its open time and [until] (default: closed_at or
  /// now). Mirrors the period summary: payment rows of invoices/purchases
  /// (return credits and deposit applications excluded via
  /// [nonReturnPaymentSql]), unlinked receipts/expense vouchers, and return
  /// refunds (sales: out, purchase: in). Cancelled documents count nothing.
  Future<CashShiftTotals> computeCashShiftTotals(
    int shiftId, {
    DateTime? until,
    String? untilStamp,
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? await database;
    final rows = await exec.query(
      'cash_shifts',
      where: 'id = ?',
      whereArgs: [shiftId],
    );
    if (rows.isEmpty) {
      throw const CashShiftException(CashShiftException.notFound);
    }
    final shift = CashShift.fromMap(rows.first);
    // S2-R6: compare recorded_at stamps with bounds from the same (SQLite)
    // clock; shifts opened before v53 fall back to the Dart times.
    Future<String> dbNow() async =>
        (await exec.rawQuery('SELECT $recordedAtNowSql AS t')).first['t']
            as String;
    final from =
        rows.first['opened_recorded_at'] as String? ??
        shift.openedAt.toIso8601String();
    final to =
        untilStamp ??
        (until != null
            ? until.toIso8601String()
            : rows.first['closed_recorded_at'] as String? ??
                  (shift.closedAt != null
                      ? shift.closedAt!.toIso8601String()
                      : await dbNow()));
    final user = shift.openedBy;
    final b = await exec.query(
      'businesses',
      columns: ['currency_code'],
      limit: 1,
    );
    final base = b.isNotEmpty
        ? (b.first['currency_code'] as String? ?? 'SDG')
        : 'SDG';
    final digits = Currency.decimalDigitsForCode(base);
    final payRows = await exec.rawQuery(
      '''
      SELECT
        COALESCE(SUM(CASE WHEN d.type = 'invoice' THEN dp.amount ELSE 0 END), 0) AS cin,
        COALESCE(SUM(CASE WHEN d.type = 'purchase' THEN dp.amount ELSE 0 END), 0) AS cout
      FROM document_payments dp
      JOIN documents d ON d.id = dp.document_id
      WHERE d.type IN ('invoice', 'purchase')
        AND d.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
        AND (d.currency_code = ? OR d.currency_code IS NULL)
        AND COALESCE(dp.payment_method, 'cash') = 'cash'
        AND dp.created_by = ?
        AND COALESCE(dp.recorded_at, dp.date) >= ?
        AND COALESCE(dp.recorded_at, dp.date) <= ?
        AND $nonReturnPaymentSql
      ''',
      [base, user, from, to],
    );
    final docRows = await exec.rawQuery(
      '''
      SELECT
        COALESCE(SUM(CASE WHEN v.type IN ('payment_receipt', 'purchase_return') THEN v.paid ELSE 0 END), 0) AS cin,
        COALESCE(SUM(CASE WHEN v.type IN ('expense_voucher', 'sales_return') THEN v.paid ELSE 0 END), 0) AS cout
      FROM documents v
      WHERE v.type IN ('payment_receipt', 'expense_voucher', 'sales_return', 'purchase_return')
        AND v.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
        AND (v.currency_code = ? OR v.currency_code IS NULL)
        AND COALESCE(v.payment_method, 'cash') = 'cash'
        AND v.paid > 0
        AND v.created_by = ?
        AND COALESCE(v.recorded_at, v.date) >= ?
        AND COALESCE(v.recorded_at, v.date) <= ?
        AND (v.type IN ('sales_return', 'purchase_return') OR v.id NOT IN (
          SELECT DISTINCT receipt_document_id FROM document_payments
          WHERE receipt_document_id IS NOT NULL))
      ''',
      [base, user, from, to],
    );
    double n(Object? v) => (v as num?)?.toDouble() ?? 0.0;
    final cashIn = MoneyUtils.round(
      n(payRows.first['cin']) + n(docRows.first['cin']),
      digits,
    );
    final cashOut = MoneyUtils.round(
      n(payRows.first['cout']) + n(docRows.first['cout']),
      digits,
    );
    return CashShiftTotals(
      openingCash: shift.openingCash,
      cashIn: cashIn,
      cashOut: cashOut,
      expectedCash: MoneyUtils.round(
        shift.openingCash + cashIn - cashOut,
        digits,
      ),
    );
  }

  /// Closes [shiftId] with the [countedCash] in the drawer: freezes
  /// expected cash and difference (counted − expected). Own shift needs
  /// `shifts.close`; another user's shift also needs `shifts.view_all`.
  /// No journal posting. Audited.
  Future<CashShift> closeCashShift(
    int shiftId, {
    required double countedCash,
    String? note,
  }) async {
    AccessGuard.require(PermissionRegistry.shiftsClose);
    MoneyUtils.requireValid(countedCash, 'countedCash');
    if (countedCash < 0) {
      throw const CashShiftException(CashShiftException.invalidAmount);
    }
    final db = await database;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'cash_shifts',
        where: 'id = ?',
        whereArgs: [shiftId],
      );
      if (rows.isEmpty) {
        throw const CashShiftException(CashShiftException.notFound);
      }
      final shift = CashShift.fromMap(rows.first);
      if (!shift.isOpen) {
        throw const CashShiftException(CashShiftException.alreadyClosed);
      }
      final me = AccessContext.currentUserId;
      if (shift.openedBy != me &&
          !AccessGuard.can(PermissionRegistry.shiftsViewAll)) {
        throw const CashShiftException(CashShiftException.notOwner);
      }
      final closedAt = DateTime.now();
      final closedStamp =
          (await txn.rawQuery('SELECT $recordedAtNowSql AS t')).first['t']
              as String;
      final totals = await computeCashShiftTotals(
        shiftId,
        untilStamp: closedStamp,
        txn: txn,
      );
      final digits = await _baseCurrencyDigits(txn);
      final counted = MoneyUtils.round(countedCash, digits);
      final difference = MoneyUtils.round(
        counted - totals.expectedCash,
        digits,
      );
      final n = await txn.update(
        'cash_shifts',
        {
          'closed_at': closedAt.toIso8601String(),
          'closed_recorded_at': closedStamp,
          'closed_by': me,
          'counted_cash': counted,
          'expected_cash': totals.expectedCash,
          'difference': difference,
          'note': normalizeReference(note) ?? shift.note,
        },
        where: 'id = ? AND closed_at IS NULL',
        whereArgs: [shiftId],
      );
      if (n != 1) {
        throw const CashShiftException(CashShiftException.alreadyClosed);
      }
      await AuditService.instance.logEvent(
        txn,
        'cash_shift_closed',
        entityType: 'cash_shift',
        entityId: shiftId,
        details:
            'opening=${totals.openingCash} in=${totals.cashIn} '
            'out=${totals.cashOut} expected=${totals.expectedCash} '
            'counted=$counted difference=$difference',
      );
      final updated = await txn.query(
        'cash_shifts',
        where: 'id = ?',
        whereArgs: [shiftId],
      );
      return CashShift.fromMap(updated.first);
    });
  }

  /// Shifts overlapping [from]..[to] (open ones included), newest first.
  /// Without `shifts.view_all` only the current user's shifts are listed.
  Future<List<CashShift>> getCashShifts({DateTime? from, DateTime? to}) async {
    final db = await database;
    final where = <String>[];
    final args = <Object?>[];
    if (!AccessGuard.can(PermissionRegistry.shiftsViewAll)) {
      where.add('opened_by = ?');
      args.add(AccessContext.currentUserId);
    }
    if (to != null) {
      where.add('opened_at <= ?');
      args.add(to.toIso8601String());
    }
    if (from != null) {
      where.add('(closed_at IS NULL OR closed_at >= ?)');
      args.add(from.toIso8601String());
    }
    final rows = await db.query(
      'cash_shifts',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args,
      orderBy: 'opened_at DESC, id DESC',
    );
    return rows.map(CashShift.fromMap).toList();
  }

  /// S2-08: the shift a POS sale is linked to, or null when
  /// `require_open_shift` is off. Throws when it is on and the current user
  /// has no open shift.
  Future<int?> _requiredPosShiftIdTxn(DatabaseExecutor txn) async {
    if (!await isOpenShiftRequired(txn: txn)) return null;
    final shift = await getOpenCashShift(txn: txn);
    if (shift == null) {
      throw const CashShiftException(CashShiftException.openShiftRequired);
    }
    return shift.id;
  }

  // ========== Credit limits (S2-04) ==========
  /// app_settings key: 'true' = block credit sales over the limit (default
  /// off = warn only).
  static const String creditLimitBlockSetting = 'credit_limit_block';

  Future<bool> isCreditLimitBlocking({DatabaseExecutor? txn}) async =>
      (await getSetting(creditLimitBlockSetting, txn: txn)) == 'true';

  Future<void> setCreditLimitBlocking(bool block) async {
    AccessGuard.require(PermissionRegistry.settingsManage);
    final db = await database;
    await db.transaction((txn) async {
      final old = await isCreditLimitBlocking(txn: txn);
      if (old == block) return;
      await setSetting(
        creditLimitBlockSetting,
        block ? 'true' : 'false',
        txn: txn,
      );
      await AuditService.instance.logEvent(
        txn,
        'credit_limit_mode_changed',
        entityType: 'setting',
        details: 'block=$old->$block',
      );
    });
  }

  /// Sets (or clears with null) a contact's credit limit. Audited.
  Future<void> setContactCreditLimit(int contactId, double? limit) async {
    AccessGuard.require(PermissionRegistry.contactsSetCreditLimit);
    if (limit != null) {
      MoneyUtils.requireValid(limit, 'creditLimit');
      if (limit < 0) {
        throw ArgumentError('creditLimit must not be negative');
      }
    }
    final db = await database;
    await db.transaction((txn) async {
      final digits = await _baseCurrencyDigits(txn);
      final value = limit == null ? null : MoneyUtils.round(limit, digits);
      final rows = await txn.query(
        'contacts',
        columns: ['credit_limit'],
        where: 'id = ?',
        whereArgs: [contactId],
      );
      if (rows.isEmpty) throw StateError('Contact not found');
      final old = (rows.first['credit_limit'] as num?)?.toDouble();
      if (old == value) return;
      await txn.update(
        'contacts',
        {
          'credit_limit': value,
          'updated_at': DateTime.now().toIso8601String(),
          'updated_by': AccessContext.currentUserId,
        },
        where: 'id = ?',
        whereArgs: [contactId],
      );
      await AuditService.instance.logEvent(
        txn,
        'credit_limit_changed',
        entityType: 'contact',
        entityId: contactId,
        details: 'limit=${old ?? 'none'}->${value ?? 'none'}',
      );
    });
  }

  Future<int> _baseCurrencyDigits(DatabaseExecutor txn) async {
    final b = await txn.query(
      'businesses',
      columns: ['currency_code'],
      limit: 1,
    );
    return Currency.decimalDigitsForCode(
      b.isNotEmpty ? b.first['currency_code'] as String? : null,
    );
  }

  /// Credit-limit status of [contactId] if [addedCredit] more becomes due.
  /// Open balance = remaining of the contact's issued, non-cancelled
  /// invoices (returns already reduce it through their `return_credit`
  /// rows, D-S2-02), excluding [excludeDocumentId] whose previous credit
  /// is passed as [excludedOpen].
  Future<CreditLimitStatus> checkCreditLimit(
    int contactId,
    double addedCredit, {
    int? excludeDocumentId,
    double excludedOpen = 0,
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? await database;
    final rows = await exec.query(
      'contacts',
      columns: ['credit_limit'],
      where: 'id = ?',
      whereArgs: [contactId],
    );
    final limit = rows.isEmpty
        ? null
        : (rows.first['credit_limit'] as num?)?.toDouble();
    final bal = await exec.rawQuery(
      '''
      SELECT COALESCE(SUM(remaining), 0) AS open FROM documents
      WHERE contact_id = ? AND type = 'invoice'
        AND status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
        AND id != ?
      ''',
      [contactId, excludeDocumentId ?? -1],
    );
    // S2-06: unapplied customer deposits (2130) reduce the exposure.
    final deposits = await getCustomerDepositBalance(contactId, txn: exec);
    final open =
        ((bal.first['open'] as num?)?.toDouble() ?? 0.0) +
        excludedOpen -
        deposits;
    final digits = await _baseCurrencyDigits(exec);
    final addedUnits = MoneyUtils.toMinorUnits(addedCredit, digits);
    final exceeded =
        limit != null &&
        addedUnits > 0 &&
        MoneyUtils.toMinorUnits(open, digits) + addedUnits >
            MoneyUtils.toMinorUnits(limit, digits);
    return CreditLimitStatus(
      limit: limit,
      openBalance: MoneyUtils.round(open, digits),
      addedCredit: MoneyUtils.round(addedCredit, digits),
      blocking: await isCreditLimitBlocking(txn: exec),
      exceeded: exceeded,
    );
  }

  /// S2-04 authoritative enforcement, called inside the issuing/editing
  /// transaction after the document row holds its final values. Only an
  /// issued invoice whose remaining grew (vs [previousRemaining]) is
  /// checked, so edits that add no credit are never refused. Warn mode:
  /// allowed + audited. Block mode: refused unless [override] and the user
  /// holds `sales.override_credit_limit` (audited with limit/balance/doc).
  /// Touches neither the journal nor stock.
  Future<void> _enforceCreditLimitTxn(
    DatabaseExecutor txn,
    int documentId, {
    double previousRemaining = 0,
    bool override = false,
  }) async {
    final rows = await txn.query(
      'documents',
      columns: ['type', 'status', 'contact_id', 'remaining', 'document_number'],
      where: 'id = ?',
      whereArgs: [documentId],
    );
    if (rows.isEmpty) return;
    final r = rows.first;
    final contactId = r['contact_id'] as int?;
    if (r['type'] != 'invoice' ||
        contactId == null ||
        r['status'] == DocumentStatus.draft ||
        r['status'] == DocumentStatus.cancelled) {
      return;
    }
    final remaining = (r['remaining'] as num?)?.toDouble() ?? 0.0;
    final status = await checkCreditLimit(
      contactId,
      remaining - previousRemaining,
      excludeDocumentId: documentId,
      excludedOpen: previousRemaining,
      txn: txn,
    );
    if (!status.exceeded) return;
    // Open balance before this change: other invoices + this one's old credit.
    final openBefore = status.openBalance;
    final details =
        'document=${r['document_number']} limit=${status.limit} '
        'open_balance=$openBefore added=${status.addedCredit}';
    if (!status.blocking) {
      await AuditService.instance.logEvent(
        txn,
        'credit_limit_exceeded_warning',
        entityType: 'document',
        entityId: documentId,
        details: details,
      );
      return;
    }
    if (!override) {
      throw CreditLimitExceededException(
        limit: status.limit!,
        openBalance: openBefore,
        addedCredit: status.addedCredit,
      );
    }
    AccessGuard.require(PermissionRegistry.salesOverrideCreditLimit);
    await AuditService.instance.logEvent(
      txn,
      'credit_limit_override',
      entityType: 'document',
      entityId: documentId,
      details: details,
    );
  }

  // ========== Products ==========
  Future<int> _insertProductTxn(DatabaseExecutor txn, Product p) async {
    p = await ReferencePricingDao.deriveProduct(txn, p);
    final hasKnownCost =
        p.isProduct && p.stockQuantity > 0 && p.purchasePrice > 0;
    final avgCost = hasKnownCost ? p.purchasePrice : null;
    final costStatus = hasKnownCost
        ? Product.costStatusKnown
        : Product.costStatusUnknown;

    final pMap = p.toMap();
    pMap['average_cost'] = avgCost;
    pMap['cost_status'] = costStatus;
    pMap['created_by'] ??= AccessContext.currentUserId;
    pMap['updated_by'] ??= AccessContext.currentUserId;
    pMap['origin_device_id'] ??= AccessContext.currentDeviceId;

    final id = await txn.insert('products', pMap);
    if (p.isProduct && p.stockQuantity > 0) {
      await _insertStockMovement(
        txn,
        productId: id,
        type: StockMovement.typeOpening,
        quantity: p.stockQuantity,
        unitCost: avgCost,
        totalCost: hasKnownCost ? p.stockQuantity * p.purchasePrice : null,
        costStatus: costStatus,
        provenance: 'opening_stock',
        date: p.createdAt ?? DateTime.now(),
      );
    }
    return id;
  }

  /// S2-13: product edits record price/cost history as 'product_edit'.
  Future<int> _updateProductTxn(
    DatabaseExecutor txn,
    Product p, {
    required bool allowClearReferencePricing,
  }) => PriceHistoryService.withContext(
    txn,
    source: PriceHistorySources.productEdit,
    body: () => _updateProductTxnRaw(
      txn,
      p,
      allowClearReferencePricing: allowClearReferencePricing,
    ),
  );

  Future<int> _updateProductTxnRaw(
    DatabaseExecutor txn,
    Product p, {
    required bool allowClearReferencePricing,
  }) async {
    final existingRows = await txn.query(
      'products',
      columns: ['stock_quantity', 'type', 'price_currency'],
      where: 'id = ?',
      whereArgs: [p.id],
    );
    String? previous;
    if (existingRows.isNotEmpty) {
      final existingStock =
          (existingRows.first['stock_quantity'] as num?)?.toDouble() ?? 0;
      final existingType = existingRows.first['type'] as String? ?? 'product';
      if (existingType == 'product' &&
          p.type == 'service' &&
          existingStock > 0) {
        throw StateError(
          'Cannot convert product with active stock ($existingStock) to service',
        );
      }
      previous = existingRows.first['price_currency'] as String?;
    }

    if (previous != null &&
        p.priceCurrency == null &&
        !allowClearReferencePricing) {
      throw const ReferencePricingException(
        ReferencePricingError.implicitClear,
        'Cannot clear reference pricing implicitly without allowClearReferencePricing flag',
      );
    }

    p = await ReferencePricingDao.deriveProduct(
      txn,
      p,
      previousCurrency: previous,
    );

    final map = p.toMap();
    // Prevent direct modification of stock_quantity through product metadata update.
    map.remove('stock_quantity');
    // Never overwrite costing fields through a metadata edit.
    // average_cost and cost_status are managed exclusively by the costing
    // service (purchase receipts, stock adjustments, cost reconciliation).
    // Removing them from the update map preserves whatever the costing
    // service last wrote, even when the user changes the catalog
    // purchase_price in the product form.
    map.remove('average_cost');
    map.remove('cost_status');
    map['updated_by'] = AccessContext.currentUserId;

    final count = await txn.update(
      'products',
      map,
      where: 'id = ?',
      whereArgs: [p.id],
    );

    if (previous != p.priceCurrency && p.id != null) {
      await ReferencePricingDao.clearUnitReferences(txn, p.id!);
    }

    return count;
  }

  Future<int> insertProduct(Product p) async {
    AccessGuard.require(PermissionRegistry.productsManage);
    final db = await database;
    final id = await db.transaction((txn) => _insertProductTxn(txn, p));
    CatalogEvents.notifyPricesChanged();
    return id;
  }

  Future<int> updateProduct(
    Product p, {
    bool allowClearReferencePricing = false,
  }) async {
    AccessGuard.require(PermissionRegistry.productsManage);
    final db = await database;
    final count = await db.transaction(
      (txn) => _updateProductTxn(
        txn,
        p,
        allowClearReferencePricing: allowClearReferencePricing,
      ),
    );
    CatalogEvents.notifyPricesChanged();
    return count;
  }

  /// Atomically saves a product and its units in a single transaction.
  ///
  /// Replaces separate insert/update and syncProductUnits calls.
  Future<int> saveProductWithUnits(
    Product p,
    List<ProductUnit> units, {
    bool allowClearReferencePricing = false,
  }) async {
    AccessGuard.require(PermissionRegistry.productsManage);
    final db = await database;
    final productId = await db.transaction<int>((txn) async {
      final int id;
      if (p.id == null) {
        id = await _insertProductTxn(txn, p);
      } else {
        await _updateProductTxn(
          txn,
          p,
          allowClearReferencePricing: allowClearReferencePricing,
        );
        id = p.id!;
      }
      await _syncProductUnitsTxn(txn, id, units);
      return id;
    });
    CatalogEvents.notifyPricesChanged();
    return productId;
  }

  /// Returns whether any exchange rates are registered.
  Future<bool> hasExchangeRates() async {
    final db = await database;
    return ReferencePricingDao.hasAnyRate(db);
  }

  Future<int> deleteProduct(int id) async {
    AccessGuard.require(PermissionRegistry.productsDelete);
    final db = await database;
    return db.transaction((txn) async {
      final refRows = await txn.query(
        'document_items',
        columns: ['id'],
        where: 'product_id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (refRows.isNotEmpty) {
        throw StateError('Cannot delete product referenced in documents');
      }
      final moveRows = await txn.query(
        'stock_movements',
        columns: ['id'],
        where: 'product_id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (moveRows.isNotEmpty) {
        throw StateError('Cannot delete product with stock history');
      }
      return txn.delete('products', where: 'id = ?', whereArgs: [id]);
    });
  }

  Future<bool> isProductReferenced(int id) async {
    final db = await database;
    final docRows = await db.query(
      'document_items',
      columns: ['id'],
      where: 'product_id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (docRows.isNotEmpty) return true;
    final moveRows = await db.query(
      'stock_movements',
      columns: ['id'],
      where: 'product_id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return moveRows.isNotEmpty;
  }

  Future<List<Product>> getAllProducts({
    String? type,
    bool? activeOnly,
    String? category,
  }) async {
    final db = await database;
    final conditions = <String>[];
    final args = <Object?>[];
    if (type != null) {
      conditions.add('type = ?');
      args.add(type);
    }
    if (activeOnly == true) {
      conditions.add('is_active = 1');
    }
    if (category != null && category.trim().isNotEmpty) {
      conditions.add('category = ?');
      args.add(category.trim());
    }
    final where = conditions.isEmpty ? null : conditions.join(' AND ');
    final maps = await db.query(
      'products',
      where: where,
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'name',
    );
    return maps.map((e) => Product.fromMap(e)).toList();
  }

  Future<List<Product>> searchProducts(
    String query, {
    int? limit,
    String? category,
  }) async {
    final db = await database;
    final normalizedQuery = ArabicSearchUtils.normalize(query);
    final normName = ArabicSearchUtils.sqlNormalize('name');
    final conditions = <String>[
      '($normName LIKE ? OR code LIKE ? OR barcode LIKE ?)',
    ];
    final args = <Object?>[
      '%$normalizedQuery%',
      '%$normalizedQuery%',
      '%$normalizedQuery%',
    ];
    if (category != null && category.trim().isNotEmpty) {
      conditions.add('category = ?');
      args.add(category.trim());
    }
    final maps = await db.query(
      'products',
      where: conditions.join(' AND '),
      whereArgs: args,
      orderBy: 'name',
      limit: limit,
    );
    return maps.map((e) => Product.fromMap(e)).toList();
  }

  Future<List<String>> getProductCategories() async {
    final db = await database;
    final results = await db.rawQuery(
      "SELECT DISTINCT category FROM products WHERE category IS NOT NULL AND TRIM(category) != '' ORDER BY category",
    );
    return results.map((r) => r['category'] as String).toList();
  }

  Future<List<Product>> searchActiveProducts(
    String query, {
    int limit = 10,
  }) async {
    final db = await database;
    final normalizedQuery = ArabicSearchUtils.normalize(query);
    final normName = ArabicSearchUtils.sqlNormalize('name');
    final maps = await db.query(
      'products',
      where:
          '($normName LIKE ? OR code LIKE ? OR barcode LIKE ?) AND is_active = 1',
      whereArgs: [
        '%$normalizedQuery%',
        '%$normalizedQuery%',
        '%$normalizedQuery%',
      ],
      orderBy: 'name',
      limit: limit,
    );
    return maps.map((e) => Product.fromMap(e)).toList();
  }

  Future<Product?> getProductById(int id) async {
    final db = await database;
    final maps = await db.query('products', where: 'id = ?', whereArgs: [id]);
    if (maps.isEmpty) return null;
    return Product.fromMap(maps.first);
  }

  Future<Product?> getProductByBarcode(String barcode) async {
    final db = await database;
    final maps = await db.query(
      'products',
      where: 'barcode = ? AND is_active = 1',
      whereArgs: [barcode],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return Product.fromMap(maps.first);
  }

  Future<Product?> getProductByCode(String code) async {
    final db = await database;
    final normalized = code.trim();
    if (normalized.isEmpty) return null;
    final maps = await db.query(
      'products',
      where: 'TRIM(code) = ? AND is_active = 1',
      whereArgs: [normalized],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return Product.fromMap(maps.first);
  }

  Future<bool> isBarcodeUsed(String barcode, {int? excludeId}) async {
    final db = await database;
    String where = 'barcode = ?';
    final args = <Object?>[barcode];
    if (excludeId != null) {
      where += ' AND id != ?';
      args.add(excludeId);
    }
    final rows = await db.query(
      'products',
      columns: ['id'],
      where: where,
      whereArgs: args,
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<void> setProductActive(int id, {required bool active}) async {
    AccessGuard.require(PermissionRegistry.productsManage);
    final db = await database;
    await db.update(
      'products',
      {'is_active': active ? 1 : 0, 'updated_by': AccessContext.currentUserId},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  // ========== Product Units ==========
  Future<Map<int, List<ProductUnit>>> getAllProductUnits() async {
    final db = await database;
    final rows = await db.query(
      'product_units',
      orderBy: 'is_default_sale DESC, id ASC',
    );
    final map = <int, List<ProductUnit>>{};
    for (final r in rows) {
      final u = ProductUnit.fromMap(r);
      map.putIfAbsent(u.productId, () => []).add(u);
    }
    return map;
  }

  Future<List<ProductUnit>> getProductUnits(int productId) async {
    final db = await database;
    final rows = await db.query(
      'product_units',
      where: 'product_id = ?',
      whereArgs: [productId],
      orderBy: 'is_default_sale DESC, id ASC',
    );
    return rows.map((r) => ProductUnit.fromMap(r)).toList();
  }

  Future<int> _insertProductUnitTxn(
    DatabaseExecutor txn,
    ProductUnit unit,
  ) async {
    if (unit.conversionFactor <= 0) {
      throw ArgumentError('Conversion factor must be greater than zero');
    }
    if (unit.unitName.trim().isEmpty) {
      throw ArgumentError('Unit name cannot be empty');
    }
    final prodRows = await txn.query(
      'products',
      columns: ['price_currency'],
      where: 'id = ?',
      whereArgs: [unit.productId],
      limit: 1,
    );
    final productCurrency = prodRows.isNotEmpty
        ? prodRows.first['price_currency'] as String?
        : null;

    final normalized = await ReferencePricingDao.normalizeUnit(
      txn,
      productCurrency: productCurrency,
      unit: unit,
    );
    return await txn.insert('product_units', normalized.toMap());
  }

  Future<int> insertProductUnit(ProductUnit unit) async {
    final db = await database;
    final id = await db.transaction((txn) => _insertProductUnitTxn(txn, unit));
    CatalogEvents.notifyPricesChanged();
    return id;
  }

  Future<int> _updateProductUnitTxn(
    DatabaseExecutor txn,
    ProductUnit unit,
  ) async {
    if (unit.id == null) throw ArgumentError('Unit id required for update');
    if (unit.conversionFactor <= 0) {
      throw ArgumentError('Conversion factor must be greater than zero');
    }
    if (unit.unitName.trim().isEmpty) {
      throw ArgumentError('Unit name cannot be empty');
    }
    final prodRows = await txn.query(
      'products',
      columns: ['price_currency'],
      where: 'id = ?',
      whereArgs: [unit.productId],
      limit: 1,
    );
    final productCurrency = prodRows.isNotEmpty
        ? prodRows.first['price_currency'] as String?
        : null;

    final normalized = await ReferencePricingDao.normalizeUnit(
      txn,
      productCurrency: productCurrency,
      unit: unit,
    );
    return await txn.update(
      'product_units',
      normalized.toMap(),
      where: 'id = ?',
      whereArgs: [unit.id],
    );
  }

  Future<int> updateProductUnit(ProductUnit unit) async {
    final db = await database;
    final count = await db.transaction(
      (txn) => _updateProductUnitTxn(txn, unit),
    );
    CatalogEvents.notifyPricesChanged();
    return count;
  }

  Future<int> deleteProductUnit(int id) async {
    final db = await database;
    return await db.delete('product_units', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> _syncProductUnitsTxn(
    DatabaseExecutor txn,
    int productId,
    List<ProductUnit> units,
  ) async {
    final prodRows = await txn.query(
      'products',
      columns: ['price_currency'],
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    );
    final productCurrency = prodRows.isNotEmpty
        ? prodRows.first['price_currency'] as String?
        : null;

    await txn.delete(
      'product_units',
      where: 'product_id = ?',
      whereArgs: [productId],
    );
    for (final rawUnit in units) {
      if (rawUnit.conversionFactor <= 0) {
        throw ArgumentError('Conversion factor must be greater than zero');
      }
      if (rawUnit.unitName.trim().isEmpty) {
        throw ArgumentError('Unit name cannot be empty');
      }
      final u = await ReferencePricingDao.normalizeUnit(
        txn,
        productCurrency: productCurrency,
        unit: rawUnit,
      );
      final map = u.toMap();
      map['product_id'] = productId;
      map.remove('id');
      await txn.insert('product_units', map);
    }
  }

  Future<void> syncProductUnits(int productId, List<ProductUnit> units) async {
    final db = await database;
    await db.transaction((txn) => _syncProductUnitsTxn(txn, productId, units));
    CatalogEvents.notifyPricesChanged();
  }

  // ========== Stock Movements ==========
  /// Validates that sufficient physical inventory is available for sale items.
  ///
  /// Aggregates required base quantities across all lines by product ID.
  /// If [documentId] is provided (e.g. during an update), any existing sale
  /// movements previously deducted by that document are added back to current
  /// stock to calculate true available stock before new writes occur.
  Future<void> _assertSaleStockAvailable(
    DatabaseExecutor txn,
    Iterable<dynamic> items, {
    int? documentId,
  }) async {
    final Map<int, double> requiredBaseQtyByProduct = {};
    for (final raw in items) {
      final int? productId;
      final double qty;
      final double effectiveBaseQty;
      if (raw is DocumentItem) {
        productId = raw.productId;
        qty = raw.quantity;
        effectiveBaseQty = raw.effectiveBaseQuantity;
      } else if (raw is Map<String, dynamic>) {
        productId = raw['product_id'] as int?;
        qty = (raw['quantity'] as num?)?.toDouble() ?? 0.0;
        effectiveBaseQty =
            (raw['base_quantity'] as num?)?.toDouble() ??
            (qty *
                ((raw['unit_conversion_factor'] as num?)?.toDouble() ?? 1.0));
      } else {
        continue;
      }

      if (productId == null || qty <= 0 || effectiveBaseQty <= 0) continue;
      requiredBaseQtyByProduct[productId] =
          (requiredBaseQtyByProduct[productId] ?? 0.0) + effectiveBaseQty;
    }

    if (requiredBaseQtyByProduct.isEmpty) return;

    final Map<int, double> previouslyDeductedByProduct = {};
    if (documentId != null) {
      final oldMovements = await txn.query(
        'stock_movements',
        where: 'reference_document_id = ? AND type = ?',
        whereArgs: [documentId, StockMovement.typeSale],
      );
      for (final m in oldMovements) {
        final pId = m['product_id'] as int?;
        final mQty = (m['quantity'] as num?)?.toDouble() ?? 0.0;
        if (pId != null && mQty < 0) {
          previouslyDeductedByProduct[pId] =
              (previouslyDeductedByProduct[pId] ?? 0.0) + (-mQty);
        }
      }
    }

    for (final entry in requiredBaseQtyByProduct.entries) {
      final productId = entry.key;
      final requiredBaseQty = entry.value;

      final pRows = await txn.query(
        'products',
        columns: ['name', 'type', 'stock_quantity'],
        where: 'id = ?',
        whereArgs: [productId],
      );
      if (pRows.isEmpty) continue;
      final pType = pRows.first['type'] as String? ?? 'product';
      if (pType != 'product') continue;

      final currentStock =
          (pRows.first['stock_quantity'] as num?)?.toDouble() ?? 0.0;
      final previouslyDeducted = previouslyDeductedByProduct[productId] ?? 0.0;
      final availableStock = currentStock + previouslyDeducted;

      if (requiredBaseQty - availableStock > 1e-9) {
        final name = pRows.first['name'] as String? ?? '';
        throw StateError(
          'Insufficient stock for "$name": available ${FormatUtils.formatQuantity(availableStock)}, required ${FormatUtils.formatQuantity(requiredBaseQty)}',
        );
      }
    }
  }

  /// Last positive-quantity movement cost of [productId]; used as the
  /// provisional cost of an oversold sale when the product average was reset
  /// (stock reached zero) so the sale is still costed instead of left out.
  Future<double?> _lastKnownUnitCost(
    DatabaseExecutor txn,
    int productId,
  ) async {
    final rows = await txn.rawQuery(
      'SELECT unit_cost FROM stock_movements WHERE product_id = ? '
      'AND quantity > 0 AND unit_cost IS NOT NULL AND unit_cost > 0 '
      'ORDER BY id DESC LIMIT 1',
      [productId],
    );
    if (rows.isEmpty) return null;
    return (rows.first['unit_cost'] as num?)?.toDouble();
  }

  Future<void> _insertStockMovement(
    DatabaseExecutor txn, {
    required int productId,
    required String type,
    required double quantity,
    int? referenceDocumentId,
    String? notes,
    double? unitCost,
    double? totalCost,
    String costStatus = StockMovement.costStatusUnknown,
    String? provenance,
    DateTime? date,
    String? reason,
    int? targetMovementId,
    bool applyToProduct = false,
    double? newStockQuantity,
    bool updateAverageCost = false,
    double? newAverageCost,
    String? newCostStatus,
  }) async {
    await StockLedger.record(
      txn,
      productId: productId,
      deltaQuantity: quantity,
      newStockQuantity: newStockQuantity,
      updateAverageCost: updateAverageCost,
      newAverageCost: newAverageCost,
      newCostStatus: newCostStatus,
      type: type,
      referenceDocumentId: referenceDocumentId,
      notes: notes,
      unitCost: unitCost,
      totalCost: totalCost,
      costStatus: costStatus,
      provenance: provenance,
      date: date,
      reason: reason,
      targetMovementId: targetMovementId,
      skipProductUpdate: !applyToProduct, // S1-08: ledger owns the product row
    );
  }

  Future<List<StockMovement>> getStockMovements(int productId) async {
    final db = await database;
    const sql = '''
      SELECT sm.*, p.name AS product_name, p.unit AS product_unit,
             d.document_number AS reference_document_number,
             d.type AS reference_document_type
      FROM stock_movements sm
      LEFT JOIN products p ON sm.product_id = p.id
      LEFT JOIN documents d ON sm.reference_document_id = d.id
      WHERE sm.product_id = ?
      ORDER BY sm.date DESC, sm.id DESC
    ''';
    final maps = await db.rawQuery(sql, [productId]);
    return maps.map(StockMovement.fromMap).toList();
  }

  Future<List<StockMovement>> getAllStockMovements({
    int? productId,
    String? type,
    DateTime? fromDate,
    DateTime? toDate,
    int limit = 100,
    int offset = 0,
  }) async {
    final db = await database;
    final conditions = <String>[];
    final args = <Object?>[];

    if (productId != null) {
      conditions.add('sm.product_id = ?');
      args.add(productId);
    }
    if (type != null && type.isNotEmpty && type != 'all') {
      conditions.add('sm.type = ?');
      args.add(type);
    }
    if (fromDate != null) {
      conditions.add('sm.date >= ?');
      args.add(fromDate.toIso8601String());
    }
    if (toDate != null) {
      conditions.add('sm.date <= ?');
      args.add(toDate.toIso8601String());
    }

    final whereClause = conditions.isNotEmpty
        ? 'WHERE ${conditions.join(' AND ')}'
        : '';

    final sql =
        '''
      SELECT sm.*, p.name AS product_name, p.unit AS product_unit,
             d.document_number AS reference_document_number,
             d.type AS reference_document_type
      FROM stock_movements sm
      LEFT JOIN products p ON sm.product_id = p.id
      LEFT JOIN documents d ON sm.reference_document_id = d.id
      $whereClause
      ORDER BY sm.date DESC, sm.id DESC
      LIMIT ? OFFSET ?
    ''';
    args.add(limit);
    args.add(offset);

    final maps = await db.rawQuery(sql, args);
    return maps.map(StockMovement.fromMap).toList();
  }

  Future<void> adjustStock({
    required int productId,
    required double delta, // positive = add, negative = remove
    String? notes,
    String? reason,
    DateTime? date,
  }) async {
    AccessGuard.require(PermissionRegistry.stockAdjust);
    MoneyUtils.requireValid(delta, 'Stock adjustment');
    // F-12: the reason must agree with the direction of the adjustment,
    // otherwise the journal posts the inventory leg on the wrong side.
    const gainOnly = {'count_gain', 'opening_stock'};
    const lossOnly = {'count_loss', 'damage_loss', 'expiry_loss'};
    if ((gainOnly.contains(reason) && delta <= 0) ||
        (lossOnly.contains(reason) && delta >= 0)) {
      throw ArgumentError(
        'Adjustment reason "$reason" does not match the sign of the quantity ($delta)',
      );
    }
    final adjDate = date ?? DateTime.now();
    final db = await database;
    await db.transaction((txn) async {
      await assertPeriodOpen(adjDate, txn: txn);
      await InventoryCostingService.onStockAdjusted(
        txn,
        productId: productId,
        delta: delta,
        notes: notes,
        reason: reason,
        date: adjDate,
      );
      await logAuditEvent(
        'stock_adjusted',
        entityType: 'product',
        entityId: productId,
        details:
            'delta=$delta${reason != null ? " reason=$reason" : ""}${notes != null ? " notes=$notes" : ""}',
        txn: txn,
      );
    });
  }

  Future<void> reconcileProductCost({
    required int productId,
    required double newUnitCost,
    String? notes,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      await InventoryCostingService.reconcileProductCost(
        txn,
        productId: productId,
        newUnitCost: newUnitCost,
        notes: notes,
      );
    });
  }

  // ========== Documents ==========
  /// Inserts [doc] with its [items] (stock and stock movements included).
  ///
  /// [payNowMethod]: for issued invoices only, records a full payment with
  /// this method (linked receipt + payment row) in the same transaction, so a
  /// quick sale is never left as an unpaid invoice if anything fails.
  Future<int> insertDocumentWithItems(
    Document doc,
    List<DocumentItem> items, {
    Contact? contact,
    String? payNowMethod,
    bool strictStock = true,
    bool overrideCreditLimit = false,
    bool posSale = false,
  }) async {
    final db = await database;
    return db.transaction(
      (txn) => insertDocumentWithItemsTxn(
        txn,
        doc,
        items,
        contact: contact,
        payNowMethod: payNowMethod,
        strictStock: strictStock,
        overrideCreditLimit: overrideCreditLimit,
        posSale: posSale,
      ),
    );
  }

  /// Body of [insertDocumentWithItems] inside the caller's transaction
  /// (S3-08: the opening-balances wizard inserts several documents and a
  /// manual entry atomically).
  Future<int> insertDocumentWithItemsTxn(
    Transaction txn,
    Document doc,
    List<DocumentItem> items, {
    Contact? contact,
    String? payNowMethod,
    bool strictStock = true,
    bool overrideCreditLimit = false,
    bool posSale = false,
  }) async {
    {
      final bRows = await txn.query('businesses', limit: 1);
      final baseCurrency = bRows.isNotEmpty
          ? (bRows.first['currency_code'] as String? ?? 'SDG')
          : 'SDG';
      final isTaxesEnabled =
          bRows.isNotEmpty && (bRows.first['taxes_enabled'] as int? ?? 0) == 1;
      final isPricesIncludeTax =
          bRows.isNotEmpty &&
          (bRows.first['prices_include_tax'] as int? ?? 0) == 1;
      final businessFallbackTaxRate = bRows.isNotEmpty
          ? (bRows.first['tax_rate'] as num?)?.toDouble() ?? 0.0
          : 0.0;
      if (doc.currencyCode != baseCurrency) {
        throw ArgumentError(
          'Document currency (${doc.currencyCode}) must match business base currency ($baseCurrency).',
        );
      }

      await assertPeriodOpen(doc.date, txn: txn);

      if (DocumentTypes.isReturn(doc.type)) {
        if (payNowMethod != null) {
          throw const ReturnDocumentException(
            ReturnDocumentException.invalidReturn,
            'payNowMethod',
          );
        }
        return _insertReturnTxn(
          txn,
          doc,
          items,
          businessId: bRows.isNotEmpty ? (bRows.first['id'] as int? ?? 1) : 1,
        );
      }

      final isOpening = doc.equityKind == openingEquityKind;
      if (isOpening) {
        // S3-08: opening balance of a customer/supplier (no goods).
        AccessGuard.require(PermissionRegistry.accountsOpeningBalances);
      } else if (doc.type == 'purchase') {
        AccessGuard.require(PermissionRegistry.purchasesCreate);
      } else if (doc.type == 'payment_receipt' ||
          doc.type == 'expense_voucher') {
        AccessGuard.require(PermissionRegistry.vouchersCreate);
      } else {
        AccessGuard.require(PermissionRegistry.salesCreate);
      }

      int? contactId = doc.contactId;
      if (contact != null) {
        if (contact.id == null) {
          // F-11: auto-creating a contact is a contacts.manage action.
          AccessGuard.require(PermissionRegistry.contactsManage);
        }
        contactId = contact.id ?? await txn.insert('contacts', contact.toMap());
      }

      final docNumber = isOpening
          ? await _nextOpeningNumber(txn, doc.type)
          : await getNextDocumentNumber(txn, doc.type);
      var newDoc = Document(
        type: doc.type,
        documentNumber: docNumber,
        date: doc.date,
        contactId: contactId,
        recipientName: contact?.name ?? doc.recipientName,
        recipientPhone: contact?.phone ?? doc.recipientPhone,
        reference: doc.reference,
        subtotal: doc.subtotal,
        discount: doc.discount,
        taxRate: doc.taxRate,
        taxAmount: doc.taxAmount,
        total: doc.total,
        paid: doc.paid,
        remaining: doc.remaining,
        paymentMethod: doc.paymentMethod,
        validUntil: doc.validUntil,
        notes: doc.notes,
        relatedDocumentId: doc.relatedDocumentId,
        categoryId: doc.categoryId,
        equityKind: doc.equityKind,
        status: doc.status,
        currencyCode: doc.currencyCode,
      );
      if (isOpening) {
        // S3-08: an opening balance is an issued invoice (receivable) or
        // purchase (payable) of one contact, without lines, tax, discount
        // or payment, posted against opening equity 3100. One active
        // opening balance per contact (cancel = append-only reversal).
        if ((doc.type != 'invoice' && doc.type != 'purchase') ||
            contactId == null ||
            items.isNotEmpty ||
            doc.status != DocumentStatus.issued ||
            doc.paid != 0 ||
            doc.taxAmount != 0 ||
            doc.discount != 0 ||
            doc.total <= 0 ||
            doc.relatedDocumentId != null ||
            payNowMethod != null) {
          throw EquityDocumentException(EquityDocumentException.invalidOpening);
        }
        final dup = await txn.query(
          'documents',
          columns: ['id'],
          where: "contact_id = ? AND equity_kind = ? AND status != 'cancelled'",
          whereArgs: [contactId, openingEquityKind],
          limit: 1,
        );
        if (dup.isNotEmpty) {
          throw EquityDocumentException(EquityDocumentException.openingExists);
        }
      } else if (doc.equityKind != null) {
        // S3-07: owner equity vouchers are standalone, base currency.
        final ok =
            (doc.equityKind == 'drawing' && doc.type == 'expense_voucher') ||
            (doc.equityKind == 'contribution' && doc.type == 'payment_receipt');
        final base = (await txn.query(
          'businesses',
          columns: ['currency_code'],
          limit: 1,
        )).firstOrNull?['currency_code'];
        if (!ok ||
            contactId != null ||
            doc.relatedDocumentId != null ||
            doc.categoryId != null ||
            (base != null && doc.currencyCode != base)) {
          throw EquityDocumentException(
            EquityDocumentException.invalidEquityVoucher,
          );
        }
      }
      if (doc.categoryId != null) {
        // S2-05: only standalone expense vouchers carry a category.
        if (doc.type != 'expense_voucher' || contactId != null) {
          throw ArgumentError('categoryId is only valid on expense vouchers');
        }
        final cat = await txn.query(
          'expense_categories',
          columns: ['id'],
          where: 'id = ? AND is_active = 1',
          whereArgs: [doc.categoryId],
        );
        if (cat.isEmpty) throw ArgumentError('Unknown expense category');
      }

      // S2-08: POS sales need (and are linked to) the seller's open shift
      // only while `require_open_shift` is on.
      final posShiftId =
          posSale && doc.type == 'invoice' && doc.status != DocumentStatus.draft
          ? await _requiredPosShiftIdTxn(txn)
          : null;

      Map<String, dynamic> buildDocMap(Document d) {
        final m = d.toMap();
        if (posShiftId != null) m['shift_id'] = posShiftId;
        m['created_by'] ??= AccessContext.currentUserId;
        m['updated_by'] ??= AccessContext.currentUserId;
        m['origin_device_id'] ??= AccessContext.currentDeviceId;
        return m;
      }

      int docId;
      try {
        docId = await txn.insert('documents', buildDocMap(newDoc));
      } on DatabaseException catch (e) {
        if (e.isUniqueConstraintError() ||
            e.toString().toLowerCase().contains('unique')) {
          final retryNumber = await getNextDocumentNumber(txn, doc.type);
          newDoc = newDoc.copyWith(documentNumber: retryNumber);
          docId = await txn.insert('documents', buildDocMap(newDoc));
        } else {
          rethrow;
        }
      }
      final isDraft = doc.status == DocumentStatus.draft;
      if (!isDraft || doc.paid > 0) {
        await _lockCurrencyTxn(txn);
      }

      // Pre-check stock availability for non-draft invoices
      if (doc.type == 'invoice' && !isDraft && strictStock) {
        await _assertSaleStockAvailable(txn, items);
      }

      for (final item in items) {
        double? itemUnitCost;
        double? itemProvisionalUnitCost;
        double? itemTotalCost;

        if (item.productId != null && item.quantity > 0) {
          if (doc.type == 'invoice' && !isDraft) {
            final pRows = await txn.query(
              'products',
              columns: [
                'type',
                'stock_quantity',
                'average_cost',
                'cost_status',
              ],
              where: 'id = ?',
              whereArgs: [item.productId],
            );
            if (pRows.isNotEmpty && pRows.first['type'] == 'product') {
              final currentStock =
                  (pRows.first['stock_quantity'] as num?)?.toDouble() ?? 0;
              final avgCost = (pRows.first['average_cost'] as num?)?.toDouble();
              final costStatus =
                  pRows.first['cost_status'] as String? ??
                  Product.costStatusUnknown;
              final isCostKnown =
                  costStatus == Product.costStatusKnown && avgCost != null;

              final effectiveBaseQty = item.effectiveBaseQuantity;
              final double deductQty;
              if (strictStock) {
                deductQty = effectiveBaseQty;
              } else {
                deductQty = currentStock > 0
                    ? (currentStock >= effectiveBaseQty
                          ? effectiveBaseQty
                          : currentStock)
                    : 0.0;
              }
              final bool isFullyBacked = deductQty >= effectiveBaseQty;
              if (!isFullyBacked) {
                itemProvisionalUnitCost = isCostKnown
                    ? avgCost
                    : await _lastKnownUnitCost(txn, item.productId!);
              }
              if (deductQty <= 0) {
                // Fully oversold line: nothing leaves physical stock, but a zero-quantity
                // marker movement records that this document HAS been processed by the
                // movement-tracked flow, so cancelling it never takes the legacy
                // 'restore item quantities' path and inflates stock.
                await _insertStockMovement(
                  txn,
                  productId: item.productId!,
                  type: StockMovement.typeSale,
                  quantity: 0,
                  costStatus: StockMovement.costStatusUnknown,
                  provenance: 'sales_invoice_oversold',
                  referenceDocumentId: docId,
                  date: doc.date,
                );
              }
              if (deductQty > 0) {
                // If stock was partially oversold, cost for the whole line is incomplete
                // and must NOT be marked as fully trusted on document_items.
                itemUnitCost = (isCostKnown && isFullyBacked) ? avgCost : null;
                itemTotalCost = (isCostKnown && isFullyBacked)
                    ? effectiveBaseQty * avgCost
                    : null;
                final movementCost = isCostKnown ? deductQty * avgCost : null;
                final movementCostStatus = isCostKnown
                    ? StockMovement.costStatusKnown
                    : StockMovement.costStatusUnknown;

                await _insertStockMovement(
                  txn,
                  applyToProduct: true,
                  productId: item.productId!,
                  type: StockMovement.typeSale,
                  quantity: -deductQty,
                  unitCost: isCostKnown ? avgCost : null,
                  totalCost: movementCost,
                  costStatus: movementCostStatus,
                  provenance: isFullyBacked
                      ? 'sales_invoice'
                      : 'sales_invoice_partial',
                  referenceDocumentId: docId,
                  date: doc.date,
                );
              }
            }
          } else if (doc.type == 'purchase' && !isDraft) {
            final pRows = await txn.query(
              'products',
              columns: [
                'type',
                'stock_quantity',
                'average_cost',
                'cost_status',
              ],
              where: 'id = ?',
              whereArgs: [item.productId],
            );
            if (pRows.isNotEmpty && pRows.first['type'] == 'product') {
              final currentStock =
                  (pRows.first['stock_quantity'] as num?)?.toDouble() ?? 0.0;
              final currentAvg = (pRows.first['average_cost'] as num?)
                  ?.toDouble();
              final priorCostStatus =
                  pRows.first['cost_status'] as String? ??
                  Product.costStatusUnknown;

              final incomingQty = item.quantity;
              final incomingUnitCost =
                  InventoryCostingService.resolvePurchaseNetUnitCost(
                    price: item.price,
                    taxRate: item.taxRate,
                    isTaxesEnabled: isTaxesEnabled,
                    isPricesIncludeTax: isPricesIncludeTax,
                    docTaxAmount: doc.taxAmount,
                    docFallbackTaxRate: doc.taxRate > 0
                        ? doc.taxRate
                        : businessFallbackTaxRate,
                    isTaxable: item.taxable,
                  );
              itemUnitCost = incomingUnitCost;
              itemTotalCost = incomingQty * incomingUnitCost;

              final resolved = await _resolveIncomingAverage(
                txn,
                productId: item.productId!,
                currentStock: currentStock,
                currentAvg: currentAvg,
                priorCostStatus: priorCostStatus,
                incomingQty: incomingQty,
                incomingUnitCost: incomingUnitCost,
              );
              final newAvgCost = resolved.avg!;
              final newCostStatus = resolved.status;

              await _insertStockMovement(
                txn,
                applyToProduct: true,
                newStockQuantity: currentStock + incomingQty,
                updateAverageCost: true,
                newAverageCost: newAvgCost,
                newCostStatus: newCostStatus,
                productId: item.productId!,
                type: StockMovement.typePurchase,
                quantity: incomingQty,
                unitCost: incomingUnitCost,
                totalCost: itemTotalCost,
                costStatus: StockMovement.costStatusKnown,
                provenance: 'purchase_document',
                referenceDocumentId: docId,
                date: doc.date,
              );
            }
          }
        }

        await txn.insert('document_items', {
          'document_id': docId,
          'product_id': item.productId,
          'description': item.description,
          'quantity': item.quantity,
          'price': item.price,
          'total': item.total,
          'taxable': item.taxable ? 1 : 0,
          'tax_rate': item.taxRate,
          'unit_cost': itemUnitCost,
          'total_cost': itemTotalCost,
          'provisional_unit_cost': itemProvisionalUnitCost,
          'pricing_category': item.pricingCategory,
          'sale_unit': item.saleUnit,
          'unit_conversion_factor': item.unitConversionFactor,
          'base_quantity': item.effectiveBaseQuantity,
        });
      }

      if (payNowMethod != null) {
        if (doc.type != 'invoice' || isDraft || doc.paid != 0) {
          throw ArgumentError(
            'payNowMethod requires an issued, unpaid invoice',
          );
        }
        if (doc.total > 0) {
          await _recordPaymentTxn(
            txn,
            documentId: docId,
            amount: doc.total,
            paymentMethod: payNowMethod,
          );
        }
      } else if (!isDraft &&
          (doc.type == 'invoice' || doc.type == 'purchase') &&
          doc.paid > 0) {
        // Record upfront down payment on invoice/purchase creation
        await _insertDocumentPaymentTxn(txn, {
          'document_id': docId,
          'amount': doc.paid,
          'payment_method': doc.paymentMethod,
          'date': doc.date.toIso8601String(),
          'notes': doc.type == 'invoice'
              ? 'Initial payment'
              : 'Initial purchase payment',
          'receipt_document_id': null,
          'payment_origin': PaymentOrigin.upfront,
        });
      }

      // S2-04: credit limit on the final remaining (after pay-now/upfront).
      // S3-08: an opening balance records a debt that already exists.
      if (!isOpening) {
        await _enforceCreditLimitTxn(txn, docId, override: overrideCreditLimit);
      }

      final itemRows = await txn.query(
        'document_items',
        where: 'document_id = ?',
        whereArgs: [docId],
      );
      final persistedItems = itemRows.map(DocumentItem.fromMap).toList();

      final insertedDoc = newDoc.copyWith(id: docId);
      if (newDoc.type == 'payment_receipt' &&
          newDoc.relatedDocumentId != null &&
          !isDraft) {
        // S2-R4: a receipt on a draft invoice would be a deposit until the
        // draft is issued, then silently become a settlement in the derived
        // ledger only (journal parity break). Record it once issued.
        final target = await txn.query(
          'documents',
          columns: ['type', 'status'],
          where: 'id = ?',
          whereArgs: [newDoc.relatedDocumentId],
        );
        if (target.isNotEmpty &&
            target.first['type'] == 'invoice' &&
            target.first['status'] == DocumentStatus.draft) {
          throw const CustomerDepositException(
            CustomerDepositException.draftInvoiceReceipt,
          );
        }
      }
      if (newDoc.type == 'payment_receipt' ||
          newDoc.type == 'expense_voucher') {
        if (contactId != null) {
          await _allocateVoucherFifoTxn(txn, insertedDoc);
        }
      }
      await JournalWriter.postDocumentIssued(txn, insertedDoc, persistedItems);

      if (!isDraft) {
        final businessId = bRows.isNotEmpty
            ? (bRows.first['id'] as int? ?? 1)
            : 1;
        await captureDocumentSealSnapshotTxn(
          txn,
          documentId: docId,
          businessId: businessId,
        );
      }

      return docId;
    }
  }

  // ========== Returns (S2-01) ==========

  /// S2-03: quantity (in the line's sale unit) already returned per original
  /// line by non-cancelled returns of [originalId].
  Future<Map<int, double>> getReturnedQuantities(int originalId) async {
    final db = await database;
    final rows = await db.rawQuery(
      '''
      SELECT di.original_item_id AS oid, COALESCE(SUM(di.quantity), 0) AS q
      FROM document_items di
      JOIN documents d ON d.id = di.document_id
      WHERE d.original_document_id = ? AND d.type IN (?, ?) AND d.status != ?
        AND di.original_item_id IS NOT NULL
      GROUP BY di.original_item_id
      ''',
      [
        originalId,
        DocumentTypes.salesReturn,
        DocumentTypes.purchaseReturn,
        DocumentStatus.cancelled,
      ],
    );
    return {for (final r in rows) r['oid'] as int: (r['q'] as num).toDouble()};
  }

  /// S2-03: every return (cancelled ones included) taken from [originalId].
  Future<List<Document>> getReturnsForDocument(int originalId) async {
    final db = await database;
    final rows = await db.query(
      'documents',
      where: 'original_document_id = ? AND type IN (?, ?)',
      whereArgs: [
        originalId,
        DocumentTypes.salesReturn,
        DocumentTypes.purchaseReturn,
      ],
      orderBy: 'date ASC, id ASC',
    );
    return rows.map(Document.fromMap).toList();
  }

  /// Average cost/status after stock comes IN at [incomingUnitCost] (purchase
  /// or sales return). Prior known: weighted average. Prior unknown: the
  /// incoming cost becomes the average and is trusted only when stock is
  /// empty on a clean, fully costed movement ledger.
  Future<({double? avg, String status})> _resolveIncomingAverage(
    DatabaseExecutor txn, {
    required int productId,
    required double currentStock,
    required double? currentAvg,
    required String priorCostStatus,
    required double incomingQty,
    required double incomingUnitCost,
  }) async {
    if (priorCostStatus == Product.costStatusKnown) {
      return (
        avg: InventoryCostingService.calculateNewWeightedAverage(
          currentStock: currentStock,
          currentAvgCost: currentAvg,
          incomingQty: incomingQty,
          incomingUnitCost: incomingUnitCost,
        ),
        status: Product.costStatusKnown,
      );
    }
    if (currentStock <= 0) {
      final movementSumRows = await txn.rawQuery(
        'SELECT COALESCE(SUM(quantity), 0) AS total_qty FROM stock_movements WHERE product_id = ?',
        [productId],
      );
      final movementTotal = (movementSumRows.first['total_qty'] as num)
          .toDouble();
      final isCleanLedger =
          (movementTotal - currentStock).abs() <= 0.001 &&
          movementTotal >= -0.0001;
      final unknownCostRows = await txn.rawQuery(
        "SELECT 1 FROM stock_movements WHERE product_id = ? AND (cost_status != '${StockMovement.costStatusKnown}' OR unit_cost IS NULL) LIMIT 1",
        [productId],
      );
      if (isCleanLedger && unknownCostRows.isEmpty) {
        return (avg: incomingUnitCost, status: Product.costStatusKnown);
      }
    }
    return (avg: incomingUnitCost, status: Product.costStatusUnknown);
  }

  /// Average cost/status after [outgoingQty] leaves stock at a SPECIFIC cost
  /// (purchase return, cancelled sales return). D-S2-02: when removing at
  /// that cost would leave a negative stock value (the average fell below
  /// that cost since), the units leave at the CURRENT average instead, so
  /// the average stays unchanged and known (explicit rule; flagging the
  /// product unknown made every later sale uncosted). Null fields = leave
  /// unchanged.
  ///
  /// [cost] is the unit cost the units ACTUALLY leave at (S2-R2: recorded on
  /// the movement and the return line, and used by the journal).
  ({double? avg, String? status, double? cost}) _resolveOutgoingAverage({
    required double currentStock,
    required double? currentAvg,
    required String priorCostStatus,
    required double outgoingQty,
    required double? outgoingUnitCost,
  }) {
    if (priorCostStatus != Product.costStatusKnown || currentAvg == null) {
      return (avg: null, status: null, cost: outgoingUnitCost);
    }
    if (outgoingUnitCost == null) {
      return (avg: null, status: Product.costStatusUnknown, cost: null);
    }
    final value = currentStock * currentAvg - outgoingQty * outgoingUnitCost;
    if (value < -1e-9) {
      return (avg: null, status: null, cost: currentAvg);
    }
    final left = currentStock - outgoingQty;
    if (left <= 1e-9) return (avg: null, status: null, cost: outgoingUnitCost);
    return (avg: value / left, status: null, cost: outgoingUnitCost);
  }

  /// S2-02: cancels an issued return. Stock goes back the other way through
  /// [StockLedger] at the return's recorded cost (a cancelled sales return
  /// needs the stock on hand), the credit applied to the original is
  /// reversed with `reversal` payment rows, the return is marked cancelled
  /// and its journal entries are reversed (append-only, INV-15).
  Future<void> _cancelReturnTxn(Transaction txn, Document doc) async {
    final isSales = doc.type == DocumentTypes.salesReturn;
    AccessGuard.require(
      isSales
          ? PermissionRegistry.salesReturn
          : PermissionRegistry.purchasesReturn,
    );
    // S2-R3: cancelling a refunded return reverses money (as paying it did).
    if (doc.paid > 0) AccessGuard.require(PermissionRegistry.paymentsRecord);
    final digits = await _baseCurrencyDigits(txn);
    final halfMinor = 0.5 / MoneyUtils.toMinorUnits(1, digits);
    final mvType = isSales
        ? StockMovement.typeSaleReturn
        : StockMovement.typePurchaseReturn;
    final mvs = await txn.query(
      'stock_movements',
      where: 'reference_document_id = ? AND type = ?',
      whereArgs: [doc.id, mvType],
      orderBy: 'id ASC',
    );
    if (isSales) {
      await _assertSaleStockAvailable(txn, [
        for (final m in mvs)
          <String, dynamic>{
            'product_id': m['product_id'],
            'quantity': (m['quantity'] as num).toDouble(),
            'base_quantity': (m['quantity'] as num).toDouble(),
          },
      ]);
    }
    for (final m in mvs) {
      final qty = (m['quantity'] as num).toDouble();
      if (qty == 0) continue;
      final pid = m['product_id'] as int;
      final unitCost = (m['unit_cost'] as num?)?.toDouble();
      final pRows = await txn.query(
        'products',
        columns: ['stock_quantity', 'average_cost', 'cost_status'],
        where: 'id = ?',
        whereArgs: [pid],
      );
      if (pRows.isEmpty) continue;
      final currentStock =
          (pRows.first['stock_quantity'] as num?)?.toDouble() ?? 0;
      final currentAvg = (pRows.first['average_cost'] as num?)?.toDouble();
      final priorStatus =
          pRows.first['cost_status'] as String? ?? Product.costStatusUnknown;
      double? newAvg;
      String? newStatus;
      if (qty > 0) {
        // Sales return cancelled: the units leave again at the return cost.
        final r = _resolveOutgoingAverage(
          currentStock: currentStock,
          currentAvg: currentAvg,
          priorCostStatus: priorStatus,
          outgoingQty: qty,
          outgoingUnitCost: unitCost,
        );
        if (r.cost != unitCost) {
          final shortfall = qty * unitCost! - currentStock * (currentAvg ?? 0);
          if (shortfall > halfMinor) {
            // S2-R2: the journal reversal takes the return cost out of
            // 1140; removing less from stock would make them drift. Refused
            // with an explicit escape (S2-R3): sell the goods again instead.
            throw ReturnDocumentException(
              ReturnDocumentException.cancelCostAboveAverage,
              doc.documentNumber,
            );
          }
          // S2-R3: float dust below half a minor unit: leave at the return
          // cost, nothing of value left.
          final left = currentStock - qty;
          newAvg = left > 1e-9 ? currentAvg : null;
          newStatus = null;
        } else {
          newAvg = r.avg;
          newStatus = r.status;
        }
      } else if (unitCost == null) {
        newStatus = Product.costStatusUnknown;
      } else {
        // Purchase return cancelled: the units come back at their cost.
        final r = await _resolveIncomingAverage(
          txn,
          productId: pid,
          currentStock: currentStock,
          currentAvg: currentAvg,
          priorCostStatus: priorStatus,
          incomingQty: -qty,
          incomingUnitCost: unitCost,
        );
        newAvg = r.avg;
        newStatus = r.status;
      }
      await _insertStockMovement(
        txn,
        applyToProduct: true,
        updateAverageCost: newAvg != null,
        newAverageCost: newAvg,
        newCostStatus: newStatus,
        productId: pid,
        type: mvType,
        quantity: -qty,
        unitCost: unitCost,
        totalCost: unitCost == null ? null : qty.abs() * unitCost,
        costStatus:
            m['cost_status'] as String? ?? StockMovement.costStatusUnknown,
        provenance: '${doc.type}_cancel',
        referenceDocumentId: doc.id,
        date: doc.date,
      );
    }
    await _reverseReceiptPayment(txn, doc.id!);
    await logAuditEvent(
      'return_cancelled',
      entityType: 'document',
      entityId: doc.id,
      details: 'type=${doc.type} original=${doc.originalDocumentId}',
      txn: txn,
    );
  }

  /// Cost of the original sale for one invoice line when the line itself
  /// carries none: the sale movements of (document, product) are matched to
  /// the product's lines in insertion order (both ORDER BY id); if they do
  /// not pair up 1:1 (oversold marker, later edits) the first costed
  /// movement is used.
  Future<double?> _originalSaleLineCost(
    DatabaseExecutor txn, {
    required int originalId,
    required int productId,
    required int originalItemId,
  }) async {
    final mvs = await txn.query(
      'stock_movements',
      columns: ['unit_cost'],
      where:
          'reference_document_id = ? AND product_id = ? AND type = ? AND quantity < 0',
      whereArgs: [originalId, productId, StockMovement.typeSale],
      orderBy: 'id ASC',
    );
    final lineIds = (await txn.query(
      'document_items',
      columns: ['id'],
      where: 'document_id = ? AND product_id = ?',
      whereArgs: [originalId, productId],
      orderBy: 'id ASC',
    )).map((r) => r['id'] as int).toList();
    final idx = lineIds.indexOf(originalItemId);
    if (idx >= 0 && mvs.length == lineIds.length) {
      final c = (mvs[idx]['unit_cost'] as num?)?.toDouble();
      if (c != null) return c;
    }
    for (final m in mvs) {
      final c = (m['unit_cost'] as num?)?.toDouble();
      if (c != null) return c;
    }
    return null;
  }

  /// S2-R3: what the active returns of [originalId] (of [type]) already
  /// stored, in minor units: per original line, and header totals. Shared by
  /// the create path and the UI preview so both allocate identically.
  Future<({Map<int, int> line, ({int disc, int tax, int total}) header})>
  getReturnStoredAmounts(
    int originalId,
    String type, {
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? await database;
    final digits = await _baseCurrencyDigits(exec);
    int minor(Object? v) =>
        MoneyUtils.toMinorUnits((v as num?)?.toDouble() ?? 0, digits);
    final storedLine = <int, int>{};
    for (final r in await exec.rawQuery(
      '''
      SELECT di.original_item_id AS oid, di.total AS t
      FROM document_items di
      JOIN documents d ON d.id = di.document_id
      WHERE d.original_document_id = ? AND d.type = ? AND d.status != ?
        AND di.original_item_id IS NOT NULL
      ''',
      [originalId, type, DocumentStatus.cancelled],
    )) {
      final oid = r['oid'] as int;
      storedLine[oid] = (storedLine[oid] ?? 0) + minor(r['t']);
    }
    final h = (await exec.rawQuery(
      '''
      SELECT COALESCE(SUM(discount), 0) AS d, COALESCE(SUM(tax_amount), 0) AS t,
             COALESCE(SUM(total), 0) AS g
      FROM documents
      WHERE original_document_id = ? AND type = ? AND status != ?
      ''',
      [originalId, type, DocumentStatus.cancelled],
    )).first;
    return (
      line: storedLine,
      header: (disc: minor(h['d']), tax: minor(h['t']), total: minor(h['g'])),
    );
  }

  /// True when [documentId] has at least one non-cancelled return.
  Future<bool> _hasActiveReturns(DatabaseExecutor txn, int documentId) async {
    final rows = await txn.query(
      'documents',
      columns: ['id'],
      where: 'original_document_id = ? AND type IN (?, ?) AND status != ?',
      whereArgs: [
        documentId,
        DocumentTypes.salesReturn,
        DocumentTypes.purchaseReturn,
        DocumentStatus.cancelled,
      ],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// Returns and their originals: actions not supported before S2-02/S2-03
  /// (editing/cancelling a return, editing/cancelling an original that has
  /// active returns) are refused explicitly instead of silently corrupting
  /// stock.
  Future<void> _assertNoReturnConflict(
    DatabaseExecutor txn,
    Document doc,
  ) async {
    if (DocumentTypes.isReturn(doc.type)) {
      throw ReturnDocumentException(
        ReturnDocumentException.notSupportedYet,
        doc.type,
      );
    }
    if (doc.id != null && await _hasActiveReturns(txn, doc.id!)) {
      throw ReturnDocumentException(
        ReturnDocumentException.hasActiveReturns,
        doc.documentNumber,
      );
    }
  }

  /// Creates a sales/purchase return inside [txn] (already period-checked).
  /// Authoritative validation: original exists, is issued and of the right
  /// type; each line points to an original line and the cumulative returned
  /// quantity never exceeds the original quantity. Price and snapshot fields
  /// (sale_unit, unit_conversion_factor, base_quantity, pricing_category,
  /// tax) are copied from the original line, never taken from the input.
  /// Stock moves through [StockLedger] at the ORIGINAL line cost.
  Future<int> _insertReturnTxn(
    Transaction txn,
    Document doc,
    List<DocumentItem> items, {
    required int businessId,
  }) async {
    final isSales = doc.type == DocumentTypes.salesReturn;
    AccessGuard.require(
      isSales
          ? PermissionRegistry.salesReturn
          : PermissionRegistry.purchasesReturn,
    );
    if (doc.status != DocumentStatus.issued || doc.paid != 0) {
      throw const ReturnDocumentException(
        ReturnDocumentException.invalidReturn,
        'a return is created issued and unpaid',
      );
    }
    final originalId = doc.originalDocumentId;
    if (originalId == null) {
      throw const ReturnDocumentException(
        ReturnDocumentException.originalNotFound,
      );
    }
    final oRows = await txn.query(
      'documents',
      where: 'id = ?',
      whereArgs: [originalId],
    );
    if (oRows.isEmpty) {
      throw const ReturnDocumentException(
        ReturnDocumentException.originalNotFound,
      );
    }
    final original = Document.fromMap(oRows.first);
    if (original.type != DocumentTypes.originalTypeFor(doc.type)) {
      throw ReturnDocumentException(
        ReturnDocumentException.originalWrongType,
        original.type,
      );
    }
    if (original.status == DocumentStatus.draft ||
        original.status == DocumentStatus.cancelled) {
      throw ReturnDocumentException(
        ReturnDocumentException.originalNotIssued,
        original.status,
      );
    }
    final returnDay = DateTime(doc.date.year, doc.date.month, doc.date.day);
    final originalDay = DateTime(
      original.date.year,
      original.date.month,
      original.date.day,
    );
    if (original.currencyCode != doc.currencyCode ||
        returnDay.isBefore(originalDay) ||
        items.isEmpty) {
      throw const ReturnDocumentException(
        ReturnDocumentException.invalidReturn,
        'currency, date or empty lines',
      );
    }

    final originalLines = {
      for (final r in await txn.query(
        'document_items',
        where: 'document_id = ?',
        whereArgs: [originalId],
      ))
        r['id'] as int: r,
    };
    final alreadyReturned = <int, double>{};
    final prevRows = await txn.rawQuery(
      '''
      SELECT di.original_item_id AS oid, COALESCE(SUM(di.quantity), 0) AS q
      FROM document_items di
      JOIN documents d ON d.id = di.document_id
      WHERE d.original_document_id = ? AND d.type = ? AND d.status != ?
        AND di.original_item_id IS NOT NULL
      GROUP BY di.original_item_id
      ''',
      [originalId, doc.type, DocumentStatus.cancelled],
    );
    for (final r in prevRows) {
      alreadyReturned[r['oid'] as int] = (r['q'] as num).toDouble();
    }

    final requested = <int, double>{};
    for (final it in items) {
      final oid = it.originalItemId;
      final orig = oid == null ? null : originalLines[oid];
      if (orig == null ||
          (it.productId != null && it.productId != orig['product_id'])) {
        throw ReturnDocumentException(
          ReturnDocumentException.lineNotInOriginal,
          '$oid',
        );
      }
      MoneyUtils.requireValid(it.quantity, 'Quantity');
      if (it.quantity <= 0) {
        throw const ReturnDocumentException(
          ReturnDocumentException.invalidReturn,
          'quantity must be positive',
        );
      }
      requested[oid!] = (requested[oid] ?? 0) + it.quantity;
    }
    const qtyEps = 1e-9;
    for (final e in requested.entries) {
      final origQty =
          (originalLines[e.key]!['quantity'] as num?)?.toDouble() ?? 0;
      if ((alreadyReturned[e.key] ?? 0) + e.value > origQty + qtyEps) {
        throw ReturnDocumentException(
          ReturnDocumentException.quantityExceeded,
          'line ${e.key}',
        );
      }
    }

    // Lines built from the original line (snapshot preserved). Amounts come
    // from the shared pure [ReturnAllocator] (S2-R1 rules, also used by the
    // UI preview), fed with what active returns already stored so a
    // cancelled return in between cannot make the series drift.
    final digits = Currency.decimalDigitsForCode(doc.currencyCode);
    int minor(Object? v) =>
        MoneyUtils.toMinorUnits((v as num?)?.toDouble() ?? 0, digits);
    final stored = await getReturnStoredAmounts(originalId, doc.type, txn: txn);
    final alloc = ReturnAllocator.allocate(
      digits: digits,
      originalSubtotal: original.subtotal,
      originalDiscount: original.discount,
      originalTax: original.taxAmount,
      originalTotal: original.total,
      originalLines: [
        for (final e in originalLines.entries)
          ReturnAllocLine(
            e.key,
            (e.value['quantity'] as num?)?.toDouble() ?? 0,
            (e.value['total'] as num?)?.toDouble() ?? 0,
          ),
      ],
      alreadyReturned: alreadyReturned,
      requested: [for (final it in items) (it.originalItemId!, it.quantity)],
      storedLine: stored.line,
      storedHeader: stored.header,
    );

    final lines = <DocumentItem>[];
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      final oid = it.originalItemId!;
      final orig = originalLines[oid]!;
      final origQty = (orig['quantity'] as num?)?.toDouble() ?? 0;
      final factor =
          (orig['unit_conversion_factor'] as num?)?.toDouble() ?? 1.0;
      final origBase =
          (orig['base_quantity'] as num?)?.toDouble() ?? origQty * factor;
      lines.add(
        DocumentItem(
          documentId: 0,
          productId: orig['product_id'] as int?,
          description: orig['description'] as String,
          quantity: it.quantity,
          price: (orig['price'] as num?)?.toDouble() ?? 0,
          total: MoneyUtils.fromMinorUnits(alloc.lineMinor[i], digits),
          taxable: (orig['taxable'] as int?) == 1,
          taxRate: (orig['tax_rate'] as num?)?.toDouble(),
          pricingCategory: orig['pricing_category'] as String?,
          saleUnit: orig['sale_unit'] as String?,
          unitConversionFactor: factor,
          baseQuantity: MoneyUtils.round(
            origQty > 0
                ? origBase * it.quantity / origQty
                : it.quantity * factor,
            6,
          ),
          originalItemId: oid,
        ),
      );
    }

    final subMinor = alloc.subtotal;
    final discMinor = alloc.discount;
    final taxMinor = alloc.tax;
    final totalMinor = alloc.total;
    if (subMinor < 0 || discMinor < 0 || taxMinor < 0 || totalMinor < 0) {
      throw const ReturnDocumentException(
        ReturnDocumentException.invalidReturn,
        'original amounts cannot be split into non-negative returns',
      );
    }
    final subtotal = MoneyUtils.fromMinorUnits(subMinor, digits);
    final discount = MoneyUtils.fromMinorUnits(discMinor, digits);
    final taxAmount = MoneyUtils.fromMinorUnits(taxMinor, digits);
    final total = MoneyUtils.fromMinorUnits(totalMinor, digits);
    for (final v in [subtotal, discount, taxAmount, total]) {
      MoneyUtils.requireValid(v, 'Return amount');
    }

    // S2-02 settlement: the return first reduces what is still open on the
    // original (credited to 1130/2110 through a `return_credit` payment row
    // on the original); the excess (original already paid) is refunded in
    // money with [Document.paymentMethod] (default: the original's).
    final appliedMinor = math.max(
      0,
      math.min(minor(original.remaining), totalMinor),
    );
    final refundMinor = totalMinor - appliedMinor;
    // S2-R2: explicit default (cash), never the original's method blindly;
    // paying money back is a payments action.
    final refundMethod = doc.paymentMethod ?? 'cash';
    if (refundMinor > 0) {
      AccessGuard.require(PermissionRegistry.paymentsRecord);
    }

    // Purchase return: stock must be on hand (authoritative validator).
    // A purchase line added `quantity` units to stock (see the purchase
    // branch of insertDocumentWithItems), so its return removes the same.
    if (!isSales) {
      await _assertSaleStockAvailable(txn, [
        for (final l in lines)
          <String, dynamic>{
            'product_id': l.productId,
            'quantity': l.quantity,
            'base_quantity': l.quantity,
          },
      ]);
    }

    final docNumber = await getNextDocumentNumber(txn, doc.type);
    final returnDoc = Document(
      type: doc.type,
      documentNumber: docNumber,
      date: doc.date,
      contactId: original.contactId,
      recipientName: original.recipientName,
      recipientPhone: original.recipientPhone,
      reference: doc.reference,
      subtotal: subtotal,
      discount: discount,
      taxRate: original.taxRate,
      taxAmount: taxAmount,
      total: total,
      paid: MoneyUtils.fromMinorUnits(refundMinor, digits),
      remaining: 0,
      paymentMethod: refundMinor > 0 ? refundMethod : null,
      notes: doc.notes,
      status: DocumentStatus.issued,
      currencyCode: doc.currencyCode,
      originalDocumentId: originalId,
    );
    final docMap = returnDoc.toMap()
      ..['created_by'] = AccessContext.currentUserId
      ..['updated_by'] = AccessContext.currentUserId
      ..['origin_device_id'] = AccessContext.currentDeviceId;
    final docId = await txn.insert('documents', docMap);
    await _lockCurrencyTxn(txn);

    if (appliedMinor > 0) {
      final applied = MoneyUtils.fromMinorUnits(appliedMinor, digits);
      await _insertDocumentPaymentTxn(txn, {
        'document_id': originalId,
        'amount': applied,
        'payment_method': null,
        'date': doc.date.toIso8601String(),
        'notes': null, // S2-R2: the origin says what it is (no English text)
        'receipt_document_id': docId,
        'payment_origin': PaymentOrigin.returnCredit,
      });
      final newPaid = MoneyUtils.round(original.paid + applied, digits);
      await txn.update(
        'documents',
        {
          'paid': newPaid,
          'remaining': MoneyUtils.calculateRemaining(
            original.total,
            newPaid,
            digits,
          ),
          'status': DocumentStatus.fromPayment(
            newPaid,
            original.total,
            decimalDigits: digits,
          ),
        },
        where: 'id = ?',
        whereArgs: [originalId],
      );
    }

    for (final line in lines) {
      double? unitCost;
      final pid = line.productId;
      final orig = originalLines[line.originalItemId]!;
      final stockQty = isSales ? line.effectiveBaseQuantity : line.quantity;
      if (pid != null && stockQty > 0) {
        final pRows = await txn.query(
          'products',
          columns: ['type', 'stock_quantity', 'average_cost', 'cost_status'],
          where: 'id = ?',
          whereArgs: [pid],
        );
        if (pRows.isNotEmpty && pRows.first['type'] == Product.typeProduct) {
          final currentStock =
              (pRows.first['stock_quantity'] as num?)?.toDouble() ?? 0;
          final currentAvg = (pRows.first['average_cost'] as num?)?.toDouble();
          final priorStatus =
              pRows.first['cost_status'] as String? ??
              Product.costStatusUnknown;
          double? newAvg;
          String? newStatus;
          if (isSales) {
            // Cost recorded on the original sale line (per base unit).
            unitCost =
                (orig['unit_cost'] as num?)?.toDouble() ??
                (orig['provisional_unit_cost'] as num?)?.toDouble() ??
                await _originalSaleLineCost(
                  txn,
                  originalId: originalId,
                  productId: pid,
                  originalItemId: line.originalItemId!,
                );
            if (unitCost == null) {
              // Stock comes back at an unknown cost: the average is no
              // longer reliable (same rule as a purchase into unknown cost).
              newStatus = Product.costStatusUnknown;
            } else {
              final r = await _resolveIncomingAverage(
                txn,
                productId: pid,
                currentStock: currentStock,
                currentAvg: currentAvg,
                priorCostStatus: priorStatus,
                incomingQty: stockQty,
                incomingUnitCost: unitCost,
              );
              newAvg = r.avg;
              newStatus = r.status;
            }
          } else {
            // Purchase line cost per purchased unit (same unit as stockQty).
            final r = _resolveOutgoingAverage(
              currentStock: currentStock,
              currentAvg: currentAvg,
              priorCostStatus: priorStatus,
              outgoingQty: stockQty,
              outgoingUnitCost: (orig['unit_cost'] as num?)?.toDouble(),
            );
            unitCost = r.cost; // S2-R2: the cost actually removed
            newAvg = r.avg;
            newStatus = r.status;
          }
          await _insertStockMovement(
            txn,
            applyToProduct: true,
            updateAverageCost: newAvg != null,
            newAverageCost: newAvg,
            newCostStatus: newStatus,
            productId: pid,
            type: isSales
                ? StockMovement.typeSaleReturn
                : StockMovement.typePurchaseReturn,
            quantity: isSales ? stockQty : -stockQty,
            unitCost: unitCost,
            totalCost: unitCost == null ? null : stockQty * unitCost,
            costStatus: unitCost == null
                ? StockMovement.costStatusUnknown
                : StockMovement.costStatusKnown,
            provenance: doc.type,
            referenceDocumentId: docId,
            date: doc.date,
          );
        }
      }
      final row = line.toMap()
        ..remove('id')
        ..['document_id'] = docId
        ..['unit_cost'] = unitCost
        ..['total_cost'] = unitCost == null ? null : stockQty * unitCost;
      await txn.insert('document_items', row);
    }

    final persistedItems = (await txn.query(
      'document_items',
      where: 'document_id = ?',
      whereArgs: [docId],
    )).map(DocumentItem.fromMap).toList();
    // Posting rules for returns arrive in S2-02; PostingService currently
    // produces no drafts for them (docs/DECISIONS.md D-S2-01).
    await JournalWriter.postDocumentIssued(
      txn,
      returnDoc.copyWith(id: docId),
      persistedItems,
    );
    await captureDocumentSealSnapshotTxn(
      txn,
      documentId: docId,
      businessId: businessId,
    );
    await logAuditEvent(
      'return_created',
      entityType: 'document',
      entityId: docId,
      details:
          'type=${doc.type} original=$originalId lines=${lines.length} total=$total',
      txn: txn,
    );
    return docId;
  }

  /// Authoritative single delta routine for stock movements on document edits.
  /// Computes and applies per-product delta between old and new effective quantities
  /// (and costs for purchases) atomically. Metadata-only edits produce zero movements.
  Future<void> _applyDocumentEditStockDeltas(
    DatabaseExecutor txn, {
    required Document oldDoc,
    required Document newDoc,
    required List<Map<String, dynamic>> oldItems,
    required List<DocumentItem> newItems,
    required bool strictStock,
  }) async {
    final oldQtyByProduct = <int, double>{};
    final oldCostByProduct = <int, double>{};
    final oldUnitCostByProduct = <int, double?>{};
    for (final old in oldItems) {
      final pid = old['product_id'] as int?;
      if (pid == null) continue;
      final qty = (old['quantity'] as num?)?.toDouble() ?? 0.0;
      final factor = (old['unit_conversion_factor'] as num?)?.toDouble() ?? 1.0;
      final baseQty =
          (old['base_quantity'] as num?)?.toDouble() ?? (qty * factor);
      final price = (old['price'] as num?)?.toDouble() ?? 0.0;
      if (baseQty > 0) {
        oldQtyByProduct[pid] = (oldQtyByProduct[pid] ?? 0.0) + baseQty;
        oldCostByProduct[pid] = (oldCostByProduct[pid] ?? 0.0) + (qty * price);
      }
      final uCost = (old['unit_cost'] as num?)?.toDouble();
      if (uCost != null) {
        oldUnitCostByProduct[pid] = uCost;
      }
    }

    final newQtyByProduct = <int, double>{};
    final newCostByProduct = <int, double>{};
    for (final newItem in newItems) {
      final pid = newItem.productId;
      if (pid == null) continue;
      final baseQty = newItem.effectiveBaseQuantity;
      final price = newItem.price;
      if (baseQty > 0) {
        newQtyByProduct[pid] = (newQtyByProduct[pid] ?? 0.0) + baseQty;
        newCostByProduct[pid] =
            (newCostByProduct[pid] ?? 0.0) + (newItem.quantity * price);
      }
    }

    final allProductIds = {...oldQtyByProduct.keys, ...newQtyByProduct.keys};

    if (newDoc.type == 'purchase') {
      for (final pid in allProductIds) {
        final oldQty = oldQtyByProduct[pid] ?? 0.0;
        final newQty = newQtyByProduct[pid] ?? 0.0;
        final oldCost = oldCostByProduct[pid] ?? 0.0;
        final newCost = newCostByProduct[pid] ?? 0.0;

        final deltaQty = newQty - oldQty;
        final deltaCost = newCost - oldCost;

        if (deltaQty.abs() < 0.0001 && deltaCost.abs() < 0.0001) {
          continue;
        }

        final pRows = await txn.query(
          'products',
          columns: [
            'name',
            'type',
            'stock_quantity',
            'average_cost',
            'cost_status',
          ],
          where: 'id = ?',
          whereArgs: [pid],
        );
        if (pRows.isEmpty ||
            (pRows.first['type'] as String? ?? 'product') != 'product') {
          continue;
        }

        final name = pRows.first['name'] as String? ?? '';
        final currentStock =
            (pRows.first['stock_quantity'] as num?)?.toDouble() ?? 0.0;
        final currentAvg = (pRows.first['average_cost'] as num?)?.toDouble();
        final currentStatus =
            pRows.first['cost_status'] as String? ?? Product.costStatusUnknown;

        if (deltaQty > 0.0001) {
          final incomingQty = deltaQty;
          final incomingCost = deltaCost;
          final incomingUnitCost = incomingQty > 0
              ? (incomingCost / incomingQty)
              : 0.0;

          final double newAvgCost;
          final String newCostStatus;
          if (currentStatus == Product.costStatusKnown) {
            newAvgCost = InventoryCostingService.calculateNewWeightedAverage(
              currentStock: currentStock,
              currentAvgCost: currentAvg,
              incomingQty: incomingQty,
              incomingUnitCost: incomingUnitCost,
            );
            newCostStatus = Product.costStatusKnown;
          } else if (currentStock <= 0) {
            newAvgCost = incomingUnitCost;
            newCostStatus = Product.costStatusKnown;
          } else {
            newAvgCost = incomingUnitCost;
            newCostStatus = Product.costStatusUnknown;
          }

          final newStock = currentStock + incomingQty;

          await _insertStockMovement(
            txn,
            applyToProduct: true,
            newStockQuantity: newStock,
            updateAverageCost: true,
            newAverageCost: newAvgCost,
            newCostStatus: newCostStatus,
            productId: pid,
            type: StockMovement.typePurchase,
            quantity: incomingQty,
            unitCost: incomingUnitCost,
            totalCost: incomingCost,
            costStatus: newCostStatus,
            provenance: 'purchase_edit',
            referenceDocumentId: newDoc.id,
            date: newDoc.date,
          );
        } else if (deltaQty < -0.0001) {
          final removedQty = -deltaQty;
          final removedCost = -deltaCost;

          if (currentStock < removedQty) {
            throw StateError(
              'Cannot edit purchase for "$name" because subsequent sales or movements consumed this stock '
              '(available: ${FormatUtils.formatQuantity(currentStock)}, purchased: ${FormatUtils.formatQuantity(removedQty)})',
            );
          }

          final newStock = currentStock - removedQty;
          double? newAvgCost = currentAvg;
          String newCostStatus = currentStatus;

          if (newStock <= 0) {
            newAvgCost = null;
            newCostStatus = Product.costStatusUnknown;
          } else if (currentAvg != null &&
              currentStatus == Product.costStatusKnown) {
            final prevVal = currentStock * currentAvg;
            if (prevVal - removedCost < -0.001) {
              throw StateError(
                'Cannot edit purchase for "$name" because subsequent sales or movements consumed this stock value',
              );
            }
            final remainVal = (prevVal - removedCost).clamp(
              0.0,
              double.infinity,
            );
            newAvgCost = remainVal / newStock;
            newCostStatus = (newAvgCost > 0)
                ? Product.costStatusKnown
                : Product.costStatusUnknown;
          }

          final avgUnitCost = removedQty > 0
              ? (removedCost / removedQty)
              : null;
          await _insertStockMovement(
            txn,
            applyToProduct: true,
            newStockQuantity: newStock,
            updateAverageCost: true,
            newAverageCost: newAvgCost,
            newCostStatus: newCostStatus,
            productId: pid,
            type: StockMovement.typeCancellation,
            quantity: -removedQty,
            unitCost: avgUnitCost,
            totalCost: -removedCost,
            costStatus: newCostStatus,
            provenance: 'purchase_reversal',
            referenceDocumentId: newDoc.id,
            date: newDoc.date,
          );
        } else {
          // deltaQty == 0, but deltaCost != 0 (price change only)
          if (currentStock > 0 &&
              currentAvg != null &&
              currentStatus == Product.costStatusKnown) {
            final prevVal = currentStock * currentAvg;
            final newVal = prevVal + deltaCost;
            if (newVal < -0.001) {
              throw StateError(
                'Cannot edit purchase for "$name" because subsequent sales or movements consumed this stock value',
              );
            }
            final newAvgCost = (newVal / currentStock).clamp(
              0.0,
              double.infinity,
            );
            await txn.update(
              'products',
              {'average_cost': newAvgCost},
              where: 'id = ?',
              whereArgs: [pid],
            );
          }
        }
      }
    } else if (newDoc.type == 'invoice') {
      for (final pid in allProductIds) {
        final oldQty = oldQtyByProduct[pid] ?? 0.0;
        final newQty = newQtyByProduct[pid] ?? 0.0;
        final deltaQty = newQty - oldQty;

        if (deltaQty.abs() < 0.0001) {
          continue;
        }

        final pRows = await txn.query(
          'products',
          columns: [
            'name',
            'type',
            'stock_quantity',
            'average_cost',
            'cost_status',
          ],
          where: 'id = ?',
          whereArgs: [pid],
        );
        if (pRows.isEmpty ||
            (pRows.first['type'] as String? ?? 'product') != 'product') {
          continue;
        }

        final currentStock =
            (pRows.first['stock_quantity'] as num?)?.toDouble() ?? 0.0;
        final avgCost = (pRows.first['average_cost'] as num?)?.toDouble();
        final costStatus =
            pRows.first['cost_status'] as String? ?? Product.costStatusUnknown;
        final isCostKnown =
            costStatus == Product.costStatusKnown && avgCost != null;

        if (deltaQty > 0.0001) {
          final double deductQty;
          if (strictStock) {
            deductQty = deltaQty;
          } else {
            deductQty = currentStock > 0
                ? (currentStock >= deltaQty ? deltaQty : currentStock)
                : 0.0;
          }
          final bool isFullyBacked = deductQty >= deltaQty;
          if (deductQty > 0) {
            final movementCost = isCostKnown ? deductQty * avgCost : null;
            final movementCostStatus = isCostKnown
                ? StockMovement.costStatusKnown
                : StockMovement.costStatusUnknown;

            await _insertStockMovement(
              txn,
              applyToProduct: true,
              productId: pid,
              type: StockMovement.typeSale,
              quantity: -deductQty,
              unitCost: isCostKnown ? avgCost : null,
              totalCost: movementCost,
              costStatus: movementCostStatus,
              provenance: isFullyBacked
                  ? 'sales_invoice'
                  : 'sales_invoice_partial',
              referenceDocumentId: newDoc.id,
              date: newDoc.date,
            );
          }
        } else if (deltaQty < -0.0001) {
          // Only units that physically left stock for THIS document/product
          // can come back; lines sold beyond stock (non-strict mode) never
          // deducted the oversold part, so restoring the full delta would
          // create phantom stock.
          final netOutRows = await txn.rawQuery(
            'SELECT COALESCE(SUM(quantity), 0) AS q FROM stock_movements '
            'WHERE reference_document_id = ? AND product_id = ? AND type IN (?, ?)',
            [
              newDoc.id,
              pid,
              StockMovement.typeSale,
              StockMovement.typeCancellation,
            ],
          );
          final netOut = -((netOutRows.first['q'] as num?)?.toDouble() ?? 0.0);
          // Documents issued before movement tracking have no sale movements
          // at all: keep the historical behaviour (restore the full delta).
          final trackedRows = await txn.rawQuery(
            'SELECT COUNT(*) AS c FROM stock_movements '
            'WHERE reference_document_id = ? AND type IN (?, ?)',
            [newDoc.id, StockMovement.typeSale, StockMovement.typeCancellation],
          );
          final isTracked =
              ((trackedRows.first['c'] as num?)?.toInt() ?? 0) > 0;
          // After the edit the line needs `newQty` units; whatever already
          // left stock beyond that comes back, never more than the delta.
          final newQtyForProduct = newQtyByProduct[pid] ?? 0.0;
          final restoreQty = isTracked
              ? math.max(0.0, math.min(-deltaQty, netOut - newQtyForProduct))
              : -deltaQty;
          if (restoreQty <= 0.0001) continue;
          final snapshotUnitCost =
              oldUnitCostByProduct[pid] ?? (isCostKnown ? avgCost : null);
          final isRestoredCostKnown = snapshotUnitCost != null;
          final movementCost = isRestoredCostKnown
              ? restoreQty * snapshotUnitCost
              : null;
          final movementCostStatus = isRestoredCostKnown
              ? StockMovement.costStatusKnown
              : StockMovement.costStatusUnknown;

          await _insertStockMovement(
            txn,
            applyToProduct: true,
            productId: pid,
            type: StockMovement.typeCancellation,
            quantity: restoreQty,
            unitCost: snapshotUnitCost,
            totalCost: movementCost,
            costStatus: movementCostStatus,
            provenance: 'sale_reversal',
            referenceDocumentId: newDoc.id,
            date: newDoc.date,
          );
        }
      }
    }
  }

  Future<void> updateDocumentWithItems(
    Document doc,
    List<DocumentItem> newItems, {
    Contact? contact,
    bool strictStock = true,
    bool overrideCreditLimit = false,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      // S2-01: returns and originals with active returns are not editable yet.
      await _assertNoReturnConflict(txn, doc);
      // S2-R6: an active installment plan is frozen on the invoice total.
      await _assertNoInstallmentPlanTotalChange(txn, doc);
      if (doc.id != null) {
        final stored = await txn.query(
          'documents',
          columns: ['type'],
          where: 'id = ?',
          whereArgs: [doc.id],
        );
        if (stored.isNotEmpty &&
            DocumentTypes.isReturn(stored.first['type'] as String)) {
          throw const ReturnDocumentException(
            ReturnDocumentException.notSupportedYet,
          );
        }
      }
      if (doc.type == 'purchase') {
        AccessGuard.require(PermissionRegistry.purchasesEdit);
      } else {
        AccessGuard.require(PermissionRegistry.salesEdit);
      }

      int? contactId = doc.contactId;
      if (contact != null) {
        if (contact.id == null) {
          // F-11: auto-creating a contact is a contacts.manage action.
          AccessGuard.require(PermissionRegistry.contactsManage);
        }
        contactId = contact.id ?? await txn.insert('contacts', contact.toMap());
      }

      final oldItems = await txn.query(
        'document_items',
        where: 'document_id = ?',
        whereArgs: [doc.id],
      );
      final oldUnitCostByProduct = <int, double?>{};
      final oldProvisionalByProduct = <int, double>{};
      for (final old in oldItems) {
        final pid = old['product_id'] as int?;
        if (pid != null && old['unit_cost'] != null) {
          oldUnitCostByProduct[pid] = (old['unit_cost'] as num).toDouble();
        }
        if (pid != null && old['provisional_unit_cost'] != null) {
          oldProvisionalByProduct[pid] = (old['provisional_unit_cost'] as num)
              .toDouble();
        }
      }
      final existingRows = await txn.query(
        'documents',
        where: 'id = ?',
        whereArgs: [doc.id],
      );
      if (existingRows.isEmpty) throw StateError('Document not found');

      final oldDoc = Document.fromMap(existingRows.first);
      if (oldDoc.equityKind != null) {
        // S3-07: owner equity vouchers are corrected by cancelling them
        // (append-only reversal) and recording a new one.
        throw EquityDocumentException(EquityDocumentException.notEditable);
      }
      await assertPeriodOpen(oldDoc.date, txn: txn);
      await assertPeriodOpen(doc.date, txn: txn);
      final oldType = oldDoc.type;
      final oldStatus = oldDoc.status;

      if (oldType == 'payment_receipt' || oldType == 'expense_voucher') {
        final hasAlloc = await hasActiveAllocations(oldDoc.id!, txn: txn);
        if (hasAlloc) {
          throw StateError(
            'Allocated vouchers cannot be edited. Cancel and re-issue.',
          );
        }
      }

      if (oldStatus == DocumentStatus.cancelled) {
        throw StateError('Cannot edit a cancelled document');
      }
      // S2-06: an invoice with applied deposits keeps its customer and its
      // paid amount (the applications are keyed to both).
      if (oldType == 'invoice' && oldStatus != DocumentStatus.draft) {
        final applied = await _activeDepositApplicationIdsTxn(txn, oldDoc.id!);
        if (applied.isNotEmpty) {
          final digits = Currency.decimalDigitsForCode(oldDoc.currencyCode);
          if (contactId != oldDoc.contactId ||
              MoneyUtils.toMinorUnits(doc.paid, digits) !=
                  MoneyUtils.toMinorUnits(oldDoc.paid, digits)) {
            throw const CustomerDepositException(
              CustomerDepositException.invoiceHasDeposits,
            );
          }
          // S2-R4: an application may not end up dated before its invoice.
          final first = await txn.rawQuery(
            'SELECT MIN(date) AS d FROM document_payments WHERE id IN '
            '(${List.filled(applied.length, '?').join(',')})',
            applied,
          );
          final firstDate = first.first['d'] as String?;
          if (firstDate != null &&
              doc.date.isAfter(DateTime.parse(firstDate))) {
            throw const CustomerDepositException(
              CustomerDepositException.invoiceDateAfterDeposit,
            );
          }
        }
      }
      if (oldStatus != DocumentStatus.draft &&
          doc.status == DocumentStatus.draft) {
        throw StateError('Cannot convert an issued document to draft');
      }
      if (oldStatus != DocumentStatus.draft &&
          doc.currencyCode != oldDoc.currencyCode) {
        throw ArgumentError(
          'Cannot change currency of an issued document (${oldDoc.currencyCode} to ${doc.currencyCode}).',
        );
      }

      if ((oldType == 'payment_receipt' || oldType == 'expense_voucher') &&
          doc.relatedDocumentId != oldDoc.relatedDocumentId) {
        throw StateError(
          'Cannot reassign an existing payment receipt or expense voucher to a different parent document.',
        );
      }

      final bRows = await txn.query('businesses', limit: 1);
      final baseCurrency = bRows.isNotEmpty
          ? (bRows.first['currency_code'] as String? ?? 'SDG')
          : 'SDG';
      final isTaxesEnabled =
          bRows.isNotEmpty && (bRows.first['taxes_enabled'] as int? ?? 0) == 1;
      final isPricesIncludeTax =
          bRows.isNotEmpty &&
          (bRows.first['prices_include_tax'] as int? ?? 0) == 1;
      final businessFallbackTaxRate = bRows.isNotEmpty
          ? (bRows.first['tax_rate'] as num?)?.toDouble() ?? 0.0
          : 0.0;

      final newIsDraft = doc.status == DocumentStatus.draft;
      // S2-R5: same legacy draft-linked receipt guard as issueDocument.
      if (oldStatus == DocumentStatus.draft &&
          !newIsDraft &&
          oldType == 'invoice') {
        final linked = await txn.query(
          'documents',
          columns: ['id'],
          where:
              "type = 'payment_receipt' AND related_document_id = ? "
              'AND status NOT IN (?, ?)',
          whereArgs: [
            oldDoc.id,
            DocumentStatus.draft,
            DocumentStatus.cancelled,
          ],
          limit: 1,
        );
        if (linked.isNotEmpty) {
          throw const CustomerDepositException(
            CustomerDepositException.draftInvoiceReceipt,
          );
        }
      }
      if (oldStatus == DocumentStatus.draft && !newIsDraft) {
        if (doc.currencyCode != baseCurrency) {
          throw ArgumentError(
            'Cannot finalize draft with currency (${doc.currencyCode}) that does not match business base currency ($baseCurrency).',
          );
        }
      }
      if (!newIsDraft || doc.paid > 0) {
        await _lockCurrencyTxn(txn);
      }

      // Authoritative stock availability check before any writes or reversals occur
      if (doc.type == 'invoice' && !newIsDraft && strictStock) {
        await _assertSaleStockAvailable(txn, newItems, documentId: doc.id);
      }

      final oldWasIssued =
          (oldType == 'invoice' || oldType == 'purchase') &&
          oldStatus != DocumentStatus.draft &&
          oldStatus != DocumentStatus.cancelled;
      final newIsIssued =
          (doc.type == 'invoice' || doc.type == 'purchase') &&
          !newIsDraft &&
          doc.status != DocumentStatus.cancelled;

      if (oldWasIssued && newIsIssued) {
        await _applyDocumentEditStockDeltas(
          txn,
          oldDoc: oldDoc,
          newDoc: doc,
          oldItems: oldItems,
          newItems: newItems,
          strictStock: strictStock,
        );
      }

      double effectiveSubtotal = doc.subtotal;
      double effectiveTotal = doc.total;
      double effectivePaid = doc.paid;
      double effectiveRemaining = doc.remaining;
      String effectiveStatus = doc.status;

      if (doc.type == 'payment_receipt' || doc.type == 'expense_voucher') {
        final decimalDigits = Currency.decimalDigitsForCode(doc.currencyCode);
        final canonicalAmount = MoneyUtils.round(doc.paid, decimalDigits);
        if (canonicalAmount <= 0) {
          throw ArgumentError('Payment amount must be greater than zero');
        }

        final paymentRows = await txn.query(
          'document_payments',
          where: 'receipt_document_id = ?',
          whereArgs: [doc.id],
        );

        if (paymentRows.isNotEmpty) {
          final pRow = paymentRows.first;
          final oldAmount = (pRow['amount'] as num).toDouble();
          final amountDiff = canonicalAmount - oldAmount;

          if (oldDoc.relatedDocumentId != null) {
            final parentRows = await txn.query(
              'documents',
              where: 'id = ?',
              whereArgs: [oldDoc.relatedDocumentId],
            );
            if (parentRows.isNotEmpty) {
              final parent = Document.fromMap(parentRows.first);
              if (parent.status == DocumentStatus.cancelled) {
                throw StateError(
                  'Cannot modify payment for a cancelled parent document',
                );
              }
              final parentDecimalDigits = Currency.decimalDigitsForCode(
                parent.currencyCode,
              );
              final newParentPaid = MoneyUtils.round(
                parent.paid + amountDiff,
                parentDecimalDigits,
              );
              if (newParentPaid < 0) {
                throw StateError(
                  'Updated payment amount would result in negative paid balance on parent document',
                );
              }
              if (MoneyUtils.isOverpayment(
                newParentPaid,
                parent.total,
                parentDecimalDigits,
              )) {
                throw StateError(
                  'Updated payment amount exceeds parent document remaining balance',
                );
              }
              final newParentRemaining = MoneyUtils.calculateRemaining(
                parent.total,
                newParentPaid,
                parentDecimalDigits,
              );
              final newParentStatus = DocumentStatus.fromPayment(
                newParentPaid,
                parent.total,
                decimalDigits: parentDecimalDigits,
              );

              await txn.update(
                'documents',
                {
                  'paid': newParentPaid,
                  'remaining': newParentRemaining,
                  'status': newParentStatus,
                },
                where: 'id = ?',
                whereArgs: [oldDoc.relatedDocumentId],
              );
            }
          }

          await txn.update(
            'document_payments',
            {
              'amount': canonicalAmount,
              'payment_method': doc.paymentMethod,
              'date': doc.date.toIso8601String(),
              'notes': doc.notes,
              'payment_origin': PaymentOrigin.receipt,
            },
            where: 'id = ?',
            whereArgs: [pRow['id']],
          );
          // S2-R6: a changed amount is money recorded now (cash shifts).
          if (amountDiff.abs() > 1e-9) {
            await _restampPaymentTxn(txn, pRow['id'] as int);
          }
        }

        effectivePaid = canonicalAmount;
        effectiveRemaining = 0.0;
        effectiveSubtotal = canonicalAmount;
        effectiveTotal = canonicalAmount;
        effectiveStatus = DocumentStatus.issued;
      } else if (doc.type == 'invoice' || doc.type == 'purchase') {
        final decimalDigits = Currency.decimalDigitsForCode(doc.currencyCode);
        final canonicalIncomingPaid = MoneyUtils.round(doc.paid, decimalDigits);
        final canonicalOldPaid = MoneyUtils.round(oldDoc.paid, decimalDigits);
        final canonicalIncomingTotal = MoneyUtils.round(
          doc.total,
          decimalDigits,
        );
        final canonicalOldTotal = MoneyUtils.round(oldDoc.total, decimalDigits);
        final epsilon = 1.0 / math.pow(10, decimalDigits + 1);

        if (canonicalIncomingPaid < 0) {
          throw ArgumentError('Paid amount cannot be negative');
        }
        if (MoneyUtils.isOverpayment(
          canonicalIncomingPaid,
          canonicalIncomingTotal,
          decimalDigits,
        )) {
          throw ArgumentError('Paid amount cannot exceed total');
        }

        if (oldStatus == DocumentStatus.draft &&
            doc.status == DocumentStatus.draft) {
          effectivePaid = canonicalIncomingPaid;
          effectiveRemaining = MoneyUtils.calculateRemaining(
            canonicalIncomingTotal,
            canonicalIncomingPaid,
            decimalDigits,
          );
          effectiveStatus = DocumentStatus.draft;
        } else {
          final paymentRows = await txn.query(
            'document_payments',
            where: 'document_id = ?',
            whereArgs: [doc.id],
            orderBy: 'id ASC',
          );

          final totalExistingLedgerPaid = MoneyUtils.round(
            paymentRows.fold<double>(
              0.0,
              (sum, r) => sum + ((r['amount'] as num?)?.toDouble() ?? 0.0),
            ),
            decimalDigits,
          );

          final isUserAlteringPaid =
              (canonicalIncomingPaid - canonicalOldPaid).abs() > epsilon;
          final isUserAlteringTotal =
              (canonicalIncomingTotal - canonicalOldTotal).abs() > epsilon;
          final isLedgerDiscrepant =
              (canonicalOldPaid - totalExistingLedgerPaid).abs() > epsilon;

          // 1. Genuine upfront rows: explicitly recorded upfront down-payments (must have no linked receipt)
          final upfrontRows = paymentRows
              .where(
                (r) =>
                    r['payment_origin'] == PaymentOrigin.upfront &&
                    r['receipt_document_id'] == null,
              )
              .toList();

          // 2. Receipt and reversal rows: associated with payment receipts or expense vouchers
          final linkedReceiptRows = paymentRows
              .where(
                (r) =>
                    r['receipt_document_id'] != null ||
                    r['payment_origin'] == PaymentOrigin.receipt ||
                    r['payment_origin'] == PaymentOrigin.reversal,
              )
              .toList();

          // 3. Unclassified legacy rows: rows from older versions where payment_origin is NULL and receipt_document_id is NULL
          final unclassifiedLegacyRows = paymentRows
              .where(
                (r) =>
                    r['receipt_document_id'] == null &&
                    r['payment_origin'] == null,
              )
              .toList();

          final netLinkedReceiptPaid = MoneyUtils.round(
            linkedReceiptRows.fold<double>(
              0.0,
              (sum, r) => sum + ((r['amount'] as num?)?.toDouble() ?? 0.0),
            ),
            decimalDigits,
          );

          if (!isUserAlteringPaid) {
            // S3-R1 (P1-2): the journal re-posts the upfront settlement with
            // the document's method while the derived ledger reads the
            // payment row's method: a method-only edit must move the row
            // too, or both sides post to different money accounts.
            if ((oldDoc.paymentMethod ?? '') != (doc.paymentMethod ?? '') &&
                (upfrontRows.isNotEmpty || unclassifiedLegacyRows.isNotEmpty)) {
              if (isLedgerDiscrepant ||
                  upfrontRows.length != 1 ||
                  unclassifiedLegacyRows.isNotEmpty) {
                throw StateError(
                  'Cannot change the payment method: the upfront payment '
                  'records cannot be updated safely. Please review payment '
                  'records.',
                );
              }
              await txn.update(
                'document_payments',
                {'payment_method': doc.paymentMethod},
                where: 'id = ?',
                whereArgs: [upfrontRows.first['id']],
              );
            }
            // User did NOT modify the paid amount.
            if (isLedgerDiscrepant) {
              // Document has pre-existing discrepancy between documents.paid and document_payments.
              if (isUserAlteringTotal) {
                // Modifying total requires computing remaining, which cannot be done reliably without choosing a balance.
                throw StateError(
                  'Cannot modify financial totals: document has discrepant payment records (document paid: $canonicalOldPaid, recorded payments: $totalExistingLedgerPaid). Please resolve payment records before modifying totals.',
                );
              }
              // Harmless non-financial edit (notes, contact, date, items with identical total):
              // NEVER fabricate, mutate, or delete payment rows. Preserve existing financial values intact!
              effectivePaid = oldDoc.paid;
              effectiveRemaining = oldDoc.remaining;
              effectiveStatus = oldDoc.status;
            } else {
              // Clean document (ledger matches documents.paid).
              if (MoneyUtils.isOverpayment(
                totalExistingLedgerPaid,
                canonicalIncomingTotal,
                decimalDigits,
              )) {
                throw StateError(
                  'Cannot reduce total ($canonicalIncomingTotal) below recorded payments ($totalExistingLedgerPaid). '
                  'Please refund or reverse payments first.',
                );
              }

              effectivePaid = totalExistingLedgerPaid;
              effectiveRemaining = MoneyUtils.calculateRemaining(
                canonicalIncomingTotal,
                totalExistingLedgerPaid,
                decimalDigits,
              );
              effectiveStatus = DocumentStatus.fromPayment(
                totalExistingLedgerPaid,
                canonicalIncomingTotal,
                decimalDigits: decimalDigits,
              );
            }
          } else {
            // User actively attempted to alter the paid amount.
            AccessGuard.require(PermissionRegistry.paymentsRecord);
            if (isLedgerDiscrepant) {
              throw StateError(
                'Cannot modify paid amount: document has discrepant payment records (document paid: $canonicalOldPaid, recorded payments: $totalExistingLedgerPaid). Please review payment records.',
              );
            }

            if (unclassifiedLegacyRows.isNotEmpty) {
              throw StateError(
                'Cannot modify paid amount: document contains legacy unclassified payment records. '
                'Please record payments via payment receipts instead.',
              );
            }

            if (netLinkedReceiptPaid > epsilon) {
              throw StateError(
                'Cannot modify paid amount directly on a document with active linked payment receipts/vouchers '
                '(active receipts total: $netLinkedReceiptPaid). '
                'Please record, cancel, or delete payment receipts instead.',
              );
            }

            if (upfrontRows.length > 1) {
              throw StateError(
                'Cannot modify paid amount: multiple historical upfront payment records exist. '
                'Please review payment records.',
              );
            }

            if (canonicalIncomingPaid == 0) {
              if (upfrontRows.isNotEmpty) {
                await txn.delete(
                  'document_payments',
                  where: 'id = ?',
                  whereArgs: [upfrontRows.first['id']],
                );
              }
            } else {
              if (upfrontRows.isNotEmpty) {
                await txn.update(
                  'document_payments',
                  {
                    'amount': canonicalIncomingPaid,
                    'payment_method': doc.paymentMethod,
                    'date': doc.date.toIso8601String(),
                    'payment_origin': PaymentOrigin.upfront,
                  },
                  where: 'id = ?',
                  whereArgs: [upfrontRows.first['id']],
                );
                // S2-R6: a changed amount is money recorded now.
                final oldUpfront =
                    (upfrontRows.first['amount'] as num?)?.toDouble() ?? 0.0;
                if ((oldUpfront - canonicalIncomingPaid).abs() > 1e-9) {
                  await _restampPaymentTxn(txn, upfrontRows.first['id'] as int);
                }
                if (canonicalIncomingPaid > 0) {
                  await _lockCurrencyTxn(txn);
                }
              } else {
                await _insertDocumentPaymentTxn(txn, {
                  'document_id': doc.id,
                  'amount': canonicalIncomingPaid,
                  'payment_method': doc.paymentMethod,
                  'date': doc.date.toIso8601String(),
                  'notes': doc.type == 'invoice'
                      ? 'Initial payment'
                      : 'Initial purchase payment',
                  'receipt_document_id': null,
                  'payment_origin': PaymentOrigin.upfront,
                });
              }
            }

            effectivePaid = canonicalIncomingPaid;
            effectiveRemaining = MoneyUtils.calculateRemaining(
              canonicalIncomingTotal,
              canonicalIncomingPaid,
              decimalDigits,
            );
            effectiveStatus = DocumentStatus.fromPayment(
              canonicalIncomingPaid,
              canonicalIncomingTotal,
              decimalDigits: decimalDigits,
            );
          }
        }
      }

      await txn.update(
        'documents',
        {
          'type': doc.type,
          'document_number': doc.documentNumber,
          'date': doc.date.toIso8601String(),
          'contact_id': contactId,
          'recipient_name': contact?.name ?? doc.recipientName,
          'recipient_phone': contact?.phone ?? doc.recipientPhone,
          'subtotal': effectiveSubtotal,
          'discount': doc.discount,
          'tax_rate': doc.taxRate,
          'tax_amount': doc.taxAmount,
          'total': effectiveTotal,
          'paid': effectivePaid,
          'remaining': effectiveRemaining,
          'payment_method': doc.paymentMethod,
          'valid_until': doc.validUntil?.toIso8601String(),
          'notes': doc.notes,
          'related_document_id': doc.relatedDocumentId,
          'status': effectiveStatus,
          'currency_code': doc.currencyCode,
          'updated_by': AccessContext.currentUserId,
        },
        where: 'id = ?',
        whereArgs: [doc.id],
      );

      // S2-06: a receipt edit or a draft invoice issued (its linked
      // receipts stop being deposits) must not undo applied deposits.
      if (oldType == 'payment_receipt' || oldType == 'invoice') {
        await _assertDepositBalanceTxn(txn, oldDoc.contactId);
      }

      // S2-04: only credit added by this edit is checked.
      await _enforceCreditLimitTxn(
        txn,
        doc.id!,
        previousRemaining:
            oldType == 'invoice' &&
                oldStatus != DocumentStatus.draft &&
                oldStatus != DocumentStatus.cancelled
            ? oldDoc.remaining
            : 0,
        override: overrideCreditLimit,
      );

      await txn.delete(
        'document_items',
        where: 'document_id = ?',
        whereArgs: [doc.id],
      );

      for (final item in newItems) {
        double? itemUnitCost;
        double? itemProvisionalUnitCost;
        double? itemTotalCost;

        if (item.productId != null && item.quantity > 0) {
          if (!oldWasIssued && newIsIssued) {
            if (doc.type == 'invoice') {
              final pRows = await txn.query(
                'products',
                columns: [
                  'type',
                  'stock_quantity',
                  'average_cost',
                  'cost_status',
                ],
                where: 'id = ?',
                whereArgs: [item.productId],
              );
              if (pRows.isNotEmpty && pRows.first['type'] == 'product') {
                final currentStock =
                    (pRows.first['stock_quantity'] as num?)?.toDouble() ?? 0;
                final avgCost = (pRows.first['average_cost'] as num?)
                    ?.toDouble();
                final costStatus =
                    pRows.first['cost_status'] as String? ??
                    Product.costStatusUnknown;
                final isCostKnown =
                    costStatus == Product.costStatusKnown && avgCost != null;

                final effectiveBaseQty = item.effectiveBaseQuantity;
                final double deductQty;
                if (strictStock) {
                  deductQty = effectiveBaseQty;
                } else {
                  deductQty = currentStock > 0
                      ? (currentStock >= effectiveBaseQty
                            ? effectiveBaseQty
                            : currentStock)
                      : 0.0;
                }
                final bool isFullyBacked = deductQty >= effectiveBaseQty;
                if (!isFullyBacked) {
                  itemProvisionalUnitCost = isCostKnown
                      ? avgCost
                      : await _lastKnownUnitCost(txn, item.productId!);
                }
                if (deductQty <= 0) {
                  // Fully oversold line: nothing leaves physical stock, but a zero-quantity
                  // marker movement records that this document HAS been processed by the
                  // movement-tracked flow, so cancelling it never takes the legacy
                  // 'restore item quantities' path and inflates stock.
                  await _insertStockMovement(
                    txn,
                    productId: item.productId!,
                    type: StockMovement.typeSale,
                    quantity: 0,
                    costStatus: StockMovement.costStatusUnknown,
                    provenance: 'sales_invoice_oversold',
                    referenceDocumentId: doc.id,
                    date: doc.date,
                  );
                }
                if (deductQty > 0) {
                  // If stock was partially oversold, cost for the whole line is incomplete
                  // and must NOT be marked as fully trusted on document_items.
                  itemUnitCost = (isCostKnown && isFullyBacked)
                      ? avgCost
                      : null;
                  itemTotalCost = (isCostKnown && isFullyBacked)
                      ? effectiveBaseQty * avgCost
                      : null;
                  final movementCost = isCostKnown ? deductQty * avgCost : null;
                  final movementCostStatus = isCostKnown
                      ? StockMovement.costStatusKnown
                      : StockMovement.costStatusUnknown;

                  await _insertStockMovement(
                    txn,
                    applyToProduct: true,
                    productId: item.productId!,
                    type: StockMovement.typeSale,
                    quantity: -deductQty,
                    unitCost: isCostKnown ? avgCost : null,
                    totalCost: movementCost,
                    costStatus: movementCostStatus,
                    provenance: isFullyBacked
                        ? 'sales_invoice'
                        : 'sales_invoice_partial',
                    referenceDocumentId: doc.id,
                    date: doc.date,
                  );
                }
              }
            } else if (doc.type == 'purchase') {
              final pRows = await txn.query(
                'products',
                columns: [
                  'type',
                  'stock_quantity',
                  'average_cost',
                  'cost_status',
                ],
                where: 'id = ?',
                whereArgs: [item.productId],
              );
              if (pRows.isNotEmpty && pRows.first['type'] == 'product') {
                final currentStock =
                    (pRows.first['stock_quantity'] as num?)?.toDouble() ?? 0.0;
                final currentAvg = (pRows.first['average_cost'] as num?)
                    ?.toDouble();
                final priorCostStatus =
                    pRows.first['cost_status'] as String? ??
                    Product.costStatusUnknown;

                final incomingQty = item.quantity;
                final incomingUnitCost =
                    InventoryCostingService.resolvePurchaseNetUnitCost(
                      price: item.price,
                      taxRate: item.taxRate,
                      isTaxesEnabled: isTaxesEnabled,
                      isPricesIncludeTax: isPricesIncludeTax,
                      docTaxAmount: doc.taxAmount,
                      docFallbackTaxRate: doc.taxRate > 0
                          ? doc.taxRate
                          : businessFallbackTaxRate,
                      isTaxable: item.taxable,
                    );
                itemUnitCost = incomingUnitCost;
                itemTotalCost = incomingQty * incomingUnitCost;

                final double newAvgCost;
                final String newCostStatus;
                if (priorCostStatus == Product.costStatusKnown) {
                  newAvgCost =
                      InventoryCostingService.calculateNewWeightedAverage(
                        currentStock: currentStock,
                        currentAvgCost: currentAvg,
                        incomingQty: incomingQty,
                        incomingUnitCost: incomingUnitCost,
                      );
                  newCostStatus = Product.costStatusKnown;
                } else if (currentStock <= 0) {
                  final movementSumRows = await txn.rawQuery(
                    'SELECT COALESCE(SUM(quantity), 0) AS total_qty FROM stock_movements WHERE product_id = ?',
                    [item.productId],
                  );
                  final movementTotal =
                      (movementSumRows.first['total_qty'] as num).toDouble();
                  final isCleanLedger =
                      (movementTotal - currentStock).abs() <= 0.001 &&
                      movementTotal >= -0.0001;

                  final unknownCostRows = await txn.rawQuery(
                    "SELECT 1 FROM stock_movements WHERE product_id = ? AND (cost_status != '${StockMovement.costStatusKnown}' OR unit_cost IS NULL) LIMIT 1",
                    [item.productId],
                  );
                  final hasUnknownHistory = unknownCostRows.isNotEmpty;

                  if (isCleanLedger && !hasUnknownHistory) {
                    newAvgCost = incomingUnitCost;
                    newCostStatus = Product.costStatusKnown;
                  } else {
                    newAvgCost = incomingUnitCost;
                    newCostStatus = Product.costStatusUnknown;
                  }
                } else {
                  newAvgCost = incomingUnitCost;
                  newCostStatus = Product.costStatusUnknown;
                }

                await _insertStockMovement(
                  txn,
                  applyToProduct: true,
                  newStockQuantity: currentStock + incomingQty,
                  updateAverageCost: true,
                  newAverageCost: newAvgCost,
                  newCostStatus: newCostStatus,
                  productId: item.productId!,
                  type: StockMovement.typePurchase,
                  quantity: incomingQty,
                  unitCost: incomingUnitCost,
                  totalCost: itemTotalCost,
                  costStatus: StockMovement.costStatusKnown,
                  provenance: 'purchase_document',
                  referenceDocumentId: doc.id,
                  date: doc.date,
                );
              }
            }
          } else if (oldWasIssued && newIsIssued) {
            // Document was already issued; stock deltas were applied in _applyDocumentEditStockDeltas.
            if (doc.type == 'invoice') {
              final pRows = await txn.query(
                'products',
                columns: ['average_cost', 'cost_status'],
                where: 'id = ?',
                whereArgs: [item.productId],
              );
              if (pRows.isNotEmpty) {
                final avgCost = (pRows.first['average_cost'] as num?)
                    ?.toDouble();
                final costStatus =
                    pRows.first['cost_status'] as String? ??
                    Product.costStatusUnknown;
                final snapshotCost = oldUnitCostByProduct[item.productId];
                final effectiveCost =
                    snapshotCost ??
                    (costStatus == Product.costStatusKnown ? avgCost : null);
                if (effectiveCost != null) {
                  itemUnitCost = effectiveCost;
                  itemTotalCost = item.effectiveBaseQuantity * effectiveCost;
                } else {
                  // keep the sale-time estimate of a formerly oversold line
                  itemProvisionalUnitCost =
                      oldProvisionalByProduct[item.productId];
                }
              }
            } else if (doc.type == 'purchase') {
              final netPrice =
                  InventoryCostingService.resolvePurchaseNetUnitCost(
                    price: item.price,
                    taxRate: item.taxRate,
                    isTaxesEnabled: isTaxesEnabled,
                    isPricesIncludeTax: isPricesIncludeTax,
                    docTaxAmount: doc.taxAmount,
                    docFallbackTaxRate: doc.taxRate > 0
                        ? doc.taxRate
                        : businessFallbackTaxRate,
                    isTaxable: item.taxable,
                  );
              itemUnitCost = netPrice;
              itemTotalCost = item.quantity * netPrice;
            }
          }
        }

        await txn.insert('document_items', {
          'document_id': doc.id,
          'product_id': item.productId,
          'description': item.description,
          'quantity': item.quantity,
          'price': item.price,
          'total': item.total,
          'taxable': item.taxable ? 1 : 0,
          'tax_rate': item.taxRate,
          'unit_cost': itemUnitCost,
          'total_cost': itemTotalCost,
          'provisional_unit_cost': itemProvisionalUnitCost,
          'pricing_category': item.pricingCategory,
          'sale_unit': item.saleUnit,
          'unit_conversion_factor': item.unitConversionFactor,
          'base_quantity': item.effectiveBaseQuantity,
        });
      }

      // S3-R1 (P2): a draft is recorded (money account per method, shift
      // window) when it is issued, not when the draft was typed. Stamped
      // before posting so the journal and the derived ledger resolve the
      // same account.
      if (oldDoc.status == DocumentStatus.draft &&
          effectiveStatus != DocumentStatus.draft &&
          effectiveStatus != DocumentStatus.cancelled) {
        await _restampDocumentTxn(txn, doc.id!);
      }

      final shadowEnabled = await isJournalShadowWriteEnabled(txn: txn);
      if (shadowEnabled) {
        final wasIssued =
            oldDoc.status != DocumentStatus.draft &&
            oldDoc.status != DocumentStatus.cancelled &&
            oldDoc.type != 'quotation';
        final isIssued =
            effectiveStatus != DocumentStatus.draft &&
            effectiveStatus != DocumentStatus.cancelled &&
            doc.type != 'quotation';

        if (!wasIssued && isIssued) {
          final itemRows = await txn.query(
            'document_items',
            where: 'document_id = ?',
            whereArgs: [doc.id],
          );
          final persistedItems = itemRows.map(DocumentItem.fromMap).toList();
          final finalDoc = doc.copyWith(
            paid: effectivePaid,
            remaining: effectiveRemaining,
            status: effectiveStatus,
            subtotal: effectiveSubtotal,
            total: effectiveTotal,
          );
          await JournalWriter.postDocumentIssued(txn, finalDoc, persistedItems);
        } else if (wasIssued && isIssued) {
          final isMetadataOnly = _isMetadataOnlyDocumentEdit(
            oldDoc: oldDoc,
            newDoc: doc,
            oldItems: oldItems,
            newItems: newItems,
            effectivePaid: effectivePaid,
            effectiveTotal: effectiveTotal,
            effectiveSubtotal: effectiveSubtotal,
          );

          if (!isMetadataOnly) {
            await JournalWriter.reverseDocument(
              txn,
              doc.id!,
              reverseLinkedPayments: false,
            );
            final itemRows = await txn.query(
              'document_items',
              where: 'document_id = ?',
              whereArgs: [doc.id],
            );
            final persistedItems = itemRows.map(DocumentItem.fromMap).toList();
            final finalDoc = doc.copyWith(
              paid: effectivePaid,
              remaining: effectiveRemaining,
              status: effectiveStatus,
              subtotal: effectiveSubtotal,
              total: effectiveTotal,
            );
            await JournalWriter.postDocumentIssued(
              txn,
              finalDoc,
              persistedItems,
            );
          }
        }
      }

      await logAuditEvent(
        'document_edited',
        entityType: 'document',
        entityId: doc.id,
        details: 'type=${doc.type} num=${doc.documentNumber}',
        txn: txn,
      );
    });
  }

  bool _isMetadataOnlyDocumentEdit({
    required Document oldDoc,
    required Document newDoc,
    required List<Map<String, Object?>> oldItems,
    required List<DocumentItem> newItems,
    required double effectivePaid,
    required double effectiveTotal,
    required double effectiveSubtotal,
  }) {
    if (oldDoc.date != newDoc.date) return false;
    if (oldDoc.paymentMethod != newDoc.paymentMethod) return false;
    if (oldDoc.contactId != newDoc.contactId) return false;
    if ((oldDoc.total - effectiveTotal).abs() > 1e-6) return false;
    if ((oldDoc.subtotal - effectiveSubtotal).abs() > 1e-6) return false;
    if ((oldDoc.taxAmount - newDoc.taxAmount).abs() > 1e-6) return false;
    if ((oldDoc.paid - effectivePaid).abs() > 1e-6) return false;
    if (oldDoc.status != newDoc.status) return false;

    if (oldItems.length != newItems.length) return false;
    for (var i = 0; i < oldItems.length; i++) {
      final o = oldItems[i];
      final n = newItems[i];
      final oProductId = o['product_id'] as int?;
      final oQty = (o['quantity'] as num?)?.toDouble() ?? 0.0;
      final oPrice = (o['price'] as num?)?.toDouble() ?? 0.0;
      final oTotal = (o['total'] as num?)?.toDouble() ?? 0.0;
      final oSaleUnit = o['sale_unit'] as String?;
      final oFactor = (o['unit_conversion_factor'] as num?)?.toDouble() ?? 1.0;

      if (oProductId != n.productId) return false;
      if ((oQty - n.quantity).abs() > 1e-6) return false;
      if ((oPrice - n.price).abs() > 1e-6) return false;
      if ((oTotal - n.total).abs() > 1e-6) return false;
      if (oSaleUnit != n.saleUnit) return false;
      if ((oFactor - n.unitConversionFactor).abs() > 1e-6) return false;
    }
    return true;
  }

  Future<int> deleteDocument(int id) async {
    final db = await database;
    return db.transaction((txn) async {
      final docRows = await txn.query(
        'documents',
        where: 'id = ?',
        whereArgs: [id],
      );
      if (docRows.isEmpty) return 0;
      final doc = Document.fromMap(docRows.first);
      if (doc.type == 'purchase') {
        AccessGuard.require(PermissionRegistry.purchasesDelete);
      } else {
        AccessGuard.require(PermissionRegistry.salesDelete);
      }
      await assertPeriodOpen(doc.date, txn: txn);

      // Payment receipts & expense vouchers: block hard deletion if financial ledger history exists.
      // Financial history must remain intact and auditable; cancellations must be used instead.
      if (doc.type == 'payment_receipt' || doc.type == 'expense_voucher') {
        final paymentHistory = await txn.query(
          'document_payments',
          columns: ['id'],
          where: 'receipt_document_id = ?',
          whereArgs: [id],
          limit: 1,
        );
        if (paymentHistory.isNotEmpty) {
          throw StateError(
            'Cannot delete ${doc.type} with recorded payment history. Please cancel the document instead to preserve accounting records.',
          );
        }
      }

      // Guard against deleting an invoice or purchase with active payment receipts/vouchers or payment history
      if (doc.type == 'invoice' || doc.type == 'purchase') {
        final activeReceipts = await txn.rawQuery(
          '''
          SELECT DISTINCT d.document_number
          FROM document_payments dp
          JOIN documents d ON dp.receipt_document_id = d.id
          WHERE dp.document_id = ?
            AND (dp.payment_origin IS NULL OR dp.payment_origin != ?)
            AND dp.amount > 0
            AND d.status != ?
          UNION
          SELECT document_number
          FROM documents
          WHERE related_document_id = ?
            AND type IN ('payment_receipt', 'expense_voucher')
            AND status != ?
        ''',
          [
            id,
            PaymentOrigin.reversal,
            DocumentStatus.cancelled,
            id,
            DocumentStatus.cancelled,
          ],
        );
        if (activeReceipts.isNotEmpty) {
          final receiptNums = activeReceipts
              .map((r) => r['document_number'] as String)
              .join(', ');
          throw StateError(
            'Cannot delete document with active payment receipts/vouchers ($receiptNums). Please cancel or delete the receipts first.',
          );
        }

        final paymentHistory = await txn.query(
          'document_payments',
          columns: ['id'],
          where: 'document_id = ?',
          whereArgs: [id],
          limit: 1,
        );
        if (paymentHistory.isNotEmpty || doc.paid > 0) {
          throw StateError(
            'Cannot delete ${doc.type} with recorded payment history. Please cancel the document instead to preserve accounting records.',
          );
        }
      }

      // F-06: only drafts, quotations and custom (non-posting) documents may
      // be hard-deleted. Issued/paid/cancelled financial documents keep their
      // number and audit trail and are cancelled (reversal) instead.
      final isHardDeletable =
          doc.status == DocumentStatus.draft ||
          doc.type == 'quotation' ||
          doc.type == 'custom';
      if (!isHardDeletable) {
        throw StateError(
          doc.status == DocumentStatus.cancelled
              ? 'Cancelled documents are kept for the accounting record and cannot be deleted (${doc.type}).'
              : 'Cannot delete an issued ${doc.type}. Please cancel the document instead to preserve accounting records.',
        );
      }

      // S1-08: only drafts/quotations/custom docs reach this point (see the
      // hard-delete guard above); they never moved stock, so there is nothing
      // to revert and no stock_movements row to remove.

      // Guard against deleting an invoice or purchase with active payment receipts/vouchers
      if (doc.type == 'invoice' || doc.type == 'purchase') {
        final activeReceipts = await txn.query(
          'documents',
          columns: ['id', 'document_number'],
          where:
              "related_document_id = ? AND type IN ('payment_receipt', 'expense_voucher') AND status != '${DocumentStatus.cancelled}'",
          whereArgs: [id],
        );
        if (activeReceipts.isNotEmpty) {
          final receiptNums = activeReceipts
              .map((r) => r['document_number'] as String)
              .join(', ');
          throw StateError(
            'Cannot delete document with active payment receipts/vouchers ($receiptNums). Please cancel or delete the receipts first.',
          );
        }
      }

      // Nullify related_document_id on any documents that reference this one.
      // Without this, the FK constraint prevents deletion when other documents
      // (e.g. payment receipts) still point to this document.
      await txn.rawUpdate(
        'UPDATE documents SET related_document_id = NULL WHERE related_document_id = ?',
        [id],
      );

      await JournalWriter.reverseDocument(
        txn,
        id,
        memo: 'Document hard deleted',
      );

      return txn.delete('documents', where: 'id = ?', whereArgs: [id]);
    });
  }

  Future<void> cancelDocument(
    int id, {
    String? refundStatus,
    String? refundNotes,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      final docRows = await txn.query(
        'documents',
        where: 'id = ?',
        whereArgs: [id],
      );
      if (docRows.isEmpty) return;
      final doc = Document.fromMap(docRows.first);
      if (doc.type == 'purchase' || doc.type == DocumentTypes.purchaseReturn) {
        AccessGuard.require(PermissionRegistry.purchasesCancel);
      } else {
        AccessGuard.require(PermissionRegistry.salesCancel);
      }
      if (refundStatus != null) {
        AccessGuard.require(PermissionRegistry.salesRefund);
      }
      // S3-R2: owner equity vouchers / opening balances are cancelled only
      // by users allowed to record them.
      if (doc.equityKind == openingEquityKind) {
        AccessGuard.require(PermissionRegistry.accountsOpeningBalances);
      } else if (doc.equityKind != null) {
        AccessGuard.require(PermissionRegistry.equityRecord);
      }
      await assertPeriodOpen(doc.date, txn: txn);

      if (doc.status == DocumentStatus.cancelled) {
        throw StateError('Document is already cancelled');
      }
      // S2-02: a return cancels through its own path; an original with
      // active returns would restore returned stock twice (still refused).
      if (DocumentTypes.isReturn(doc.type)) {
        await _cancelReturnTxn(txn, doc);
        return;
      }
      await _assertNoReturnConflict(txn, doc);

      // Payment receipts & expense vouchers: reverse allocations and cancel
      if (doc.type == 'payment_receipt' || doc.type == 'expense_voucher') {
        await _reverseReceiptPayment(txn, id);
        // S2-06: a deposit already applied to invoices cannot vanish.
        if (doc.type == 'payment_receipt') {
          await _assertDepositBalanceTxn(txn, doc.contactId);
        }
        return;
      }

      // Guard against cancelling an invoice or purchase with active payment receipts/vouchers
      if (doc.type == 'invoice' || doc.type == 'purchase') {
        final activeReceipts = await txn.rawQuery(
          '''
          SELECT DISTINCT d.document_number
          FROM document_payments dp
          JOIN documents d ON dp.receipt_document_id = d.id
          WHERE dp.document_id = ?
            AND (dp.payment_origin IS NULL OR dp.payment_origin != ?)
            AND dp.amount > 0
            AND d.status != ?
          UNION
          SELECT document_number
          FROM documents
          WHERE related_document_id = ?
            AND type IN ('payment_receipt', 'expense_voucher')
            AND status != ?
        ''',
          [
            id,
            PaymentOrigin.reversal,
            DocumentStatus.cancelled,
            id,
            DocumentStatus.cancelled,
          ],
        );
        if (activeReceipts.isNotEmpty) {
          final receiptNums = activeReceipts
              .map((r) => r['document_number'] as String)
              .join(', ');
          throw StateError(
            'Cannot cancel document with active payment receipts/vouchers ($receiptNums). Please cancel or delete the receipts first.',
          );
        }
      }

      // S2-06: deposits applied to the invoice go back to the customer's
      // deposit balance (append-only reversal of each application).
      var cancelledPaid = doc.paid;
      if (doc.type == 'invoice') {
        for (final pid in await _activeDepositApplicationIdsTxn(txn, id)) {
          await _cancelDepositApplicationTxn(txn, pid);
        }
        final again = await txn.query(
          'documents',
          columns: ['paid'],
          where: 'id = ?',
          whereArgs: [id],
        );
        cancelledPaid = (again.first['paid'] as num?)?.toDouble() ?? 0.0;
      }

      final affectsStock =
          (doc.type == 'invoice' || doc.type == 'purchase') &&
          doc.status != DocumentStatus.draft;
      if (affectsStock) {
        final items = await txn.query(
          'document_items',
          where: 'document_id = ?',
          whereArgs: [id],
        );

        if (doc.type == 'purchase') {
          final netPurchaseQtyByProduct = <int, double>{};
          final netPurchaseCostByProduct = <int, double?>{};
          final movements = await txn.query(
            'stock_movements',
            where: 'reference_document_id = ?',
            whereArgs: [id],
          );
          if (movements.isNotEmpty) {
            for (final m in movements) {
              final productId = m['product_id'] as int;
              final mType = m['type'] as String;
              final mQty = (m['quantity'] as num).toDouble();
              final uCost = (m['unit_cost'] as num?)?.toDouble();
              final tCost =
                  (m['total_cost'] as num?)?.toDouble() ??
                  (uCost != null ? mQty * uCost : null);
              if (mType == StockMovement.typePurchase) {
                netPurchaseQtyByProduct[productId] =
                    (netPurchaseQtyByProduct[productId] ?? 0.0) + mQty;
                if (tCost != null) {
                  netPurchaseCostByProduct[productId] =
                      (netPurchaseCostByProduct[productId] ?? 0.0) + tCost;
                }
              } else if (mType == StockMovement.typeCancellation && mQty < 0) {
                netPurchaseQtyByProduct[productId] =
                    (netPurchaseQtyByProduct[productId] ?? 0.0) + mQty;
                if (tCost != null) {
                  netPurchaseCostByProduct[productId] =
                      (netPurchaseCostByProduct[productId] ?? 0.0) + tCost;
                }
              }
            }
          } else {
            for (final item in items) {
              final productId = item['product_id'] as int?;
              final qty = (item['quantity'] as num?)?.toDouble() ?? 0;
              final price = (item['price'] as num?)?.toDouble();
              if (productId == null || qty <= 0) continue;
              netPurchaseQtyByProduct[productId] =
                  (netPurchaseQtyByProduct[productId] ?? 0.0) + qty;
              if (price != null) {
                netPurchaseCostByProduct[productId] =
                    (netPurchaseCostByProduct[productId] ?? 0.0) +
                    (qty * price);
              }
            }
          }

          for (final entry in netPurchaseQtyByProduct.entries) {
            final productId = entry.key;
            final netQty = entry.value;
            if (netQty <= 0) continue;
            final pRows = await txn.query(
              'products',
              columns: [
                'name',
                'type',
                'stock_quantity',
                'average_cost',
                'cost_status',
              ],
              where: 'id = ?',
              whereArgs: [productId],
            );
            if (pRows.isNotEmpty &&
                (pRows.first['type'] as String? ?? 'product') == 'product') {
              final name = pRows.first['name'] as String? ?? '';
              final stock =
                  (pRows.first['stock_quantity'] as num?)?.toDouble() ?? 0.0;
              if (stock < netQty) {
                throw StateError(
                  'Insufficient stock to cancel purchase for "$name": available ${FormatUtils.formatQuantity(stock)}, required ${FormatUtils.formatQuantity(netQty)}',
                );
              }

              final currentAvg = (pRows.first['average_cost'] as num?)
                  ?.toDouble();
              final currentStatus =
                  pRows.first['cost_status'] as String? ??
                  Product.costStatusUnknown;
              final removedCost = netPurchaseCostByProduct[productId];
              final newStock = stock - netQty;

              double? newAvgCost = currentAvg;
              String newCostStatus = currentStatus;

              if (newStock <= 0) {
                newAvgCost = null;
                newCostStatus = Product.costStatusUnknown;
              } else if (currentAvg != null && removedCost != null) {
                final prevVal = stock * currentAvg;
                if (prevVal - removedCost < -0.001) {
                  throw StateError(
                    'Cannot cancel purchase for "$name" because subsequent sales or movements consumed this stock',
                  );
                }
                final remainVal = (prevVal - removedCost).clamp(
                  0.0,
                  double.infinity,
                );
                newAvgCost = remainVal / newStock;
                newCostStatus = (newAvgCost > 0)
                    ? Product.costStatusKnown
                    : Product.costStatusUnknown;
              }

              final avgUnitCost = (removedCost != null && netQty > 0)
                  ? removedCost / netQty
                  : null;
              await _insertStockMovement(
                txn,
                applyToProduct: true,
                newStockQuantity: newStock,
                updateAverageCost: true,
                newAverageCost: newAvgCost,
                newCostStatus: newCostStatus,
                productId: productId,
                type: StockMovement.typeCancellation,
                quantity: -netQty,
                unitCost: avgUnitCost,
                totalCost: removedCost != null ? -removedCost : null,
                costStatus: newCostStatus,
                provenance: 'purchase_cancellation',
                referenceDocumentId: id,
                date: doc.date,
              );
            }
          }
        } else if (doc.type == 'invoice') {
          final movements = await txn.query(
            'stock_movements',
            where: 'reference_document_id = ? AND type IN (?, ?)',
            whereArgs: [
              id,
              StockMovement.typeSale,
              StockMovement.typeCancellation,
            ],
          );
          if (movements.isNotEmpty) {
            final netSalesQtyByProduct = <int, double>{};
            final lastCostByProduct = <int, double?>{};
            final lastStatusByProduct = <int, String>{};

            for (final m in movements) {
              final productId = m['product_id'] as int;
              final mQty = (m['quantity'] as num).toDouble();
              netSalesQtyByProduct[productId] =
                  (netSalesQtyByProduct[productId] ?? 0.0) + mQty;
              if (m['unit_cost'] != null) {
                lastCostByProduct[productId] = (m['unit_cost'] as num)
                    .toDouble();
              }
              if (m['cost_status'] != null) {
                lastStatusByProduct[productId] = m['cost_status'] as String;
              }
            }

            for (final entry in netSalesQtyByProduct.entries) {
              final productId = entry.key;
              final netQty = entry.value;
              final revertQty = -netQty;
              if (revertQty > 0) {
                final unitCost = lastCostByProduct[productId];
                final totalCost = unitCost != null
                    ? revertQty * unitCost
                    : null;
                final costStatus =
                    lastStatusByProduct[productId] ??
                    StockMovement.costStatusUnknown;

                await _insertStockMovement(
                  txn,
                  applyToProduct: true,
                  productId: productId,
                  type: StockMovement.typeCancellation,
                  quantity: revertQty,
                  unitCost: unitCost,
                  totalCost: totalCost,
                  costStatus: costStatus,
                  provenance: 'sale_cancellation',
                  referenceDocumentId: id,
                  date: doc.date,
                );
              }
            }
          } else {
            for (final item in items) {
              final productId = item['product_id'] as int?;
              final qty = (item['quantity'] as num?)?.toDouble() ?? 0;
              final factor =
                  (item['unit_conversion_factor'] as num?)?.toDouble() ?? 1.0;
              final baseQty =
                  (item['base_quantity'] as num?)?.toDouble() ?? (qty * factor);
              if (productId != null && baseQty > 0) {
                await _insertStockMovement(
                  txn,
                  applyToProduct: true,
                  productId: productId,
                  type: StockMovement.typeCancellation,
                  quantity: baseQty,
                  unitCost: (item['unit_cost'] as num?)?.toDouble(),
                  totalCost: (item['total_cost'] as num?)?.toDouble(),
                  costStatus: StockMovement.costStatusUnknown,
                  provenance: 'sale_cancellation_legacy',
                  referenceDocumentId: id,
                  date: doc.date,
                );
              }
            }
          }
        }
      }

      await txn.update(
        'documents',
        {
          'status': DocumentStatus.cancelled,
          'updated_by': AccessContext.currentUserId,
        },
        where: 'id = ?',
        whereArgs: [id],
      );

      await JournalWriter.reverseDocument(txn, id);

      if (refundStatus != null && cancelledPaid > 0) {
        await logAuditEvent(
          'document_refund_status',
          entityType: 'document',
          entityId: id,
          details: jsonEncode({
            'status': refundStatus,
            'amount': cancelledPaid,
            'currency': doc.currencyCode,
            'doc_type': doc.type,
            if (refundNotes != null && refundNotes.isNotEmpty)
              'notes': refundNotes,
          }),
          txn: txn,
        );
      }
    });
  }

  /// Updates or records a document refund status for an existing document.
  Future<void> updateDocumentRefundStatus({
    required int documentId,
    required String status,
    String? notes,
  }) async {
    AccessGuard.require(PermissionRegistry.salesRefund);
    final db = await database;
    final docRows = await db.query(
      'documents',
      columns: ['id', 'type', 'paid', 'currency_code'],
      where: 'id = ?',
      whereArgs: [documentId],
    );
    if (docRows.isEmpty) throw StateError('Document not found');
    final r = docRows.first;
    await logAuditEvent(
      'document_refund_status',
      entityType: 'document',
      entityId: documentId,
      details: jsonEncode({
        'status': status,
        'amount': (r['paid'] as num?)?.toDouble() ?? 0.0,
        'currency': (r['currency_code'] as String?) ?? 'SDG',
        'doc_type': r['type'] as String?,
        if (notes != null && notes.isNotEmpty) 'notes': notes,
      }),
    );
  }

  /// Queries the latest refund status recorded for a document in audit_log.
  Future<Map<String, dynamic>?> getLatestDocumentRefundStatus(
    int documentId,
  ) async {
    final db = await database;
    final rows = await db.query(
      'audit_log',
      where:
          "entity_type = 'document' AND entity_id = ? AND action = 'document_refund_status'",
      whereArgs: [documentId],
      orderBy: 'id DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    try {
      final detailsStr = row['details'] as String?;
      final details = detailsStr != null
          ? jsonDecode(detailsStr) as Map<String, dynamic>
          : <String, dynamic>{};
      return {
        'status': details['status'] as String?,
        'amount': (details['amount'] as num?)?.toDouble(),
        'currency': details['currency'] as String?,
        'timestamp': DateTime.tryParse(row['timestamp'] as String? ?? ''),
        'notes': details['notes'] as String?,
      };
    } catch (_) {
      return {
        'status': null,
        'timestamp': DateTime.tryParse(row['timestamp'] as String? ?? ''),
      };
    }
  }

  /// Checks whether an issued voucher has active allocations recorded in document_payments.
  Future<bool> hasActiveAllocations(
    int voucherId, {
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? await database;
    final rows = await exec.rawQuery(
      '''
      SELECT 1 FROM document_payments
      WHERE receipt_document_id = ?
        AND (payment_origin IS NULL OR payment_origin != ?)
        AND amount > 0
      LIMIT 1
    ''',
      [voucherId, PaymentOrigin.reversal],
    );
    return rows.isNotEmpty;
  }

  /// Authoritative automatic FIFO allocation for customer receipts and supplier payments.
  /// Allocates [voucher.total] across eligible open invoices (for payment_receipt) or
  /// purchases (for expense_voucher) in deterministic FIFO order (date ASC, id ASC).
  Future<void> _allocateVoucherFifoTxn(
    DatabaseExecutor txn,
    Document voucher,
  ) async {
    if (voucher.id == null) {
      throw StateError('Cannot allocate a voucher without an ID');
    }
    if (voucher.contactId == null) {
      // Standalone / no-contact voucher: independent behavior preserved
      return;
    }

    final targetType = voucher.type == 'payment_receipt'
        ? 'invoice'
        : (voucher.type == 'expense_voucher' ? 'purchase' : null);
    if (targetType == null) return;

    // Contact verification
    final contactRows = await txn.query(
      'contacts',
      where: 'id = ?',
      whereArgs: [voucher.contactId],
    );
    if (contactRows.isEmpty) {
      throw StateError('Contact with ID ${voucher.contactId} not found.');
    }
    final contactType = contactRows.first['type'] as String? ?? 'customer';
    if (voucher.type == 'payment_receipt' && contactType != 'customer') {
      throw ArgumentError(
        'Payment receipts can only be allocated to customer contacts.',
      );
    }
    if (voucher.type == 'expense_voucher' && contactType != 'supplier') {
      throw ArgumentError(
        'Expense vouchers can only be allocated to supplier contacts.',
      );
    }

    final decimalDigits = Currency.decimalDigitsForCode(voucher.currencyCode);
    final voucherTotal = MoneyUtils.round(voucher.total, decimalDigits);
    if (voucherTotal <= 0) {
      throw ArgumentError('Voucher amount must be greater than zero.');
    }

    // 1. Fetch all non-draft, non-cancelled open documents for this contact and targetType
    final allOpenRows = await txn.query(
      'documents',
      where:
          "contact_id = ? AND type = ? AND status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}', '${DocumentStatus.paid}') AND remaining > 0",
      whereArgs: [voucher.contactId, targetType],
      orderBy: 'date ASC, id ASC',
    );

    if (allOpenRows.isEmpty) {
      // If there are no open documents to allocate against,
      // it remains an unallocated customer deposit (advance).
      return;
    }

    // 2. Currency segregation check
    final foreignCurrencyRows = allOpenRows
        .where(
          (r) =>
              (r['currency_code'] as String? ?? 'SDG') != voucher.currencyCode,
        )
        .toList();
    if (foreignCurrencyRows.isNotEmpty &&
        !allOpenRows.any(
          (r) =>
              (r['currency_code'] as String? ?? 'SDG') == voucher.currencyCode,
        )) {
      throw ArgumentError(
        'Voucher currency (${voucher.currencyCode}) does not match outstanding currency.',
      );
    }

    final eligibleRows = allOpenRows
        .where(
          (r) =>
              (r['currency_code'] as String? ?? 'SDG') == voucher.currencyCode,
        )
        .toList();
    if (eligibleRows.isEmpty) {
      throw StateError(
        'No eligible outstanding $targetType documents found in currency ${voucher.currencyCode}.',
      );
    }

    // 3. Overpayment calculation & strict rejection
    double totalOutstanding = 0.0;
    for (final r in eligibleRows) {
      totalOutstanding += (r['remaining'] as num).toDouble();
    }
    totalOutstanding = MoneyUtils.round(totalOutstanding, decimalDigits);

    if (MoneyUtils.isOverpayment(
      voucherTotal,
      totalOutstanding,
      decimalDigits,
    )) {
      throw ArgumentError(
        'Voucher amount ($voucherTotal) exceeds total outstanding balance ($totalOutstanding). Overpayment is not allowed.',
      );
    }

    // 4. FIFO Allocation loop
    double unallocated = voucherTotal;
    for (final target in eligibleRows) {
      if (unallocated <= 0) break;
      final targetId = target['id'] as int;
      final targetTotal = (target['total'] as num).toDouble();
      final targetPaid = (target['paid'] as num).toDouble();
      final targetRemaining = (target['remaining'] as num).toDouble();

      final allocAmount = MoneyUtils.round(
        math.min(unallocated, targetRemaining),
        decimalDigits,
      );
      if (allocAmount <= 0) continue;

      // Insert document_payments row
      await _insertDocumentPaymentTxn(txn, {
        'document_id': targetId,
        'amount': allocAmount,
        'payment_method': voucher.paymentMethod,
        'date': voucher.date.toIso8601String(),
        'notes': voucher.notes,
        'receipt_document_id': voucher.id,
        'reference': voucher.reference,
        'payment_origin': PaymentOrigin.receipt,
      });

      // Update target document paid, remaining, and status
      final newPaid = MoneyUtils.round(targetPaid + allocAmount, decimalDigits);
      final newRemaining = MoneyUtils.calculateRemaining(
        targetTotal,
        newPaid,
        decimalDigits,
      );
      final newStatus = DocumentStatus.fromPayment(
        newPaid,
        targetTotal,
        decimalDigits: decimalDigits,
      );

      await txn.update(
        'documents',
        {'paid': newPaid, 'remaining': newRemaining, 'status': newStatus},
        where: 'id = ?',
        whereArgs: [targetId],
      );

      unallocated = MoneyUtils.round(unallocated - allocAmount, decimalDigits);
    }

    if (unallocated > 0) {
      throw StateError(
        'Failed to fully allocate voucher. Unallocated remainder: $unallocated',
      );
    }
  }

  // ========== Customer deposits (S2-06) ==========

  /// Journal `source_type` of a deposit application (keyed by payment row).
  static const String depositApplicationSourceType = 'deposit_application';

  /// Unapplied customer deposit balance (account 2130) of [contactId] in the
  /// base currency. Receipts follow the derived-ledger rule
  /// (`LedgerBuilder._receipt`): a receipt is a deposit when it is linked to
  /// a cancelled/draft invoice, or has a customer, no parent and no active
  /// allocation; minus deposit applications net of their reversals.
  Future<double> getCustomerDepositBalance(
    int contactId, {
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? await database;
    final b = await exec.query(
      'businesses',
      columns: ['currency_code'],
      limit: 1,
    );
    final base = b.isNotEmpty
        ? (b.first['currency_code'] as String? ?? 'SDG')
        : 'SDG';
    final rows = await exec.rawQuery(
      '''
      SELECT
        (SELECT COALESCE(SUM(r.total), 0) $_depositReceiptsSql) AS taken,
        (SELECT COALESCE(SUM(dp.amount), 0) FROM document_payments dp
          JOIN documents i ON i.id = dp.document_id
          WHERE dp.payment_origin IN ('${PaymentOrigin.depositApplied}', '${PaymentOrigin.depositReversal}')
            AND i.contact_id = ?) AS applied
      ''',
      [contactId, base, contactId],
    );
    final taken = (rows.first['taken'] as num?)?.toDouble() ?? 0.0;
    final applied = (rows.first['applied'] as num?)?.toDouble() ?? 0.0;
    return MoneyUtils.round(
      taken - applied,
      Currency.decimalDigitsForCode(base),
    );
  }

  /// FROM/WHERE of the receipts that are customer deposits (params:
  /// contact id, base currency). Shared by the balance and the timeline.
  static const String _depositReceiptsSql =
      '''
          FROM documents r
          LEFT JOIN documents p ON p.id = r.related_document_id
          WHERE r.type = 'payment_receipt' AND r.contact_id = ?
            AND r.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
            AND (r.currency_code = ? OR r.currency_code IS NULL OR r.currency_code = '')
            AND (
              (r.related_document_id IS NOT NULL AND p.type = 'invoice'
                AND p.status IN ('${DocumentStatus.cancelled}', '${DocumentStatus.draft}'))
              OR (r.related_document_id IS NULL AND NOT EXISTS (
                SELECT 1 FROM document_payments x
                WHERE x.receipt_document_id = r.id
                  AND (x.payment_origin IS NULL OR x.payment_origin != '${PaymentOrigin.reversal}')
                  AND x.amount > 0))
            )''';

  /// S2-R4: the deposit balance of [contactId] must never be negative at any
  /// point in time: receipts count from their date, applications (and
  /// their reversals) from theirs. Throws [CustomerDepositException] with
  /// [code] otherwise.
  Future<void> _assertDepositTimelineTxn(
    DatabaseExecutor txn,
    int contactId, {
    String code = CustomerDepositException.depositInUse,
  }) async {
    final b = await txn.query(
      'businesses',
      columns: ['currency_code'],
      limit: 1,
    );
    final base = b.isNotEmpty
        ? (b.first['currency_code'] as String? ?? 'SDG')
        : 'SDG';
    final digits = Currency.decimalDigitsForCode(base);
    final receipts = await txn.rawQuery(
      'SELECT r.date AS d, r.total AS a $_depositReceiptsSql',
      [contactId, base],
    );
    final uses = await txn.rawQuery(
      '''
      SELECT dp.date AS d, dp.amount AS a FROM document_payments dp
      JOIN documents i ON i.id = dp.document_id
      WHERE dp.payment_origin IN ('${PaymentOrigin.depositApplied}', '${PaymentOrigin.depositReversal}')
        AND i.contact_id = ?
      ''',
      [contactId],
    );
    final byDate = <String, int>{};
    for (final r in receipts) {
      final k = r['d'] as String;
      byDate[k] =
          (byDate[k] ?? 0) +
          MoneyUtils.toMinorUnits((r['a'] as num).toDouble(), digits);
    }
    for (final u in uses) {
      final k = u['d'] as String;
      byDate[k] =
          (byDate[k] ?? 0) -
          MoneyUtils.toMinorUnits((u['a'] as num).toDouble(), digits);
    }
    var running = 0;
    for (final k in byDate.keys.toList()..sort()) {
      running += byDate[k]!;
      if (running < 0) throw CustomerDepositException(code, k);
    }
  }

  /// Ids of the `deposit_applied` rows of [invoiceId] not yet reversed.
  Future<List<int>> _activeDepositApplicationIdsTxn(
    DatabaseExecutor txn,
    int invoiceId,
  ) async {
    final rows = await txn.rawQuery(
      '''
      SELECT a.id FROM document_payments a
      WHERE a.document_id = ? AND a.payment_origin = ? AND a.amount > 0
        AND NOT EXISTS (
          SELECT 1 FROM document_payments r
          WHERE r.payment_origin = ? AND r.reverses_payment_id = a.id)
      ORDER BY a.id ASC
      ''',
      [invoiceId, PaymentOrigin.depositApplied, PaymentOrigin.depositReversal],
    );
    return rows.map((r) => r['id'] as int).toList();
  }

  /// Active (not cancelled) deposit applications of [invoiceId].
  Future<List<DocumentPayment>> getActiveDepositApplications(
    int invoiceId,
  ) async {
    final db = await database;
    final ids = await _activeDepositApplicationIdsTxn(db, invoiceId);
    if (ids.isEmpty) return const [];
    final rows = await db.query(
      'document_payments',
      where: 'id IN (${List.filled(ids.length, '?').join(',')})',
      whereArgs: ids,
      orderBy: 'id ASC',
    );
    return rows.map(DocumentPayment.fromMap).toList();
  }

  /// Post-condition: the deposit balance of [contactId] is not negative
  /// (a receipt cancel/edit would otherwise take back money already applied).
  Future<void> _assertDepositBalanceTxn(
    DatabaseExecutor txn,
    int? contactId,
  ) async {
    if (contactId == null) return;
    final bal = await getCustomerDepositBalance(contactId, txn: txn);
    final digits = await _baseCurrencyDigits(txn);
    if (MoneyUtils.toMinorUnits(bal, digits) < 0) {
      throw const CustomerDepositException(
        CustomerDepositException.depositInUse,
      );
    }
    await _assertDepositTimelineTxn(txn, contactId);
  }

  /// Applies [amount] of the customer's unapplied deposit (2130) to the
  /// issued invoice [invoiceId]: a non-cash `deposit_applied` payment row
  /// (excluded from cash reports), the invoice's paid/remaining/status, and
  /// an append-only journal entry Dr 2130 / Cr 1130 (`deposit_application`,
  /// keyed by the payment row id) dated at the application date (now, or
  /// the invoice date when later). Requires `sales.apply_deposit`; period
  /// lock honoured; audited. Returns the payment row id.
  Future<int> applyCustomerDeposit({
    required int invoiceId,
    required double amount,
    DateTime? date,
  }) async {
    AccessGuard.require(PermissionRegistry.salesApplyDeposit);
    MoneyUtils.requireValid(amount, 'Deposit amount');
    final db = await database;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'documents',
        where: 'id = ?',
        whereArgs: [invoiceId],
      );
      if (rows.isEmpty) {
        throw const CustomerDepositException(
          CustomerDepositException.invalidInvoice,
        );
      }
      final inv = Document.fromMap(rows.first);
      final b = await txn.query(
        'businesses',
        columns: ['currency_code'],
        limit: 1,
      );
      final base = b.isNotEmpty
          ? (b.first['currency_code'] as String? ?? 'SDG')
          : 'SDG';
      if (inv.type != 'invoice' ||
          inv.contactId == null ||
          inv.status == DocumentStatus.draft ||
          inv.status == DocumentStatus.cancelled ||
          inv.currencyCode != base) {
        throw const CustomerDepositException(
          CustomerDepositException.invalidInvoice,
        );
      }
      final digits = Currency.decimalDigitsForCode(base);
      final amt = MoneyUtils.round(amount, digits);
      final amtMinor = MoneyUtils.toMinorUnits(amt, digits);
      if (amtMinor <= 0) {
        throw const CustomerDepositException(
          CustomerDepositException.invalidAmount,
        );
      }
      if (amtMinor > MoneyUtils.toMinorUnits(inv.remaining, digits)) {
        throw const CustomerDepositException(
          CustomerDepositException.exceedsRemaining,
        );
      }
      final balance = await getCustomerDepositBalance(inv.contactId!, txn: txn);
      if (amtMinor > MoneyUtils.toMinorUnits(balance, digits)) {
        throw const CustomerDepositException(
          CustomerDepositException.exceedsBalance,
        );
      }
      final now = DateTime.now();
      var on = date ?? now;
      if (on.isBefore(inv.date)) on = inv.date;
      await assertPeriodOpen(on, txn: txn);

      final rowId = await _insertDocumentPaymentTxn(txn, {
        'document_id': invoiceId,
        'amount': amt,
        'payment_method': null,
        'date': on.toIso8601String(),
        'notes': null,
        'receipt_document_id': null,
        'payment_origin': PaymentOrigin.depositApplied,
      });
      // S2-R4: the deposit must exist on the application date (a receipt
      // dated later cannot fund it).
      await _assertDepositTimelineTxn(
        txn,
        inv.contactId!,
        code: CustomerDepositException.exceedsBalance,
      );
      final newPaid = MoneyUtils.round(inv.paid + amt, digits);
      await txn.update(
        'documents',
        {
          'paid': newPaid,
          'remaining': MoneyUtils.calculateRemaining(
            inv.total,
            newPaid,
            digits,
          ),
          'status': DocumentStatus.fromPayment(
            newPaid,
            inv.total,
            decimalDigits: digits,
          ),
          'updated_by': AccessContext.currentUserId,
        },
        where: 'id = ?',
        whereArgs: [invoiceId],
      );
      await JournalWriter.postDraftIsolated(
        txn,
        JournalEntryDraft(
          entryNo: 'JE-DEP-$rowId-${now.microsecondsSinceEpoch}',
          effectiveDate: on,
          postedAt: now,
          sourceType: depositApplicationSourceType,
          sourceId: rowId,
          memo: 'Deposit applied to ${inv.documentNumber}',
          lines: [
            JournalLineDraft(
              accountCode: '2130',
              debitMinor: amtMinor,
              contactId: inv.contactId,
            ),
            JournalLineDraft(
              accountCode: '1130',
              creditMinor: amtMinor,
              contactId: inv.contactId,
            ),
          ],
        ),
        operation: 'deposit_applied',
      );
      await AuditService.instance.logEvent(
        txn,
        'customer_deposit_applied',
        entityType: 'document',
        entityId: invoiceId,
        details:
            'document=${inv.documentNumber} payment=$rowId amount=$amt '
            'contact=${inv.contactId} deposit_before=$balance',
      );
      return rowId;
    });
  }

  /// Cancels a deposit application: the amount returns to the customer's
  /// deposit balance. Append-only: a `deposit_reversal` row and a journal
  /// reversal dated at the application date. Requires `sales.apply_deposit`.
  Future<void> cancelDepositApplication(int paymentId) async {
    AccessGuard.require(PermissionRegistry.salesApplyDeposit);
    final db = await database;
    await db.transaction((txn) => _cancelDepositApplicationTxn(txn, paymentId));
  }

  Future<void> _cancelDepositApplicationTxn(
    DatabaseExecutor txn,
    int paymentId,
  ) async {
    final rows = await txn.query(
      'document_payments',
      where: 'id = ? AND payment_origin = ?',
      whereArgs: [paymentId, PaymentOrigin.depositApplied],
    );
    if (rows.isEmpty) {
      throw const CustomerDepositException(CustomerDepositException.notFound);
    }
    final p = DocumentPayment.fromMap(rows.first);
    final rev = await txn.query(
      'document_payments',
      columns: ['id'],
      where: 'payment_origin = ? AND reverses_payment_id = ?',
      whereArgs: [PaymentOrigin.depositReversal, paymentId],
      limit: 1,
    );
    if (rev.isNotEmpty) {
      throw const CustomerDepositException(
        CustomerDepositException.alreadyReversed,
      );
    }
    await assertPeriodOpen(p.date, txn: txn);
    final invRows = await txn.query(
      'documents',
      where: 'id = ?',
      whereArgs: [p.documentId],
    );
    final inv = Document.fromMap(invRows.first);
    final digits = Currency.decimalDigitsForCode(inv.currencyCode);

    await _insertDocumentPaymentTxn(txn, {
      'document_id': p.documentId,
      'amount': -p.amount,
      'payment_method': null,
      'date': p.date.toIso8601String(),
      'notes': null,
      'receipt_document_id': null,
      'payment_origin': PaymentOrigin.depositReversal,
      'reverses_payment_id': paymentId,
    });
    if (inv.status != DocumentStatus.cancelled) {
      final newPaid = math.max(
        0.0,
        MoneyUtils.round(inv.paid - p.amount, digits),
      );
      await txn.update(
        'documents',
        {
          'paid': newPaid,
          'remaining': MoneyUtils.calculateRemaining(
            inv.total,
            newPaid,
            digits,
          ),
          'status': DocumentStatus.fromPayment(
            newPaid,
            inv.total,
            decimalDigits: digits,
          ),
        },
        where: 'id = ?',
        whereArgs: [p.documentId],
      );
    }
    await JournalWriter.reverseSourceEntries(
      txn,
      sourceType: depositApplicationSourceType,
      sourceId: paymentId,
      memo: 'Deposit application cancelled ${inv.documentNumber}',
    );
    await AuditService.instance.logEvent(
      txn,
      'customer_deposit_application_cancelled',
      entityType: 'document',
      entityId: p.documentId,
      details:
          'document=${inv.documentNumber} payment=$paymentId amount=${p.amount}',
    );
  }

  Future<void> _reverseReceiptPayment(
    DatabaseExecutor txn,
    int receiptId,
  ) async {
    final receiptRows = await txn.query(
      'documents',
      where: 'id = ?',
      whereArgs: [receiptId],
    );
    if (receiptRows.isEmpty) return;
    final receipt = Document.fromMap(receiptRows.first);
    await assertPeriodOpen(receipt.date, txn: txn);

    final paymentRows = await txn.query(
      'document_payments',
      where: 'receipt_document_id = ?',
      whereArgs: [receiptId],
      orderBy: 'id ASC',
    );

    // Group active positive allocations by document_id
    final activeAllocations = paymentRows.where((r) {
      final origin = r['payment_origin'] as String?;
      final amount = (r['amount'] as num?)?.toDouble() ?? 0.0;
      return origin != PaymentOrigin.reversal && amount > 0;
    }).toList();

    final allocationsByDocId = <int, double>{};
    for (final r in activeAllocations) {
      final docId = r['document_id'] as int;
      final amt = (r['amount'] as num).toDouble();
      allocationsByDocId[docId] = (allocationsByDocId[docId] ?? 0.0) + amt;
    }

    // Support legacy vouchers where allocations were not in document_payments but relatedDocumentId was set
    if (allocationsByDocId.isEmpty && receipt.relatedDocumentId != null) {
      allocationsByDocId[receipt.relatedDocumentId!] = receipt.total;
    }

    final docNum = receipt.documentNumber.isNotEmpty
        ? receipt.documentNumber
        : receiptId.toString();
    final docType = receipt.type;

    for (final entry in allocationsByDocId.entries) {
      final targetId = entry.key;
      final targetRows = await txn.query(
        'documents',
        where: 'id = ?',
        whereArgs: [targetId],
      );
      if (targetRows.isEmpty) continue;
      final target = Document.fromMap(targetRows.first);
      final decimalDigits = Currency.decimalDigitsForCode(target.currencyCode);
      final canonicalReverse = MoneyUtils.round(entry.value, decimalDigits);

      if (canonicalReverse > 0) {
        // Auditable reversal entry in document_payments linked to original receipt
        // S2-R2: a return's credit row has no method/notes; its reversal
        // mirrors it so by-method reports net to zero.
        final isReturnCredit = DocumentTypes.isReturn(docType);
        await _insertDocumentPaymentTxn(txn, {
          'document_id': targetId,
          'amount': -canonicalReverse,
          'payment_method': isReturnCredit ? null : receipt.paymentMethod,
          'date': receipt.date.toIso8601String(),
          'notes': isReturnCredit
              ? null
              : 'Reversal: cancelled $docType $docNum',
          'receipt_document_id': receiptId,
          'payment_origin': PaymentOrigin.reversal,
        });

        if (target.status != DocumentStatus.cancelled) {
          final newPaid = math.max(
            0.0,
            MoneyUtils.round(target.paid - canonicalReverse, decimalDigits),
          );
          final newRemaining = MoneyUtils.calculateRemaining(
            target.total,
            newPaid,
            decimalDigits,
          );
          final newStatus = DocumentStatus.fromPayment(
            newPaid,
            target.total,
            decimalDigits: decimalDigits,
          );
          await txn.update(
            'documents',
            {'paid': newPaid, 'remaining': newRemaining, 'status': newStatus},
            where: 'id = ?',
            whereArgs: [targetId],
          );
        }
      }
    }

    // Cancel the receipt/voucher document
    await txn.update(
      'documents',
      {'status': DocumentStatus.cancelled},
      where: 'id = ?',
      whereArgs: [receiptId],
    );

    await JournalWriter.reverseDocument(txn, receiptId);
  }

  /// Records a payment against an invoice and creates a linked payment_receipt document.
  /// Returns the receipt document id.
  Future<int> recordPaymentWithReceipt({
    required int documentId,
    required double amount,
    String? paymentMethod,
    String? notes,
    String? reference,
  }) async {
    AccessGuard.require(PermissionRegistry.paymentsRecord);
    final db = await database;
    return await db.transaction(
      (txn) => _recordPaymentTxn(
        txn,
        documentId: documentId,
        amount: amount,
        paymentMethod: paymentMethod,
        notes: notes,
        reference: reference,
      ),
    );
  }

  /// S2-14: [_recordPaymentTxn] for callers that already hold a transaction
  /// (cheque clearing). The caller enforces `payments.record`.
  Future<int> recordPaymentInTxn(
    Transaction txn, {
    required int documentId,
    required double amount,
    String? paymentMethod,
    String? notes,
    String? reference,
  }) => _recordPaymentTxn(
    txn,
    documentId: documentId,
    amount: amount,
    paymentMethod: paymentMethod,
    notes: notes,
    reference: reference,
  );

  /// Records a payment against an invoice/purchase inside [txn]: creates the
  /// linked receipt/voucher, the payment row, and updates paid/remaining/status.
  Future<int> _recordPaymentTxn(
    Transaction txn, {
    required int documentId,
    required double amount,
    String? paymentMethod,
    String? notes,
    String? reference,
  }) async {
    final ref = normalizeReference(reference);
    final docRows = await txn.query(
      'documents',
      where: 'id = ?',
      whereArgs: [documentId],
    );
    if (docRows.isEmpty) throw StateError('Document not found');
    final doc = Document.fromMap(docRows.first);
    await assertPeriodOpen(DateTime.now(), txn: txn);

    if (doc.type != 'invoice' && doc.type != 'purchase') {
      throw StateError(
        'Payment recording is only supported for invoices and purchases',
      );
    }
    if (doc.status == DocumentStatus.cancelled) {
      throw StateError('Cannot record payment on a cancelled document');
    }
    if (doc.status == DocumentStatus.draft) {
      throw StateError('Cannot record payment on a draft document');
    }
    if (doc.status == DocumentStatus.paid) {
      throw StateError('Document is already fully paid');
    }
    final decimalDigits = Currency.decimalDigitsForCode(doc.currencyCode);
    MoneyUtils.requireValid(amount, 'Payment amount');
    final canonicalAmount = MoneyUtils.round(amount, decimalDigits);

    if (canonicalAmount <= 0) {
      throw ArgumentError('Payment amount must be greater than zero');
    }
    if (MoneyUtils.isOverpayment(
      canonicalAmount,
      doc.remaining,
      decimalDigits,
    )) {
      throw ArgumentError('Payment cannot exceed remaining amount');
    }

    // Create the linked voucher document (payment_receipt for invoices, expense_voucher for purchases)
    final linkedType = doc.type == 'purchase'
        ? 'expense_voucher'
        : 'payment_receipt';
    final linkedNumber = await getNextDocumentNumber(txn, linkedType);
    final now = DateTime.now();
    int receiptId;
    String finalLinkedNumber = linkedNumber;
    try {
      receiptId = await txn.insert('documents', {
        'type': linkedType,
        'document_number': linkedNumber,
        'date': now.toIso8601String(),
        'contact_id': doc.contactId,
        'recipient_name': doc.recipientName,
        'recipient_phone': doc.recipientPhone,
        'subtotal': canonicalAmount,
        'discount': 0.0,
        'tax_rate': 0.0,
        'tax_amount': 0.0,
        'total': canonicalAmount,
        'paid': canonicalAmount,
        'remaining': 0.0,
        'payment_method': paymentMethod,
        'valid_until': null,
        'notes': doc.documentNumber,
        'reference': ref,
        'related_document_id': documentId,
        'status': DocumentStatus.issued,
        'currency_code': doc.currencyCode,
      });
    } on DatabaseException catch (e) {
      if (e.isUniqueConstraintError() ||
          e.toString().toLowerCase().contains('unique')) {
        final retryNumber = await getNextDocumentNumber(txn, linkedType);
        finalLinkedNumber = retryNumber;
        receiptId = await txn.insert('documents', {
          'type': linkedType,
          'document_number': retryNumber,
          'date': now.toIso8601String(),
          'contact_id': doc.contactId,
          'recipient_name': doc.recipientName,
          'recipient_phone': doc.recipientPhone,
          'subtotal': canonicalAmount,
          'discount': 0.0,
          'tax_rate': 0.0,
          'tax_amount': 0.0,
          'total': canonicalAmount,
          'paid': canonicalAmount,
          'remaining': 0.0,
          'payment_method': paymentMethod,
          'valid_until': null,
          'notes': doc.documentNumber,
          'reference': ref,
          'related_document_id': documentId,
          'status': DocumentStatus.issued,
          'currency_code': doc.currencyCode,
        });
      } else {
        rethrow;
      }
    }

    // Record the payment row linked to the receipt
    await _insertDocumentPaymentTxn(txn, {
      'document_id': documentId,
      'amount': canonicalAmount,
      'payment_method': paymentMethod,
      'date': now.toIso8601String(),
      'notes': notes,
      'reference': ref,
      'receipt_document_id': receiptId,
      'payment_origin': PaymentOrigin.receipt,
    });

    // Update invoice totals
    final newPaid = MoneyUtils.round(doc.paid + canonicalAmount, decimalDigits);
    final newRemaining = MoneyUtils.calculateRemaining(
      doc.total,
      newPaid,
      decimalDigits,
    );
    final newStatus = DocumentStatus.fromPayment(
      newPaid,
      doc.total,
      decimalDigits: decimalDigits,
    );

    await txn.update(
      'documents',
      {'paid': newPaid, 'remaining': newRemaining, 'status': newStatus},
      where: 'id = ?',
      whereArgs: [documentId],
    );

    final receiptDoc = Document(
      id: receiptId,
      type: linkedType,
      documentNumber: finalLinkedNumber,
      date: now,
      contactId: doc.contactId,
      recipientName: doc.recipientName,
      recipientPhone: doc.recipientPhone,
      subtotal: canonicalAmount,
      discount: 0.0,
      taxRate: 0.0,
      taxAmount: 0.0,
      total: canonicalAmount,
      paid: canonicalAmount,
      remaining: 0.0,
      paymentMethod: paymentMethod,
      validUntil: null,
      notes: doc.documentNumber,
      reference: ref,
      relatedDocumentId: documentId,
      status: DocumentStatus.issued,
      currencyCode: doc.currencyCode,
    );

    await JournalWriter.postDocumentIssued(
      txn,
      receiptDoc,
      const [],
      parentDoc: doc,
    );

    await logAuditEvent(
      'payment_recorded',
      entityType: 'document',
      entityId: documentId,
      details: 'amount=$canonicalAmount method=$paymentMethod',
      txn: txn,
    );

    return receiptId;
  }

  /// Returns non-draft, non-cancelled documents with remaining balance > 0
  /// for [contactId] where type matches [documentType] ('invoice' or 'purchase').
  /// Only documents in the base business currency are included.
  /// Ordered oldest-first: date ASC, id ASC.
  Future<List<Map<String, Object?>>> getOpenDocumentsForContact(
    int contactId,
    String documentType, {
    DatabaseExecutor? txn,
  }) async {
    final exec = txn ?? (await database);
    final biz = await getFirstBusiness(txn: exec);
    final baseCurrency = biz?.currencyCode ?? 'SDG';

    final rows = await exec.query(
      'documents',
      columns: [
        'id',
        'document_number',
        'date',
        'total',
        'paid',
        'remaining',
        'currency_code',
      ],
      where:
          "contact_id = ? AND type = ? AND status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}', '${DocumentStatus.paid}') AND remaining > 0 AND (currency_code = ? OR currency_code IS NULL)",
      whereArgs: [contactId, documentType, baseCurrency],
      orderBy: 'date ASC, id ASC',
    );
    return rows;
  }

  /// Allocates payment across open documents for [contactId] using oldest-first (FIFO) order.
  /// Executes inside a single database transaction.
  Future<List<int>> recordFifoPayment({
    required int contactId,
    required String documentType,
    required double amount,
    String? paymentMethod,
    String? notes,
    String? reference,
  }) async {
    AccessGuard.require(PermissionRegistry.paymentsRecord);
    MoneyUtils.requireValid(amount, 'Payment amount');
    final db = await database;
    return db.transaction(
      (txn) => recordFifoPaymentInTxn(
        txn,
        contactId: contactId,
        documentType: documentType,
        amount: amount,
        paymentMethod: paymentMethod,
        notes: notes,
        reference: reference,
      ),
    );
  }

  /// FIFO allocation of [amount] over the contact's open [documentType]
  /// documents inside [txn] (S2-14: also used by cheque clearing). The
  /// caller enforces `payments.record`.
  Future<List<int>> recordFifoPaymentInTxn(
    Transaction txn, {
    required int contactId,
    required String documentType,
    required double amount,
    String? paymentMethod,
    String? notes,
    String? reference,
  }) async {
    {
      final now = DateTime.now();
      await assertPeriodOpen(now, txn: txn);

      final openDocs = await getOpenDocumentsForContact(
        contactId,
        documentType,
        txn: txn,
      );

      final biz = await getFirstBusiness(txn: txn);
      final currencyCode = biz?.currencyCode ?? 'SDG';
      final decimalDigits = Currency.decimalDigitsForCode(currencyCode);

      final openBalances = openDocs.map((d) {
        final rem =
            (d['remaining'] as num?)?.toDouble() ??
            ((d['total'] as num).toDouble() - (d['paid'] as num).toDouble());
        return OpenDocumentBalance(id: d['id'] as int, remaining: rem);
      }).toList();

      final plan = PaymentAllocator.planFifo(
        open: openBalances,
        amount: amount,
        decimalDigits: decimalDigits,
      );

      final receiptIds = <int>[];
      for (final alloc in plan) {
        final receiptId = await _recordPaymentTxn(
          txn,
          documentId: alloc.documentId,
          amount: alloc.amount,
          paymentMethod: paymentMethod,
          notes: notes,
          reference: reference,
        );
        receiptIds.add(receiptId);
      }
      return receiptIds;
    }
  }

  /// Consistent read-only snapshot of everything the derived accounting
  /// ledger is built from (one read transaction, nothing is written).
  Future<
    ({
      List<Document> documents,
      List<DocumentItem> items,
      List<Product> products,
      List<StockMovement> movements,
      List<DocumentPayment> payments,
    })
  >
  getLedgerData({DatabaseExecutor? txn}) async {
    if (txn != null) {
      final docs = await txn.query('documents', orderBy: 'date ASC, id ASC');
      final items = await txn.query('document_items');
      final products = await txn.query('products');
      final movements = await txn.query(
        'stock_movements',
        orderBy: 'date ASC, id ASC',
      );
      final payments = await txn.query(
        'document_payments',
        orderBy: 'date ASC, id ASC',
      );
      return (
        documents: docs.map(Document.fromMap).toList(),
        items: items.map(DocumentItem.fromMap).toList(),
        products: products.map(Product.fromMap).toList(),
        movements: movements.map(StockMovement.fromMap).toList(),
        payments: payments.map(DocumentPayment.fromMap).toList(),
      );
    }
    final db = await database;
    return db.transaction((txn) async {
      final docs = await txn.query('documents', orderBy: 'date ASC, id ASC');
      final items = await txn.query('document_items');
      final products = await txn.query('products');
      final movements = await txn.query(
        'stock_movements',
        orderBy: 'date ASC, id ASC',
      );
      final payments = await txn.query(
        'document_payments',
        orderBy: 'date ASC, id ASC',
      );
      return (
        documents: docs.map(Document.fromMap).toList(),
        items: items.map(DocumentItem.fromMap).toList(),
        products: products.map(Product.fromMap).toList(),
        movements: movements.map(StockMovement.fromMap).toList(),
        payments: payments.map(DocumentPayment.fromMap).toList(),
      );
    });
  }

  Future<List<DocumentPayment>> getDocumentPayments(int documentId) async {
    final db = await database;
    final maps = await db.query(
      'document_payments',
      where: 'document_id = ?',
      whereArgs: [documentId],
      orderBy: 'date ASC',
    );
    return maps.map(DocumentPayment.fromMap).toList();
  }

  /// Returns the invoice converted from the given quotation, if any.
  Future<Document?> getConvertedInvoice(int quotationId) async {
    final db = await database;
    final maps = await db.query(
      'documents',
      where: "type = 'invoice' AND related_document_id = ?",
      whereArgs: [quotationId],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return Document.fromMap(maps.first);
  }

  /// Converts a quotation to a draft invoice, preserving all items and details.
  /// Returns the new invoice document id.
  Future<int> convertQuotationToInvoice(int quotationId) async {
    final db = await database;
    return db.transaction((txn) async {
      final qRows = await txn.query(
        'documents',
        where: 'id = ?',
        whereArgs: [quotationId],
      );
      if (qRows.isEmpty) throw StateError('Quotation not found');
      final quotation = Document.fromMap(qRows.first);

      if (quotation.type != 'quotation') {
        throw ArgumentError('Document is not a quotation');
      }
      if (quotation.status == DocumentStatus.cancelled) {
        throw StateError('Cannot convert a cancelled quotation');
      }

      // Prevent duplicate conversion
      final existing = await txn.query(
        'documents',
        where: "type = 'invoice' AND related_document_id = ?",
        whereArgs: [quotationId],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        final inv = Document.fromMap(existing.first);
        throw StateError('Already converted: ${inv.documentNumber}');
      }

      final bRows = await txn.query('businesses', limit: 1);
      final baseCurrency = bRows.isNotEmpty
          ? (bRows.first['currency_code'] as String? ?? 'SDG')
          : 'SDG';
      if (quotation.currencyCode != baseCurrency) {
        throw StateError(
          'Cannot convert quotation with legacy currency (${quotation.currencyCode}) '
          'to invoice because active business currency is ($baseCurrency).',
        );
      }

      final invoiceNumber = await getNextDocumentNumber(txn, 'invoice');
      final now = DateTime.now();

      int invoiceId;
      try {
        invoiceId = await txn.insert('documents', {
          'type': 'invoice',
          'document_number': invoiceNumber,
          'date': now.toIso8601String(),
          'contact_id': quotation.contactId,
          'recipient_name': quotation.recipientName,
          'recipient_phone': quotation.recipientPhone,
          'subtotal': quotation.subtotal,
          'discount': quotation.discount,
          'tax_rate': quotation.taxRate,
          'tax_amount': quotation.taxAmount,
          'total': quotation.total,
          'paid': 0.0,
          'remaining': quotation.total,
          'payment_method': null,
          'valid_until': null,
          'notes': quotation.notes,
          'related_document_id': quotationId,
          'status': DocumentStatus.draft,
          'currency_code': quotation.currencyCode,
        });
      } on DatabaseException catch (e) {
        if (e.isUniqueConstraintError() ||
            e.toString().toLowerCase().contains('unique')) {
          final retryNumber = await getNextDocumentNumber(txn, 'invoice');
          invoiceId = await txn.insert('documents', {
            'type': 'invoice',
            'document_number': retryNumber,
            'date': now.toIso8601String(),
            'contact_id': quotation.contactId,
            'recipient_name': quotation.recipientName,
            'recipient_phone': quotation.recipientPhone,
            'subtotal': quotation.subtotal,
            'discount': quotation.discount,
            'tax_rate': quotation.taxRate,
            'tax_amount': quotation.taxAmount,
            'total': quotation.total,
            'paid': 0.0,
            'remaining': quotation.total,
            'payment_method': null,
            'valid_until': null,
            'notes': quotation.notes,
            'related_document_id': quotationId,
            'status': DocumentStatus.draft,
            'currency_code': quotation.currencyCode,
          });
        } else {
          rethrow;
        }
      }

      // Copy items (no stock deduction — draft)
      final qItems = await txn.query(
        'document_items',
        where: 'document_id = ?',
        whereArgs: [quotationId],
      );
      for (final item in qItems) {
        await txn.insert('document_items', {
          'document_id': invoiceId,
          'product_id': item['product_id'],
          'description': item['description'],
          'quantity': item['quantity'],
          'price': item['price'],
          'total': item['total'],
          'taxable': item['taxable'],
          'tax_rate': item['tax_rate'],
          'pricing_category': item['pricing_category'],
          'sale_unit': item['sale_unit'],
          'unit_conversion_factor': item['unit_conversion_factor'] ?? 1.0,
          'base_quantity': item['base_quantity'] ?? item['quantity'],
        });
      }

      return invoiceId;
    });
  }

  /// Promotes a draft document to issued, deducting stock for invoices.
  Future<void> issueDocument(
    int id, {
    bool strictStock = true,
    bool overrideCreditLimit = false,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'documents',
        where: 'id = ?',
        whereArgs: [id],
      );
      if (rows.isEmpty) throw StateError('Document not found');
      final doc = Document.fromMap(rows.first);

      if (doc.status != DocumentStatus.draft) {
        throw StateError('Document is not a draft');
      }
      // S2-R4: legacy receipts linked to this draft (deposits until now)
      // would switch to settling it in the derived ledger only.
      if (doc.type == 'invoice') {
        final linked = await txn.query(
          'documents',
          columns: ['id'],
          where:
              "type = 'payment_receipt' AND related_document_id = ? "
              'AND status NOT IN (?, ?)',
          whereArgs: [id, DocumentStatus.draft, DocumentStatus.cancelled],
          limit: 1,
        );
        if (linked.isNotEmpty) {
          throw const CustomerDepositException(
            CustomerDepositException.draftInvoiceReceipt,
          );
        }
      }

      // Authoritative authorization check before any mutations or ledger postings
      if (doc.type == 'purchase') {
        AccessGuard.require(PermissionRegistry.purchasesCreate);
      } else if (doc.type == 'payment_receipt' ||
          doc.type == 'expense_voucher') {
        AccessGuard.require(PermissionRegistry.vouchersCreate);
      } else {
        AccessGuard.require(PermissionRegistry.salesCreate);
      }

      if (doc.paid > 0 && (doc.type == 'invoice' || doc.type == 'purchase')) {
        AccessGuard.require(PermissionRegistry.paymentsRecord);
      }

      await assertPeriodOpen(doc.date, txn: txn);

      final bRows = await txn.query('businesses', limit: 1);
      final baseCurrency = bRows.isNotEmpty
          ? (bRows.first['currency_code'] as String? ?? 'SDG')
          : 'SDG';
      final isTaxesEnabled =
          bRows.isNotEmpty && (bRows.first['taxes_enabled'] as int? ?? 0) == 1;
      final isPricesIncludeTax =
          bRows.isNotEmpty &&
          (bRows.first['prices_include_tax'] as int? ?? 0) == 1;
      final businessFallbackTaxRate = bRows.isNotEmpty
          ? (bRows.first['tax_rate'] as num?)?.toDouble() ?? 0.0
          : 0.0;
      if (doc.currencyCode != baseCurrency) {
        throw ArgumentError(
          'Cannot issue draft with currency (${doc.currencyCode}) that does not match business base currency ($baseCurrency).',
        );
      }
      await _lockCurrencyTxn(txn);

      final items = await txn.query(
        'document_items',
        where: 'document_id = ?',
        whereArgs: [id],
      );

      if (doc.type == 'invoice') {
        if (strictStock) {
          // Authoritative stock availability check
          await _assertSaleStockAvailable(txn, items);
        }
        for (final item in items) {
          final productId = item['product_id'] as int?;
          final qty = (item['quantity'] as num?)?.toDouble() ?? 0;
          if (productId == null || qty <= 0) continue;
          final effectiveQty =
              (item['base_quantity'] as num?)?.toDouble() ??
              (qty *
                  ((item['unit_conversion_factor'] as num?)?.toDouble() ??
                      1.0));
          final pRows = await txn.query(
            'products',
            columns: ['type', 'stock_quantity', 'average_cost', 'cost_status'],
            where: 'id = ?',
            whereArgs: [productId],
          );
          if (pRows.isNotEmpty && pRows.first['type'] == 'product') {
            final currentStock =
                (pRows.first['stock_quantity'] as num?)?.toDouble() ?? 0;
            final avgCost = (pRows.first['average_cost'] as num?)?.toDouble();
            final costStatus =
                pRows.first['cost_status'] as String? ??
                Product.costStatusUnknown;
            final isCostKnown =
                costStatus == Product.costStatusKnown && avgCost != null;

            final double deductQty;
            if (strictStock) {
              deductQty = effectiveQty;
            } else {
              deductQty = currentStock > 0
                  ? (currentStock >= effectiveQty ? effectiveQty : currentStock)
                  : 0.0;
            }
            final bool isFullyBacked = deductQty >= effectiveQty;
            if (!isFullyBacked) {
              final est = isCostKnown
                  ? avgCost
                  : await _lastKnownUnitCost(txn, productId);
              if (est != null) {
                await txn.update(
                  'document_items',
                  {'provisional_unit_cost': est},
                  where: 'id = ?',
                  whereArgs: [item['id']],
                );
              }
            }
            if (deductQty <= 0) {
              // Fully oversold line: nothing leaves physical stock, but a zero-quantity
              // marker movement records that this document HAS been processed by the
              // movement-tracked flow, so cancelling it never takes the legacy
              // 'restore item quantities' path and inflates stock.
              await _insertStockMovement(
                txn,
                productId: productId,
                type: StockMovement.typeSale,
                quantity: 0,
                costStatus: StockMovement.costStatusUnknown,
                provenance: 'sales_invoice_oversold',
                referenceDocumentId: id,
                date: doc.date,
              );
            }
            if (deductQty > 0) {
              final unitCost = (isCostKnown && isFullyBacked) ? avgCost : null;
              final totalCost = (isCostKnown && isFullyBacked)
                  ? effectiveQty * avgCost
                  : null;
              final movementCost = isCostKnown ? deductQty * avgCost : null;
              final movementCostStatus = isCostKnown
                  ? StockMovement.costStatusKnown
                  : StockMovement.costStatusUnknown;

              await _insertStockMovement(
                txn,
                applyToProduct: true,
                productId: productId,
                type: StockMovement.typeSale,
                quantity: -deductQty,
                unitCost: isCostKnown ? avgCost : null,
                totalCost: movementCost,
                costStatus: movementCostStatus,
                provenance: isFullyBacked
                    ? 'sales_invoice'
                    : 'sales_invoice_partial',
                referenceDocumentId: id,
                date: doc.date,
              );
              await txn.update(
                'document_items',
                {'unit_cost': unitCost, 'total_cost': totalCost},
                where: 'id = ?',
                whereArgs: [item['id']],
              );
            }
          }
        }
      } else if (doc.type == 'purchase') {
        for (final item in items) {
          final productId = item['product_id'] as int?;
          final qty = (item['quantity'] as num?)?.toDouble() ?? 0;
          if (productId == null || qty <= 0) continue;
          final pRows = await txn.query(
            'products',
            columns: ['type', 'stock_quantity', 'average_cost', 'cost_status'],
            where: 'id = ?',
            whereArgs: [productId],
          );
          if (pRows.isNotEmpty && pRows.first['type'] == 'product') {
            final currentStock =
                (pRows.first['stock_quantity'] as num?)?.toDouble() ?? 0.0;
            final currentAvg = (pRows.first['average_cost'] as num?)
                ?.toDouble();
            final priorCostStatus =
                pRows.first['cost_status'] as String? ??
                Product.costStatusUnknown;

            final incomingQty = qty;
            final incomingPrice = (item['price'] as num?)?.toDouble() ?? 0.0;
            final itemTaxRate = (item['tax_rate'] as num?)?.toDouble();
            final isTaxable = (item['taxable'] as int? ?? 1) == 1;
            final incomingUnitCost =
                InventoryCostingService.resolvePurchaseNetUnitCost(
                  price: incomingPrice,
                  taxRate: itemTaxRate,
                  isTaxesEnabled: isTaxesEnabled,
                  isPricesIncludeTax: isPricesIncludeTax,
                  docTaxAmount: doc.taxAmount,
                  docFallbackTaxRate: doc.taxRate > 0
                      ? doc.taxRate
                      : businessFallbackTaxRate,
                  isTaxable: isTaxable,
                );
            final itemTotalCost = incomingQty * incomingUnitCost;

            final double newAvgCost;
            final String newCostStatus;
            if (priorCostStatus == Product.costStatusKnown) {
              newAvgCost = InventoryCostingService.calculateNewWeightedAverage(
                currentStock: currentStock,
                currentAvgCost: currentAvg,
                incomingQty: incomingQty,
                incomingUnitCost: incomingUnitCost,
              );
              newCostStatus = Product.costStatusKnown;
            } else if (currentStock <= 0) {
              final movementSumRows = await txn.rawQuery(
                'SELECT COALESCE(SUM(quantity), 0) AS total_qty FROM stock_movements WHERE product_id = ?',
                [productId],
              );
              final movementTotal = (movementSumRows.first['total_qty'] as num)
                  .toDouble();
              final isCleanLedger =
                  (movementTotal - currentStock).abs() <= 0.001 &&
                  movementTotal >= -0.0001;

              final unknownCostRows = await txn.rawQuery(
                "SELECT 1 FROM stock_movements WHERE product_id = ? AND (cost_status != '${StockMovement.costStatusKnown}' OR unit_cost IS NULL) LIMIT 1",
                [productId],
              );
              final hasUnknownHistory = unknownCostRows.isNotEmpty;

              if (isCleanLedger && !hasUnknownHistory) {
                newAvgCost = incomingUnitCost;
                newCostStatus = Product.costStatusKnown;
              } else {
                newAvgCost = incomingUnitCost;
                newCostStatus = Product.costStatusUnknown;
              }
            } else {
              newAvgCost = incomingUnitCost;
              newCostStatus = Product.costStatusUnknown;
            }

            await _insertStockMovement(
              txn,
              applyToProduct: true,
              newStockQuantity: currentStock + incomingQty,
              updateAverageCost: true,
              newAverageCost: newAvgCost,
              newCostStatus: newCostStatus,
              productId: productId,
              type: StockMovement.typePurchase,
              quantity: incomingQty,
              unitCost: incomingUnitCost,
              totalCost: itemTotalCost,
              costStatus: StockMovement.costStatusKnown,
              provenance: 'purchase_document',
              referenceDocumentId: id,
              date: doc.date,
            );

            await txn.update(
              'document_items',
              {'unit_cost': incomingUnitCost, 'total_cost': itemTotalCost},
              where: 'id = ?',
              whereArgs: [item['id']],
            );
          }
        }
      }

      final decimalDigits = Currency.decimalDigitsForCode(doc.currencyCode);
      final canonicalPaid = MoneyUtils.round(doc.paid, decimalDigits);
      final canonicalTotal = MoneyUtils.round(doc.total, decimalDigits);
      double effectivePaid = canonicalPaid;

      // Ensure upfront payments recorded at draft creation are persisted to document_payments exactly once
      if ((doc.type == 'invoice' || doc.type == 'purchase')) {
        final existingPayments = await txn.query(
          'document_payments',
          where: 'document_id = ?',
          whereArgs: [id],
        );
        final totalExistingPaid = MoneyUtils.round(
          existingPayments.fold<double>(
            0.0,
            (sum, r) => sum + ((r['amount'] as num?)?.toDouble() ?? 0.0),
          ),
          decimalDigits,
        );

        if (canonicalPaid > totalExistingPaid) {
          final missingAmount = MoneyUtils.round(
            canonicalPaid - totalExistingPaid,
            decimalDigits,
          );
          await _insertDocumentPaymentTxn(txn, {
            'document_id': id,
            'amount': missingAmount,
            'payment_method': doc.paymentMethod,
            'date': doc.date.toIso8601String(),
            'notes': doc.type == 'invoice'
                ? 'Initial payment'
                : 'Initial purchase payment',
            'receipt_document_id': null,
            'payment_origin': PaymentOrigin.upfront,
          });
        } else if (totalExistingPaid > canonicalPaid) {
          effectivePaid = totalExistingPaid;
        }
      }

      final effectiveRemaining = MoneyUtils.calculateRemaining(
        canonicalTotal,
        effectivePaid,
        decimalDigits,
      );
      final newStatus = (doc.type == 'invoice' || doc.type == 'purchase')
          ? DocumentStatus.fromPayment(
              effectivePaid,
              canonicalTotal,
              decimalDigits: decimalDigits,
            )
          : DocumentStatus.issued;

      await txn.update(
        'documents',
        {
          'status': newStatus,
          'paid': effectivePaid,
          'remaining': effectiveRemaining,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      await _restampDocumentTxn(txn, id); // S3-R1 (P2): recorded when issued
      await _enforceCreditLimitTxn(txn, id, override: overrideCreditLimit);
      // S2-06: receipts linked to this draft stop being deposits.
      if (doc.type == 'invoice') {
        await _assertDepositBalanceTxn(txn, doc.contactId);
      }

      final updatedDoc = doc.copyWith(
        status: newStatus,
        paid: effectivePaid,
        remaining: effectiveRemaining,
      );
      final itemRows = await txn.query(
        'document_items',
        where: 'document_id = ?',
        whereArgs: [id],
      );
      final persistedItems = itemRows.map(DocumentItem.fromMap).toList();
      await JournalWriter.postDocumentIssued(txn, updatedDoc, persistedItems);

      final businessId = bRows.isNotEmpty
          ? (bRows.first['id'] as int? ?? 1)
          : 1;
      await captureDocumentSealSnapshotTxn(
        txn,
        documentId: id,
        businessId: businessId,
      );
    });
  }

  /// Creates a new draft copy of an existing document (new number, current date, no payments).
  Future<int> copyDocumentWithItems(int sourceId) async {
    final db = await database;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'documents',
        where: 'id = ?',
        whereArgs: [sourceId],
      );
      if (rows.isEmpty) throw StateError('Document not found');
      final source = Document.fromMap(rows.first);
      if (DocumentTypes.isReturn(source.type)) {
        throw const ReturnDocumentException(
          ReturnDocumentException.notSupportedYet,
        );
      }

      final bRows = await txn.query('businesses', limit: 1);
      final baseCurrency = bRows.isNotEmpty
          ? (bRows.first['currency_code'] as String? ?? 'SDG')
          : 'SDG';
      if (source.currencyCode != baseCurrency) {
        throw StateError(
          'Cannot duplicate document in legacy currency (${source.currencyCode}) '
          'because active business currency is ($baseCurrency).',
        );
      }

      final newNumber = await getNextDocumentNumber(txn, source.type);
      final now = DateTime.now();
      final isItemBased =
          source.type == 'invoice' || source.type == 'quotation';

      // Financial/receipt copies start as issued; invoice/quotation copies as draft
      final newStatus = isItemBased
          ? DocumentStatus.draft
          : DocumentStatus.issued;
      final newPaid = isItemBased ? 0.0 : source.total;
      final newRemaining = isItemBased ? source.total : 0.0;

      int newId;
      try {
        newId = await txn.insert('documents', {
          'type': source.type,
          'document_number': newNumber,
          'date': now.toIso8601String(),
          'contact_id': source.contactId,
          'recipient_name': source.recipientName,
          'recipient_phone': source.recipientPhone,
          'subtotal': source.subtotal,
          'discount': source.discount,
          'tax_rate': source.taxRate,
          'tax_amount': source.taxAmount,
          'total': source.total,
          'paid': newPaid,
          'remaining': newRemaining,
          'payment_method': source.paymentMethod,
          'valid_until': source.type == 'quotation'
              ? source.validUntil?.toIso8601String()
              : null,
          'notes': source.notes,
          'related_document_id': null,
          'status': newStatus,
          'currency_code': source.currencyCode,
        });
      } on DatabaseException catch (e) {
        if (e.isUniqueConstraintError() ||
            e.toString().toLowerCase().contains('unique')) {
          final retryNumber = await getNextDocumentNumber(txn, source.type);
          newId = await txn.insert('documents', {
            'type': source.type,
            'document_number': retryNumber,
            'date': now.toIso8601String(),
            'contact_id': source.contactId,
            'recipient_name': source.recipientName,
            'recipient_phone': source.recipientPhone,
            'subtotal': source.subtotal,
            'discount': source.discount,
            'tax_rate': source.taxRate,
            'tax_amount': source.taxAmount,
            'total': source.total,
            'paid': newPaid,
            'remaining': newRemaining,
            'payment_method': source.paymentMethod,
            'valid_until': source.type == 'quotation'
                ? source.validUntil?.toIso8601String()
                : null,
            'notes': source.notes,
            'related_document_id': null,
            'status': newStatus,
            'currency_code': source.currencyCode,
          });
        } else {
          rethrow;
        }
      }

      if (isItemBased) {
        final items = await txn.query(
          'document_items',
          where: 'document_id = ?',
          whereArgs: [sourceId],
        );
        for (final item in items) {
          await txn.insert('document_items', {
            'document_id': newId,
            'product_id': item['product_id'],
            'description': item['description'],
            'quantity': item['quantity'],
            'price': item['price'],
            'total': item['total'],
            'taxable': item['taxable'],
            'tax_rate': item['tax_rate'],
            'pricing_category': item['pricing_category'],
            'sale_unit': item['sale_unit'],
            'unit_conversion_factor': item['unit_conversion_factor'] ?? 1.0,
            'base_quantity': item['base_quantity'] ?? item['quantity'],
          });
        }
      }

      if (newStatus == DocumentStatus.issued) {
        final businessId = bRows.isNotEmpty
            ? (bRows.first['id'] as int? ?? 1)
            : 1;
        await captureDocumentSealSnapshotTxn(
          txn,
          documentId: newId,
          businessId: businessId,
        );
      }

      return newId;
    });
  }

  /// S3-08: `documents.equity_kind` of opening-balance invoices/purchases.
  static const String openingEquityKind = 'opening';

  /// S3-08: SQL condition (optional alias) leaving opening balances out of
  /// sales/purchase totals (they are balances brought forward, not trade).
  static String notOpeningSql([String alias = '']) {
    final a = alias.isEmpty ? '' : '$alias.';
    return "COALESCE(${a}equity_kind, '') != '$openingEquityKind'";
  }

  /// S3-08: opening balances get their own numbers (OB-C-00001 customers,
  /// OB-S-00001 suppliers) so invoice/purchase sequences keep no gaps.
  Future<String> _nextOpeningNumber(DatabaseExecutor txn, String type) async {
    final prefix = type == 'invoice' ? 'OB-C' : 'OB-S';
    var n =
        ((await txn.rawQuery(
                  'SELECT COUNT(*) c FROM documents WHERE type = ? AND '
                  'equity_kind = ?',
                  [type, openingEquityKind],
                )).first['c']
                as num)
            .toInt() +
        1;
    while (true) {
      final candidate = '$prefix-${n.toString().padLeft(5, '0')}';
      final used = await txn.query(
        'documents',
        columns: ['id'],
        where: 'type = ? AND document_number = ?',
        whereArgs: [type, candidate],
        limit: 1,
      );
      if (used.isEmpty) return candidate;
      n++;
    }
  }

  Future<String> getNextDocumentNumber(
    DatabaseExecutor txn,
    String type,
  ) async {
    final prefix = switch (type) {
      'invoice' => 'INV',
      'quotation' => 'QUO',
      'purchase' => 'PUR',
      'payment_receipt' => 'PAY',
      'expense_voucher' => 'EXP',
      'custom' => 'CUS',
      DocumentTypes.salesReturn => 'SRT',
      DocumentTypes.purchaseReturn => 'PRT',
      _ => 'DOC',
    };
    final rows = await txn.query(
      'document_counters',
      where: 'type = ?',
      whereArgs: [type],
    );
    int next = 1;
    if (rows.isNotEmpty) {
      next = (rows.first['next_number'] as num).toInt();
    }

    // Ensure candidate number is not already used in documents table
    String candidate;
    while (true) {
      candidate = '$prefix-${next.toString().padLeft(5, '0')}';
      final existing = await txn.query(
        'documents',
        columns: ['id'],
        where: 'type = ? AND document_number = ?',
        whereArgs: [type, candidate],
        limit: 1,
      );
      if (existing.isEmpty) {
        break;
      }
      next++;
    }

    if (rows.isNotEmpty) {
      await txn.update(
        'document_counters',
        {'next_number': next + 1},
        where: 'type = ?',
        whereArgs: [type],
      );
    } else {
      await txn.insert('document_counters', {
        'type': type,
        'next_number': next + 1,
      });
    }
    return candidate;
  }

  Future<List<Document>> getAllDocuments() async {
    final db = await database;
    final maps = await db.query('documents', orderBy: 'date DESC');
    return maps.map((e) => Document.fromMap(e)).toList();
  }

  Future<List<Document>> getDocumentsByType(String type) async {
    final db = await database;
    final maps = await db.query(
      'documents',
      where: 'type = ?',
      whereArgs: [type],
      orderBy: 'date DESC',
    );
    return maps.map((e) => Document.fromMap(e)).toList();
  }

  Future<List<Document>> searchDocuments(String query, {String? type}) async {
    final db = await database;
    final normalizedQuery = ArabicSearchUtils.normalize(query);
    final normNotes = ArabicSearchUtils.sqlNormalize('notes');
    final normRecip = ArabicSearchUtils.sqlNormalize('recipient_name');
    final normContactName = ArabicSearchUtils.sqlNormalize('name');
    String where =
        '(document_number LIKE ? OR $normNotes LIKE ? OR $normRecip LIKE ? OR recipient_phone LIKE ? OR reference LIKE ? OR id IN (SELECT document_id FROM document_payments WHERE reference LIKE ?) OR contact_id IN (SELECT id FROM contacts WHERE $normContactName LIKE ? OR phone LIKE ?))';
    final args = [
      '%$normalizedQuery%',
      '%$normalizedQuery%',
      '%$normalizedQuery%',
      '%$normalizedQuery%',
      '%$normalizedQuery%',
      '%$normalizedQuery%',
      '%$normalizedQuery%',
      '%$normalizedQuery%',
    ];
    if (type != null) {
      where += ' AND type = ?';
      args.add(type);
    }
    final maps = await db.query(
      'documents',
      where: where,
      whereArgs: args,
      orderBy: 'date DESC',
    );
    return maps.map((e) => Document.fromMap(e)).toList();
  }

  /// S4-01 (F-10): one page of the documents list, every filter in SQL
  /// (type, search text, unpaid only, date range), newest first. Same search
  /// rules as [searchDocuments].
  Future<List<Document>> getDocumentsPage({
    String? type,
    String query = '',
    bool onlyUnpaid = false,
    DateTime? from,
    DateTime? to,
    int limit = 50,
    int offset = 0,
  }) async {
    final db = await database;
    final where = <String>[];
    final args = <Object?>[];
    if (query.isNotEmpty) {
      final q = '%${ArabicSearchUtils.normalize(query)}%';
      final normNotes = ArabicSearchUtils.sqlNormalize('notes');
      final normRecip = ArabicSearchUtils.sqlNormalize('recipient_name');
      final normContactName = ArabicSearchUtils.sqlNormalize('name');
      where.add(
        '(document_number LIKE ? OR $normNotes LIKE ? OR $normRecip LIKE ? '
        'OR recipient_phone LIKE ? OR reference LIKE ? OR id IN (SELECT '
        'document_id FROM document_payments WHERE reference LIKE ?) OR '
        'contact_id IN (SELECT id FROM contacts WHERE $normContactName LIKE ? '
        'OR phone LIKE ?))',
      );
      args.addAll(List.filled(8, q));
    }
    if (type != null) {
      where.add('type = ?');
      args.add(type);
    }
    if (onlyUnpaid) {
      where.add(
        "type IN ('invoice', 'purchase') AND remaining > 0 "
        "AND status NOT IN ('${DocumentStatus.paid}', "
        "'${DocumentStatus.cancelled}')",
      );
    }
    if (from != null) {
      where.add('date >= ?');
      args.add(DateTime(from.year, from.month, from.day).toIso8601String());
    }
    if (to != null) {
      where.add('date < ?');
      args.add(DateTime(to.year, to.month, to.day + 1).toIso8601String());
    }
    final maps = await db.query(
      'documents',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args,
      orderBy: 'date DESC, id DESC',
      limit: limit,
      offset: offset,
    );
    return maps.map((e) => Document.fromMap(e)).toList();
  }

  Future<Document?> getDocumentById(int id) async {
    final db = await database;
    final maps = await db.query('documents', where: 'id = ?', whereArgs: [id]);
    if (maps.isEmpty) return null;
    return Document.fromMap(maps.first);
  }

  Future<List<DocumentItem>> getDocumentItems(int docId) async {
    final db = await database;
    final maps = await db.query(
      'document_items',
      where: 'document_id = ?',
      whereArgs: [docId],
    );
    return maps.map((e) => DocumentItem.fromMap(e)).toList();
  }

  Future<List<Document>> getRecentDocuments({int limit = 5}) async {
    final db = await database;
    final maps = await db.query(
      'documents',
      orderBy: 'date DESC',
      limit: limit,
    );
    return maps.map((e) => Document.fromMap(e)).toList();
  }

  Future<Map<String, double>> getTodaySummary({String? currencyCode}) async {
    final db = await database;
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day);
    final end = start.add(const Duration(days: 1));
    final whereBuffer = StringBuffer('''
      date >= ? AND date < ?
        AND status != '${DocumentStatus.draft}'
        AND status != '${DocumentStatus.cancelled}'
      ''');
    final args = <Object?>[start.toIso8601String(), end.toIso8601String()];
    if (currencyCode != null && currencyCode.isNotEmpty) {
      whereBuffer.write(' AND currency_code = ?');
      args.add(currencyCode);
    }
    // S2-15: net of sales returns when returns_in_reports_enabled.
    final netReturns = await isReturnsInReportsEnabled();
    final result = await db.rawQuery('''
      SELECT
        SUM(CASE WHEN type = 'invoice' AND ${notOpeningSql()} THEN total
                 ${netReturns ? "WHEN type = 'sales_return' THEN -total" : ''}
                 ELSE 0 END) as sales,
        SUM(CASE WHEN type = 'invoice' THEN remaining ELSE 0 END) as outstanding
      FROM documents
      WHERE $whereBuffer
    ''', args);
    if (result.isEmpty || result.first['sales'] == null) {
      return {'sales': 0, 'outstanding': 0};
    }
    return {
      'sales': (result.first['sales'] as num?)?.toDouble() ?? 0,
      'outstanding': (result.first['outstanding'] as num?)?.toDouble() ?? 0,
    };
  }

  Future<List<Document>> getDocumentsByContact(int contactId) async {
    final db = await database;
    final maps = await db.query(
      'documents',
      where: 'contact_id = ?',
      whereArgs: [contactId],
      orderBy: 'date DESC',
    );
    return maps.map((e) => Document.fromMap(e)).toList();
  }

  // ==================== Dashboard & Reports ====================

  /// Period-based financial summary for the dashboard.
  /// Computes segregated totals per currency code to prevent nominal cross-currency aggregation.
  /// When [currencyCode] is provided, top-level scalar fields represent that currency.
  /// When multiple currencies exist and [currencyCode] is null, top-level scalar fields remain 0.0
  /// and callers inspect [totalsByCurrency] to prevent invalid cross-currency additions.
  Future<Map<String, dynamic>> getPeriodSummary({
    required DateTime from,
    required DateTime to,
    String? currencyCode,
  }) async {
    final db = await database;
    final fromStr = from.toIso8601String();
    final toStr = to.toIso8601String();

    // 1. Period financial totals (sales & purchases) grouped by currency
    // S2-15: net of returns when returns_in_reports_enabled.
    final netReturns = await isReturnsInReportsEnabled();
    final finRows = await db.rawQuery(
      '''
      SELECT
        currency_code,
        COALESCE(SUM(CASE WHEN type = 'invoice' AND ${notOpeningSql()} THEN total
          ${netReturns ? "WHEN type = 'sales_return' THEN -total" : ''} ELSE 0 END), 0) AS sales,
        COALESCE(SUM(CASE WHEN type = 'purchase' AND ${notOpeningSql()} THEN total
          ${netReturns ? "WHEN type = 'purchase_return' THEN -total" : ''} ELSE 0 END), 0) AS purchases
      FROM documents
      WHERE status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
        AND date >= ? AND date <= ?
      GROUP BY currency_code
    ''',
      [fromStr, toStr],
    );

    // 2. Period payments in & out grouped by document currency
    final payRows = await db.rawQuery(
      '''
      SELECT
        d.currency_code,
        COALESCE(SUM(CASE WHEN d.type = 'invoice'  THEN dp.amount ELSE 0 END), 0) AS paymentsIn,
        COALESCE(SUM(CASE WHEN d.type = 'purchase' THEN dp.amount ELSE 0 END), 0) AS paymentsOut
      FROM document_payments dp
      JOIN documents d ON d.id = dp.document_id
      WHERE d.status != '${DocumentStatus.cancelled}'
        AND dp.date >= ? AND dp.date <= ?
        AND $nonReturnPaymentSql
      GROUP BY d.currency_code
    ''',
      [fromStr, toStr],
    );

    // 2c. S2-R2: money refunded by returns (sales: out, purchase: in).
    final refundRows = await db.rawQuery(
      '''
      SELECT
        currency_code,
        COALESCE(SUM(CASE WHEN type = 'purchase_return' THEN paid ELSE 0 END), 0) AS standaloneIn,
        COALESCE(SUM(CASE WHEN type = 'sales_return' THEN paid ELSE 0 END), 0) AS standaloneOut
      FROM documents
      WHERE status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
        AND type IN ('sales_return', 'purchase_return')
        AND paid > 0
        AND date >= ? AND date <= ?
      GROUP BY currency_code
    ''',
      [fromStr, toStr],
    );

    // 2b. Standalone vouchers (operating expenses & unallocated receipts without parent allocation)
    final standaloneVoucherRows = await db.rawQuery(
      '''
      SELECT
        currency_code,
        COALESCE(SUM(CASE WHEN type = 'payment_receipt' THEN paid ELSE 0 END), 0) AS standaloneIn,
        COALESCE(SUM(CASE WHEN type = 'expense_voucher' THEN paid ELSE 0 END), 0) AS standaloneOut
      FROM documents
      WHERE status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
        AND type IN ('payment_receipt', 'expense_voucher')
        AND id NOT IN (
          SELECT DISTINCT receipt_document_id
          FROM document_payments
          WHERE receipt_document_id IS NOT NULL
        )
        AND date >= ? AND date <= ?
      GROUP BY currency_code
    ''',
      [fromStr, toStr],
    );

    // 3. All-time outstanding balances grouped by currency
    final balRows = await db.rawQuery('''
      SELECT
        currency_code,
        COALESCE(SUM(CASE WHEN type = 'invoice'  THEN remaining ELSE 0 END), 0) AS customerOutstanding,
        COALESCE(SUM(CASE WHEN type = 'purchase' THEN remaining ELSE 0 END), 0) AS supplierPayable
      FROM documents
      WHERE status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
      GROUP BY currency_code
    ''');

    final allCurrencies = <String>{};
    final finMap = <String, ({double sales, double purchases})>{};
    for (final r in finRows) {
      final code = (r['currency_code'] as String?)?.trim() ?? 'SDG';
      if (code.isNotEmpty) {
        allCurrencies.add(code);
        finMap[code] = (
          sales: (r['sales'] as num?)?.toDouble() ?? 0.0,
          purchases: (r['purchases'] as num?)?.toDouble() ?? 0.0,
        );
      }
    }

    final payMap = <String, ({double paymentsIn, double paymentsOut})>{};
    for (final r in payRows) {
      final code = (r['currency_code'] as String?)?.trim() ?? 'SDG';
      if (code.isNotEmpty) {
        allCurrencies.add(code);
        payMap[code] = (
          paymentsIn: (r['paymentsIn'] as num?)?.toDouble() ?? 0.0,
          paymentsOut: (r['paymentsOut'] as num?)?.toDouble() ?? 0.0,
        );
      }
    }

    for (final r in [...standaloneVoucherRows, ...refundRows]) {
      final code = (r['currency_code'] as String?)?.trim() ?? 'SDG';
      if (code.isNotEmpty) {
        allCurrencies.add(code);
        final existing = payMap[code] ?? (paymentsIn: 0.0, paymentsOut: 0.0);
        final sIn = (r['standaloneIn'] as num?)?.toDouble() ?? 0.0;
        final sOut = (r['standaloneOut'] as num?)?.toDouble() ?? 0.0;
        payMap[code] = (
          paymentsIn: existing.paymentsIn + sIn,
          paymentsOut: existing.paymentsOut + sOut,
        );
      }
    }

    final balMap =
        <String, ({double customerOutstanding, double supplierPayable})>{};
    for (final r in balRows) {
      final code = (r['currency_code'] as String?)?.trim() ?? 'SDG';
      if (code.isNotEmpty) {
        final cust = (r['customerOutstanding'] as num?)?.toDouble() ?? 0.0;
        final supp = (r['supplierPayable'] as num?)?.toDouble() ?? 0.0;
        if (cust > 0 || supp > 0) {
          allCurrencies.add(code);
        }
        balMap[code] = (customerOutstanding: cust, supplierPayable: supp);
      }
    }

    final totalsByCurrency =
        <
          String,
          ({
            double sales,
            double purchases,
            double paymentsIn,
            double paymentsOut,
            double customerOutstanding,
            double supplierPayable,
          })
        >{};

    for (final c in allCurrencies) {
      totalsByCurrency[c] = (
        sales: finMap[c]?.sales ?? 0.0,
        purchases: finMap[c]?.purchases ?? 0.0,
        paymentsIn: payMap[c]?.paymentsIn ?? 0.0,
        paymentsOut: payMap[c]?.paymentsOut ?? 0.0,
        customerOutstanding: balMap[c]?.customerOutstanding ?? 0.0,
        supplierPayable: balMap[c]?.supplierPayable ?? 0.0,
      );
    }

    double sales = 0.0;
    double purchases = 0.0;
    double paymentsIn = 0.0;
    double paymentsOut = 0.0;
    double customerOutstanding = 0.0;
    double supplierPayable = 0.0;

    final biz = await getFirstBusiness();
    final baseCurrency = (biz != null && biz.currencyCode.trim().isNotEmpty)
        ? biz.currencyCode.trim()
        : 'SDG';
    final targetCode = (currencyCode != null && currencyCode.trim().isNotEmpty)
        ? currencyCode.trim()
        : baseCurrency;
    final target = totalsByCurrency[targetCode];
    if (target != null) {
      sales = target.sales;
      purchases = target.purchases;
      paymentsIn = target.paymentsIn;
      paymentsOut = target.paymentsOut;
      customerOutstanding = target.customerOutstanding;
      supplierPayable = target.supplierPayable;
    }

    // Inventory snapshot (physical products only)
    final invRows = await db.rawQuery('''
      SELECT
        COUNT(*) AS totalProducts,
        COALESCE(SUM(CASE WHEN stock_quantity <= 0 THEN 1 ELSE 0 END), 0) AS outOfStock,
        COALESCE(SUM(CASE WHEN min_stock > 0 AND stock_quantity > 0 AND stock_quantity <= min_stock THEN 1 ELSE 0 END), 0) AS lowStock
      FROM products
      WHERE type = 'product' AND is_active = 1
    ''');

    final i = invRows.first;
    return {
      'sales': sales,
      'purchases': purchases,
      'paymentsIn': paymentsIn,
      'paymentsOut': paymentsOut,
      'customerOutstanding': customerOutstanding,
      'supplierPayable': supplierPayable,
      'totalProducts': (i['totalProducts'] as num?)?.toInt() ?? 0,
      'lowStock': (i['lowStock'] as num?)?.toInt() ?? 0,
      'outOfStock': (i['outOfStock'] as num?)?.toInt() ?? 0,
      'currencies': allCurrencies,
      'totalsByCurrency': totalsByCurrency,
      'hasMultipleCurrencies': allCurrencies.length > 1,
    };
  }

  /// Documents of a given type within a date range. Excludes drafts.
  /// Include cancelled = true shows them so the report can display separately.
  Future<List<Document>> getDocumentsInPeriod({
    required String type,
    required DateTime from,
    required DateTime to,
  }) async {
    final db = await database;
    final maps = await db.query(
      'documents',
      where:
          "type = ? AND date >= ? AND date <= ? AND status != '${DocumentStatus.draft}'",
      whereArgs: [type, from.toIso8601String(), to.toIso8601String()],
      orderBy: 'date DESC',
    );
    return maps.map((e) => Document.fromMap(e)).toList();
  }

  /// Contact balance summary for customer/supplier report (all-time), optionally filtered by currency.
  /// When [currencyCode] is provided, balances are strictly filtered to that currency.
  /// When [currencyCode] is null, results are grouped by (contact, currency) so amounts in different
  /// currencies are NEVER aggregated nominally together into one row.
  Future<List<Map<String, dynamic>>> getContactBalances(
    String contactType,
    String docType, {
    String? currencyCode,
  }) async {
    final db = await database;
    if (currencyCode != null && currencyCode.isNotEmpty) {
      return db.rawQuery(
        '''
        SELECT
          c.id AS contact_id,
          c.name,
          c.phone,
          ? AS currency_code,
          COALESCE(SUM(d.total), 0)     AS total_amount,
          COALESCE(SUM(d.paid), 0)      AS total_paid,
          COALESCE(SUM(d.remaining), 0) AS outstanding,
          COUNT(d.id)                   AS doc_count
        FROM contacts c
        LEFT JOIN documents d ON d.contact_id = c.id
          AND d.type = ?
          AND d.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
          AND d.currency_code = ?
        WHERE c.type = ?
        GROUP BY c.id
        ORDER BY outstanding DESC, c.name
      ''',
        [currencyCode, docType, currencyCode, contactType],
      );
    }

    return db.rawQuery(
      '''
      SELECT
        c.id AS contact_id,
        c.name,
        c.phone,
        d.currency_code,
        COALESCE(SUM(d.total), 0)     AS total_amount,
        COALESCE(SUM(d.paid), 0)      AS total_paid,
        COALESCE(SUM(d.remaining), 0) AS outstanding,
        COUNT(d.id)                   AS doc_count
      FROM contacts c
      LEFT JOIN documents d ON d.contact_id = c.id
        AND d.type = ?
        AND d.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
      WHERE c.type = ?
      GROUP BY c.id, d.currency_code
      ORDER BY outstanding DESC, c.name
    ''',
      [docType, contactType],
    );
  }

  /// Product-level sales and purchase quantities within a period.
  Future<List<Map<String, dynamic>>> getProductReport({
    required DateTime from,
    required DateTime to,
  }) async {
    final db = await database;
    return db.rawQuery(
      '''
      SELECT
        p.id, p.name, p.type AS product_type,
        p.stock_quantity, p.min_stock, p.purchase_price,
        p.average_cost, p.cost_status,
        COALESCE(SUM(CASE WHEN d.type = 'invoice'  THEN COALESCE(di.base_quantity, di.quantity) ELSE 0 END), 0) AS sales_qty,
        COALESCE(SUM(CASE WHEN d.type = 'invoice'  THEN di.total    ELSE 0 END), 0) AS sales_value,
        COALESCE(SUM(CASE WHEN d.type = 'purchase' THEN COALESCE(di.base_quantity, di.quantity) ELSE 0 END), 0) AS purchase_qty,
        COALESCE(SUM(CASE WHEN d.type = 'purchase' THEN di.total    ELSE 0 END), 0) AS purchase_value,
        COALESCE(SUM(CASE WHEN d.type = 'invoice' AND di.total_cost IS NOT NULL THEN di.total_cost ELSE 0 END), 0) AS cogs,
        COUNT(CASE WHEN d.type = 'invoice' AND di.quantity > 0 AND di.total_cost IS NULL THEN 1 END) AS unknown_cost_count
      FROM products p
      LEFT JOIN document_items di ON di.product_id = p.id
      LEFT JOIN documents d ON d.id = di.document_id
        AND d.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}')
        AND d.date >= ? AND d.date <= ?
      WHERE p.is_active = 1
      GROUP BY p.id
      ORDER BY sales_value DESC, p.name
    ''',
      [from.toIso8601String(), to.toIso8601String()],
    );
  }

  /// Payments recorded in the given period with their linked document info.
  /// Excludes payments belonging to cancelled documents.
  Future<List<Map<String, dynamic>>> getPaymentReport({
    required DateTime from,
    required DateTime to,
    String? currencyCode,
  }) async {
    final db = await database;
    final fromStr = from.toIso8601String();
    final toStr = to.toIso8601String();

    final dpWhere = StringBuffer(
      "d.status != '${DocumentStatus.cancelled}' AND dp.date >= ? AND dp.date <= ? "
      "AND $nonReturnPaymentSql",
    );
    // S2-R2: returns' refunds (doc.paid) are real money movements.
    final vWhere = StringBuffer(
      "v.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}') "
      "AND ((v.type IN ('payment_receipt', 'expense_voucher') "
      "AND v.id NOT IN (SELECT DISTINCT receipt_document_id FROM document_payments WHERE receipt_document_id IS NOT NULL)) "
      "OR (v.type IN ('sales_return', 'purchase_return') AND v.paid > 0)) "
      "AND v.date >= ? AND v.date <= ?",
    );

    final dpArgs = <Object?>[fromStr, toStr];
    final vArgs = <Object?>[fromStr, toStr];

    if (currencyCode != null && currencyCode.isNotEmpty) {
      dpWhere.write(' AND d.currency_code = ?');
      dpArgs.add(currencyCode);
      vWhere.write(' AND v.currency_code = ?');
      vArgs.add(currencyCode);
    }

    final combinedArgs = [...dpArgs, ...vArgs];

    return db.rawQuery('''
      SELECT
        dp.id, dp.amount, dp.payment_method, dp.date, dp.notes,
        dp.document_id,
        d.document_number, d.type AS doc_type, d.recipient_name,
        d.currency_code
      FROM document_payments dp
      JOIN documents d ON d.id = dp.document_id
      WHERE $dpWhere

      UNION ALL

      SELECT
        v.id, v.paid AS amount, v.payment_method, v.date, v.notes,
        v.id AS document_id,
        v.document_number, v.type AS doc_type, v.recipient_name,
        v.currency_code
      FROM documents v
      WHERE $vWhere

      ORDER BY date DESC
    ''', combinedArgs);
  }

  /// Aggregates inflows, outflows, and net cash flow grouped by payment method
  /// for the specified period.
  Future<List<Map<String, dynamic>>> getPaymentMethodCashFlow({
    required DateTime from,
    required DateTime to,
    String? currencyCode,
  }) async {
    final db = await database;
    final fromStr = from.toIso8601String();
    final toStr = to.toIso8601String();

    final dpWhere = StringBuffer(
      "d.status != '${DocumentStatus.cancelled}' AND dp.date >= ? AND dp.date <= ? "
      "AND $nonReturnPaymentSql",
    );
    // S2-R2: returns' refunds (doc.paid) are real money movements.
    final vWhere = StringBuffer(
      "v.status NOT IN ('${DocumentStatus.draft}', '${DocumentStatus.cancelled}') "
      "AND ((v.type IN ('payment_receipt', 'expense_voucher') "
      "AND v.id NOT IN (SELECT DISTINCT receipt_document_id FROM document_payments WHERE receipt_document_id IS NOT NULL)) "
      "OR (v.type IN ('sales_return', 'purchase_return') AND v.paid > 0)) "
      "AND v.date >= ? AND v.date <= ?",
    );

    final dpArgs = <Object?>[fromStr, toStr];
    final vArgs = <Object?>[fromStr, toStr];

    if (currencyCode != null && currencyCode.isNotEmpty) {
      dpWhere.write(' AND d.currency_code = ?');
      dpArgs.add(currencyCode);
      vWhere.write(' AND v.currency_code = ?');
      vArgs.add(currencyCode);
    }

    final combinedArgs = [...dpArgs, ...vArgs];

    return db.rawQuery('''
      SELECT
        method,
        SUM(in_amount) AS in_amount,
        SUM(out_amount) AS out_amount,
        SUM(in_amount - out_amount) AS net_amount
      FROM (
        SELECT
          LOWER(COALESCE(dp.payment_method, 'cash')) AS method,
          CASE WHEN d.type IN ('invoice', 'payment_receipt') THEN dp.amount ELSE 0 END AS in_amount,
          CASE WHEN d.type IN ('purchase', 'expense_voucher') THEN dp.amount ELSE 0 END AS out_amount
        FROM document_payments dp
        JOIN documents d ON d.id = dp.document_id
        WHERE $dpWhere

        UNION ALL

        SELECT
          LOWER(COALESCE(v.payment_method, 'cash')) AS method,
          CASE WHEN v.type IN ('payment_receipt', 'purchase_return') THEN v.paid ELSE 0 END AS in_amount,
          CASE WHEN v.type IN ('expense_voucher', 'sales_return') THEN v.paid ELSE 0 END AS out_amount
        FROM documents v
        WHERE $vWhere
      )
      GROUP BY method
      ORDER BY in_amount DESC
    ''', combinedArgs);
  }

  Future<void> logAuditEvent(
    String action, {
    String? entityType,
    int? entityId,
    String? details,
    DatabaseExecutor? txn,
  }) async {
    final db = txn ?? await database;
    try {
      await AuditService.instance.logEvent(
        db,
        action,
        entityType: entityType,
        entityId: entityId,
        details: details,
      );
    } catch (e) {
      if (txn != null) {
        // Inside a business transaction: failure MUST roll back the transaction
        rethrow;
      }
      debugPrint('Audit log insert failed: $e');
      rethrow;
    }
  }

  Future<List<Map<String, dynamic>>> getRecentAuditEvents({
    int limit = 100,
  }) async {
    final db = await database;
    return db.query('audit_log', orderBy: 'timestamp DESC', limit: limit);
  }

  Future<void> closeDatabase() async {
    if (_database != null) {
      await _database!.close();
      _database = null;
    }
  }

  // ========== Tax Profiles ==========

  Future<int> insertTaxProfile(TaxProfile p) async {
    AccessGuard.require(PermissionRegistry.taxProfilesManage);
    final db = await database;
    return db.transaction((txn) async {
      if (p.isDefault) {
        await txn.update('tax_profiles', {'is_default': 0});
      }
      return txn.insert('tax_profiles', p.toMap());
    });
  }

  Future<int> updateTaxProfile(TaxProfile p) async {
    AccessGuard.require(PermissionRegistry.taxProfilesManage);
    final db = await database;
    return db.transaction((txn) async {
      if (p.isDefault) {
        await txn.update(
          'tax_profiles',
          {'is_default': 0},
          where: 'id != ?',
          whereArgs: [p.id],
        );
      }
      return txn.update(
        'tax_profiles',
        p.toMap(),
        where: 'id = ?',
        whereArgs: [p.id],
      );
    });
  }

  Future<int> deleteTaxProfile(int id) async {
    AccessGuard.require(PermissionRegistry.taxProfilesManage);
    final db = await database;
    return db.delete('tax_profiles', where: 'id = ?', whereArgs: [id]);
  }

  Future<int> countProductsUsingTaxProfile(int profileId) async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM products WHERE tax_profile_id = ?',
      [profileId],
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  Future<List<TaxProfile>> getTaxProfiles({bool activeOnly = false}) async {
    final db = await database;
    final maps = await db.query(
      'tax_profiles',
      where: activeOnly ? 'is_active = 1' : null,
      orderBy: 'is_default DESC, name',
    );
    return maps.map(TaxProfile.fromMap).toList();
  }

  Future<TaxProfile?> getTaxProfileById(int id) async {
    final db = await database;
    final maps = await db.query(
      'tax_profiles',
      where: 'id = ?',
      whereArgs: [id],
    );
    if (maps.isEmpty) return null;
    return TaxProfile.fromMap(maps.first);
  }

  Future<TaxProfile?> getDefaultTaxProfile() async {
    final db = await database;
    final maps = await db.query(
      'tax_profiles',
      where: 'is_default = 1 AND is_active = 1',
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return TaxProfile.fromMap(maps.first);
  }

  // ========== Payment Methods ==========

  Future<List<PaymentMethod>> getPaymentMethods() async {
    final db = await database;
    final maps = await db.query('payment_methods', orderBy: 'sort_order, id');
    return maps.map(PaymentMethod.fromMap).toList();
  }

  Future<List<PaymentMethod>> getEnabledPaymentMethods() async {
    final db = await database;
    final maps = await db.query(
      'payment_methods',
      where: 'is_enabled = 1',
      orderBy: 'sort_order, id',
    );
    return maps.map(PaymentMethod.fromMap).toList();
  }

  Future<PaymentMethod?> getDefaultPaymentMethod() async {
    final db = await database;
    final maps = await db.query(
      'payment_methods',
      where: 'is_default = 1',
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return PaymentMethod.fromMap(maps.first);
  }

  Future<void> setPaymentMethodEnabled(
    String key, {
    required bool enabled,
  }) async {
    AccessGuard.require(PermissionRegistry.paymentMethodsManage);
    final db = await database;
    await db.transaction((txn) async {
      await txn.update(
        'payment_methods',
        {'is_enabled': enabled ? 1 : 0},
        where: 'key = ?',
        whereArgs: [key],
      );
      // If disabling the default, move default to cash (or first enabled)
      if (!enabled) {
        final defaults = await txn.query(
          'payment_methods',
          where: 'is_default = 1 AND key = ?',
          whereArgs: [key],
        );
        if (defaults.isNotEmpty) {
          await txn.update(
            'payment_methods',
            {'is_default': 0},
            where: 'key = ?',
            whereArgs: [key],
          );
          final fallback = await txn.query(
            'payment_methods',
            where: 'is_enabled = 1 AND key != ?',
            whereArgs: [key],
            orderBy: 'sort_order, id',
            limit: 1,
          );
          if (fallback.isNotEmpty) {
            await txn.update(
              'payment_methods',
              {'is_default': 1},
              where: 'id = ?',
              whereArgs: [fallback.first['id']],
            );
          }
        }
      }
    });
  }

  Future<void> setPaymentMethodDefault(String key) async {
    AccessGuard.require(PermissionRegistry.paymentMethodsManage);
    final db = await database;
    await db.transaction((txn) async {
      await txn.update('payment_methods', {'is_default': 0});
      await txn.update(
        'payment_methods',
        {'is_default': 1, 'is_enabled': 1},
        where: 'key = ?',
        whereArgs: [key],
      );
    });
  }

  Future<int> insertCustomPaymentMethod({
    required String key,
    required String labelAr,
    required String labelEn,
  }) async {
    AccessGuard.require(PermissionRegistry.paymentMethodsManage);
    final db = await database;
    final maxOrder =
        Sqflite.firstIntValue(
          await db.rawQuery('SELECT MAX(sort_order) FROM payment_methods'),
        ) ??
        0;
    return db.insert('payment_methods', {
      'key': key,
      'label_ar': labelAr,
      'label_en': labelEn,
      'is_enabled': 1,
      'is_default': 0,
      'sort_order': maxOrder + 1,
      'is_predefined': 0,
    });
  }

  Future<void> updatePaymentMethodLabel(
    int id,
    String labelAr,
    String labelEn,
  ) async {
    AccessGuard.require(PermissionRegistry.paymentMethodsManage);
    final db = await database;
    await db.update(
      'payment_methods',
      {'label_ar': labelAr, 'label_en': labelEn},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<bool> isPaymentMethodUsedInDocuments(String key) async {
    final db = await database;
    final r1 = await db.query(
      'documents',
      columns: ['id'],
      where: 'payment_method = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (r1.isNotEmpty) return true;
    final r2 = await db.query(
      'document_payments',
      columns: ['id'],
      where: 'payment_method = ?',
      whereArgs: [key],
      limit: 1,
    );
    return r2.isNotEmpty;
  }

  Future<int> deletePaymentMethod(int id) async {
    AccessGuard.require(PermissionRegistry.paymentMethodsManage);
    final db = await database;
    final rows = await db.query(
      'payment_methods',
      columns: ['key', 'is_predefined'],
      where: 'id = ?',
      whereArgs: [id],
    );
    if (rows.isEmpty) return 0;
    final isPredefined = (rows.first['is_predefined'] as int?) == 1;
    if (isPredefined) {
      throw StateError('Cannot delete predefined payment method');
    }
    final key = rows.first['key'] as String;
    if (await isPaymentMethodUsedInDocuments(key)) {
      throw StateError(
        'Cannot delete payment method: in use by existing transactions',
      );
    }
    // S3-R1 (P1-1): no document uses the key, so its account-mapping
    // history is dropped with it; a method re-created later with the same
    // key starts on the legacy account instead of inheriting the mapping.
    return db.transaction((txn) async {
      final hist = await txn.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' "
        "AND name='payment_method_account_history'",
      );
      if (hist.isNotEmpty) {
        final n = await txn.delete(
          'payment_method_account_history',
          where: 'method_key = ?',
          whereArgs: [key],
        );
        if (n > 0) {
          await AuditService.instance.logEvent(
            txn,
            'payment_method_account_history_cleared',
            entityType: 'payment_method',
            entityId: id,
            details: 'method=$key rows=$n',
          );
        }
      }
      return txn.delete(
        'payment_methods',
        where: 'id = ? AND is_predefined = 0',
        whereArgs: [id],
      );
    });
  }

  /// Retrieves a payment method by its unique key.
  Future<PaymentMethod?> getPaymentMethodByKey(String key) async {
    final db = await database;
    final rows = await db.query(
      'payment_methods',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return PaymentMethod.fromMap(rows.first);
  }

  // ========== Cached In-App Notifications ==========
  Future<void> upsertCachedNotification(AppNotification notif) async {
    final db = await database;
    final existing = await db.query(
      'cached_notifications',
      columns: ['is_read', 'read_at'],
      where: 'server_id = ?',
      whereArgs: [notif.serverId],
      limit: 1,
    );

    if (existing.isNotEmpty) {
      final existingRead = (existing.first['is_read'] as int? ?? 0) == 1;
      final existingReadAt = existing.first['read_at'] as String?;
      final values = notif.toDbMap();
      if (existingRead) {
        values['is_read'] = 1;
        values['read_at'] = existingReadAt;
      }
      await db.update(
        'cached_notifications',
        values,
        where: 'server_id = ?',
        whereArgs: [notif.serverId],
      );
    } else {
      await db.insert(
        'cached_notifications',
        notif.toDbMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  Future<List<AppNotification>> getCachedNotifications() async {
    final db = await database;
    final rows = await db.query(
      'cached_notifications',
      orderBy: 'published_at DESC',
    );
    return rows.map((r) => AppNotification.fromDb(r)).toList();
  }

  Future<void> markNotificationAsRead(int serverId, DateTime readAt) async {
    final db = await database;
    await db.update(
      'cached_notifications',
      {'is_read': 1, 'read_at': readAt.toIso8601String()},
      where: 'server_id = ?',
      whereArgs: [serverId],
    );
  }

  Future<int> getUnreadNotificationCount() async {
    final db = await database;
    final now = DateTime.now().toIso8601String();
    final res = await db.rawQuery(
      '''
      SELECT COUNT(*) as unread_count 
      FROM cached_notifications 
      WHERE is_read = 0 
        AND (expires_at IS NULL OR expires_at > ?)
    ''',
      [now],
    );
    if (res.isEmpty) return 0;
    return (res.first['unread_count'] as num?)?.toInt() ?? 0;
  }

  /// Data-only deletion of a single cached notification row by its server ID.
  Future<int> deleteCachedNotification(int serverId) async {
    final db = await database;
    return await db.delete(
      'cached_notifications',
      where: 'server_id = ?',
      whereArgs: [serverId],
    );
  }

  /// Data-only bulk deletion of cached notifications, optionally preserving critical alerts.
  Future<int> deleteAllCachedNotifications({
    bool preserveCritical = true,
  }) async {
    final db = await database;
    if (preserveCritical) {
      return await db.delete(
        'cached_notifications',
        where: 'category != ?',
        whereArgs: ['critical'],
      );
    }
    return await db.delete('cached_notifications');
  }

  // ========== Diagnostic Reports (Milestone 2) ==========
  static const int maxPendingDiagnosticReports = 50;

  Future<int> insertDiagnosticReport(DiagnosticReport report) async {
    final db = await database;

    // Bounded storage: keep at most maxPendingDiagnosticReports (50).
    final countRes = await db.rawQuery(
      'SELECT COUNT(*) as cnt FROM diagnostic_reports',
    );
    final currentCount = (countRes.first['cnt'] as num?)?.toInt() ?? 0;
    if (currentCount >= maxPendingDiagnosticReports) {
      final excess = currentCount - maxPendingDiagnosticReports + 1;
      await db.rawDelete(
        '''
        DELETE FROM diagnostic_reports 
        WHERE id IN (
          SELECT id FROM diagnostic_reports 
          ORDER BY id ASC 
          LIMIT ?
        )
      ''',
        [excess],
      );
    }

    return db.insert(
      'diagnostic_reports',
      report.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<DiagnosticReport>> getPendingDiagnosticReports({
    int limit = 10,
  }) async {
    final db = await database;
    final rows = await db.query(
      'diagnostic_reports',
      orderBy: 'id ASC',
      limit: limit,
    );
    return rows.map((r) => DiagnosticReport.fromDb(r)).toList();
  }

  Future<int> deleteDiagnosticReports(List<String> reportUuids) async {
    if (reportUuids.isEmpty) return 0;
    final db = await database;
    final placeholders = List.filled(reportUuids.length, '?').join(',');
    return db.delete(
      'diagnostic_reports',
      where: 'report_uuid IN ($placeholders)',
      whereArgs: reportUuids,
    );
  }

  Future<int> clearAllDiagnosticReports() async {
    final db = await database;
    return db.delete('diagnostic_reports');
  }

  Future<int> getPendingDiagnosticReportCount() async {
    final db = await database;
    final res = await db.rawQuery(
      'SELECT COUNT(*) as cnt FROM diagnostic_reports',
    );
    if (res.isEmpty) return 0;
    return (res.first['cnt'] as num?)?.toInt() ?? 0;
  }

  // ========== Stocktake & Audit Log (Phase 5) ==========

  Future<StocktakeSession> createStocktakeSession({
    String? categoryFilter,
    String? notes,
  }) async {
    AccessGuard.require(PermissionRegistry.stocktakeManage);
    final db = await database;
    return db.transaction((txn) async {
      final now = DateTime.now();
      final dateStr =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
      final sessionCountRow = await txn.rawQuery(
        "SELECT COUNT(*) as cnt FROM stocktake_sessions WHERE session_number LIKE 'ST-$dateStr-%'",
      );
      final seq = ((sessionCountRow.first['cnt'] as num?)?.toInt() ?? 0) + 1;
      final sessionNumber = 'ST-$dateStr-${seq.toString().padLeft(3, '0')}';

      // 1. Insert session
      final sessionId = await txn.insert('stocktake_sessions', {
        'session_number': sessionNumber,
        'status': StocktakeSession.statusInProgress,
        'started_at': now.toIso8601String(),
        'notes': notes,
        'category_filter': categoryFilter,
        'total_items': 0,
        'matched_items': 0,
        'discrepant_items': 0,
        'created_at': now.toIso8601String(),
        'updated_at': now.toIso8601String(),
        'created_by': AccessContext.currentUserId,
      });

      // 2. Query products for session
      String where = "type = 'product' AND is_active = 1";
      List<Object?> args = [];
      if (categoryFilter != null && categoryFilter.isNotEmpty) {
        where += ' AND category = ?';
        args.add(categoryFilter);
      }

      final products = await txn.query(
        'products',
        where: where,
        whereArgs: args.isEmpty ? null : args,
        orderBy: 'name ASC',
      );

      // 3. Insert stocktake_items
      final batch = txn.batch();
      for (final p in products) {
        batch.insert('stocktake_items', {
          'session_id': sessionId,
          'product_id': p['id'],
          'baseline_quantity': (p['stock_quantity'] as num?)?.toDouble() ?? 0.0,
          'counted_quantity': null,
          'reconciled_system_quantity': null,
          'variance': null,
          'unit_cost': (p['average_cost'] as num?)?.toDouble(),
          'notes': null,
          'status': StocktakeItem.statusPending,
        });
      }
      await batch.commit(noResult: true);

      // 4. Update session total
      await txn.update(
        'stocktake_sessions',
        {'total_items': products.length},
        where: 'id = ?',
        whereArgs: [sessionId],
      );

      // 5. Audit log
      await AuditService.instance.logEvent(
        txn,
        'stocktake_started',
        entityType: 'stocktake_session',
        entityId: sessionId,
        details:
            'session="$sessionNumber" items=${products.length}${categoryFilter != null ? " category=$categoryFilter" : ""}',
      );

      return StocktakeSession(
        id: sessionId,
        sessionNumber: sessionNumber,
        status: StocktakeSession.statusInProgress,
        startedAt: now,
        notes: notes,
        categoryFilter: categoryFilter,
        totalItems: products.length,
        createdAt: now,
        updatedAt: now,
      );
    });
  }

  Future<StocktakeSession?> getStocktakeSession(int id) async {
    final db = await database;
    final rows = await db.query(
      'stocktake_sessions',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return StocktakeSession.fromMap(rows.first);
  }

  Future<List<StocktakeSession>> getAllStocktakeSessions({
    int limit = 50,
  }) async {
    final db = await database;
    final rows = await db.query(
      'stocktake_sessions',
      orderBy: 'started_at DESC',
      limit: limit,
    );
    return rows.map((r) => StocktakeSession.fromMap(r)).toList();
  }

  Future<List<StocktakeItem>> getStocktakeItems(int sessionId) async {
    final db = await database;
    final rows = await db.rawQuery(
      '''
      SELECT si.*,
             p.name AS product_name,
             p.unit AS product_unit,
             p.barcode AS product_barcode,
             p.code AS product_code,
             p.category AS product_category
      FROM stocktake_items si
      INNER JOIN products p ON p.id = si.product_id
      WHERE si.session_id = ?
      ORDER BY p.name ASC
    ''',
      [sessionId],
    );
    return rows.map((r) => StocktakeItem.fromMap(r)).toList();
  }

  Future<int> updateStocktakeItemCount(
    int itemId,
    double? countedQuantity, {
    String? notes,
  }) async {
    AccessGuard.require(PermissionRegistry.stocktakeManage);
    final db = await database;
    // S2-09: counts are frozen once submitted (and after completion).
    // S2-R5: check and write in one transaction; record who counted.
    return db.transaction((txn) async {
      final st = await txn.rawQuery(
        'SELECT s.status FROM stocktake_items i '
        'JOIN stocktake_sessions s ON s.id = i.session_id WHERE i.id = ?',
        [itemId],
      );
      if (st.isNotEmpty &&
          st.first['status'] != StocktakeSession.statusInProgress &&
          st.first['status'] != StocktakeSession.statusDraft) {
        throw const StocktakeApprovalException(
          StocktakeApprovalException.notActive,
        );
      }
      final cols = await txn.rawQuery('PRAGMA table_info(stocktake_items)');
      return txn.update(
        'stocktake_items',
        {
          'counted_quantity': countedQuantity,
          'notes': notes,
          'status': countedQuantity != null
              ? StocktakeItem.statusCounted
              : StocktakeItem.statusPending,
          if (cols.any((c) => c['name'] == 'counted_by'))
            'counted_by': countedQuantity != null
                ? AccessContext.currentUserId
                : null,
        },
        where: 'id = ?',
        whereArgs: [itemId],
      );
    });
  }

  // ---------- S2-09: stocktake maker/checker ----------
  /// app_settings key: 'true' = a stocktake must be submitted (maker) and
  /// approved (checker) before adjustments apply. Default off: finalize
  /// applies directly as before.
  static const String stocktakeApprovalSetting = 'stocktake_approval_required';

  /// app_settings key: 'true' = the submitter may approve their own count in
  /// multi-user mode. Single-user installs always may (one user).
  static const String stocktakeSelfApprovalSetting = 'stocktake_self_approval';

  Future<bool> isStocktakeApprovalRequired({DatabaseExecutor? txn}) async =>
      (await getSetting(stocktakeApprovalSetting, txn: txn)) == 'true';

  Future<bool> isStocktakeSelfApprovalAllowed({DatabaseExecutor? txn}) async =>
      (await getSetting(stocktakeSelfApprovalSetting, txn: txn)) == 'true';

  Future<void> setStocktakeApprovalSettings({
    required bool required,
    required bool allowSelfApproval,
  }) async {
    AccessGuard.require(PermissionRegistry.settingsManage);
    final db = await database;
    await db.transaction((txn) async {
      final oldReq = await isStocktakeApprovalRequired(txn: txn);
      final oldSelf = await isStocktakeSelfApprovalAllowed(txn: txn);
      if (oldReq == required && oldSelf == allowSelfApproval) return;
      await setSetting(
        stocktakeApprovalSetting,
        required ? 'true' : 'false',
        txn: txn,
      );
      await setSetting(
        stocktakeSelfApprovalSetting,
        allowSelfApproval ? 'true' : 'false',
        txn: txn,
      );
      await AuditService.instance.logEvent(
        txn,
        'stocktake_approval_settings_changed',
        entityType: 'setting',
        details:
            'required=$oldReq->$required self_approval=$oldSelf->$allowSelfApproval',
      );
    });
  }

  Future<StocktakeSession> _stocktakeSessionTxn(
    DatabaseExecutor txn,
    int sessionId,
  ) async {
    final rows = await txn.query(
      'stocktake_sessions',
      where: 'id = ?',
      whereArgs: [sessionId],
      limit: 1,
    );
    if (rows.isEmpty) throw StateError('Stocktake session not found');
    return StocktakeSession.fromMap(rows.first);
  }

  /// Maker: hands the counts in for approval (counts are frozen). Requires
  /// `stocktake.manage`; audited. No stock change.
  Future<void> submitStocktakeSession(int sessionId) async {
    AccessGuard.require(PermissionRegistry.stocktakeManage);
    final db = await database;
    await db.transaction((txn) async {
      final session = await _stocktakeSessionTxn(txn, sessionId);
      if (!session.isActive) {
        throw const StocktakeApprovalException(
          StocktakeApprovalException.notActive,
        );
      }
      final now = DateTime.now().toIso8601String();
      await txn.update(
        'stocktake_sessions',
        {
          'status': StocktakeSession.statusSubmitted,
          'submitted_by': AccessContext.currentUserId,
          'submitted_at': now,
          'updated_at': now,
        },
        where: 'id = ?',
        whereArgs: [sessionId],
      );
      await AuditService.instance.logEvent(
        txn,
        'stocktake_submitted',
        entityType: 'stocktake_session',
        entityId: sessionId,
        details: 'session="${session.sessionNumber}"',
      );
    });
  }

  /// Checker: sends a submitted count back for recounting. Requires
  /// `stocktake.finalize`; audited. No stock change.
  Future<void> rejectStocktakeSession(int sessionId, {String? reason}) async {
    AccessGuard.require(PermissionRegistry.stocktakeFinalize);
    final db = await database;
    await db.transaction((txn) async {
      final session = await _stocktakeSessionTxn(txn, sessionId);
      if (!session.isSubmitted) {
        throw const StocktakeApprovalException(
          StocktakeApprovalException.notSubmitted,
        );
      }
      await txn.update(
        'stocktake_sessions',
        {
          'status': StocktakeSession.statusInProgress,
          'submitted_by': null,
          'submitted_at': null,
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [sessionId],
      );
      await AuditService.instance.logEvent(
        txn,
        'stocktake_rejected',
        entityType: 'stocktake_session',
        entityId: sessionId,
        details:
            'session="${session.sessionNumber}" submitted_by=${session.submittedBy}'
            '${(reason ?? '').trim().isEmpty ? '' : ' reason="${reason!.trim()}"'}',
      );
    });
  }

  /// Checker: approves a submitted count and applies its adjustments through
  /// the same path as [finalizeStocktakeSession] (StockLedger only). The
  /// checker must differ from the submitter unless self-approval is allowed
  /// (always in single-user mode).
  Future<Map<String, dynamic>> approveStocktakeSession(
    int sessionId, {
    String? notes,
  }) => _finalizeStocktakeSession(sessionId, notes: notes, approval: true);

  Future<Map<String, dynamic>> finalizeStocktakeSession(
    int sessionId, {
    String? notes,
  }) => _finalizeStocktakeSession(sessionId, notes: notes, approval: false);

  Future<Map<String, dynamic>> _finalizeStocktakeSession(
    int sessionId, {
    String? notes,
    required bool approval,
  }) async {
    AccessGuard.require(PermissionRegistry.stocktakeFinalize);
    AccessGuard.require(PermissionRegistry.stockAdjust);
    final db = await database;
    return db.transaction((txn) async {
      await assertPeriodOpen(DateTime.now(), txn: txn);
      final sessionRow = await txn.query(
        'stocktake_sessions',
        where: 'id = ?',
        whereArgs: [sessionId],
        limit: 1,
      );
      if (sessionRow.isEmpty) {
        throw StateError('Stocktake session not found');
      }
      final session = StocktakeSession.fromMap(sessionRow.first);
      if (session.isCompleted) {
        throw StateError('Stocktake session is already completed');
      }
      if (session.isCancelled) {
        throw StateError('Stocktake session is cancelled');
      }
      final me = AccessContext.currentUserId;
      if (approval) {
        if (!session.isSubmitted) {
          throw const StocktakeApprovalException(
            StocktakeApprovalException.notSubmitted,
          );
        }
        final selfOk =
            !SessionManager.instance.isMultiUserEnabled ||
            await isStocktakeSelfApprovalAllowed(txn: txn);
        if (!selfOk) {
          // S2-R5: a user who entered counts may not approve them either.
          final counted = await txn.rawQuery(
            'SELECT 1 FROM stocktake_items WHERE session_id = ? '
            'AND counted_by = ? LIMIT 1',
            [sessionId, me],
          );
          if (session.submittedBy == me || counted.isNotEmpty) {
            throw const StocktakeApprovalException(
              StocktakeApprovalException.selfApproval,
            );
          }
        }
      } else if (await isStocktakeApprovalRequired(txn: txn)) {
        throw const StocktakeApprovalException(
          StocktakeApprovalException.approvalRequired,
        );
      }

      final items = await txn.rawQuery(
        '''
        SELECT si.*, p.stock_quantity AS current_stock, p.average_cost, p.cost_status, p.purchase_price, p.name AS product_name
        FROM stocktake_items si
        INNER JOIN products p ON p.id = si.product_id
        WHERE si.session_id = ?
      ''',
        [sessionId],
      );

      int matchedCount = 0;
      int discrepantCount = 0;
      int adjustedCount = 0;
      int interimConflictCount = 0;
      final now = DateTime.now();

      for (final row in items) {
        final itemId = row['id'] as int;
        final productId = row['product_id'] as int;
        final counted = (row['counted_quantity'] as num?)?.toDouble();
        final currentStock = (row['current_stock'] as num?)?.toDouble() ?? 0.0;
        final baselineQuantity =
            (row['baseline_quantity'] as num?)?.toDouble() ?? currentStock;
        final interimMovement = currentStock - baselineQuantity;
        if (interimMovement.abs() > 0.0001) {
          interimConflictCount++;
        }
        double? effectiveCost = (row['average_cost'] as num?)?.toDouble();
        if (effectiveCost == null || effectiveCost <= 0) {
          effectiveCost = (row['purchase_price'] as num?)?.toDouble();
        }
        if (effectiveCost == null || effectiveCost <= 0) {
          effectiveCost = (row['unit_cost'] as num?)?.toDouble();
        }
        if (effectiveCost != null && effectiveCost <= 0) {
          effectiveCost = null;
        }
        final costStatus = (row['cost_status'] as String?) ?? 'unknown';

        if (counted == null) {
          // Uncounted item: do not alter stock
          await txn.update(
            'stocktake_items',
            {
              'reconciled_system_quantity': currentStock,
              'status': StocktakeItem.statusSkipped,
            },
            where: 'id = ?',
            whereArgs: [itemId],
          );
          continue;
        }

        final countDiscrepancy = counted - baselineQuantity;
        if (countDiscrepancy.abs() < 0.0001) {
          matchedCount++;
          await txn.update(
            'stocktake_items',
            {
              'reconciled_system_quantity': currentStock,
              'variance': 0.0,
              'status': StocktakeItem.statusMatched,
            },
            where: 'id = ?',
            whereArgs: [itemId],
          );
        } else {
          discrepantCount++;
          adjustedCount++;

          // Apply physical count discrepancy onto current live stock so intervening transactions are never discarded
          final newStock = math.max(0.0, currentStock + countDiscrepancy);
          final appliedDelta = newStock - currentStock;

          final totalCost = effectiveCost != null
              ? (appliedDelta.abs() * effectiveCost)
              : null;
          await StockLedger.record(
            txn,
            productId: productId,
            deltaQuantity: appliedDelta,
            newStockQuantity: newStock,
            type: StockMovement.typeAdjustment,
            unitCost: effectiveCost,
            totalCost: totalCost,
            costStatus: costStatus,
            provenance: 'stocktake',
            date: now,
            notes: interimMovement.abs() > 0.0001
                ? 'تسوية جرد المخزون: ${session.sessionNumber} (فارق: $countDiscrepancy, حركة بينية: $interimMovement)'
                : 'تسوية جرد المخزون: ${session.sessionNumber}',
            reason: appliedDelta > 0 ? 'count_gain' : 'count_loss',
          );

          // 3. Update stocktake item record
          await txn.update(
            'stocktake_items',
            {
              'reconciled_system_quantity': currentStock,
              'variance': countDiscrepancy,
              'unit_cost': effectiveCost,
              'status': StocktakeItem.statusReconciled,
            },
            where: 'id = ?',
            whereArgs: [itemId],
          );
        }
      }

      // Finalize session
      await txn.update(
        'stocktake_sessions',
        {
          'status': StocktakeSession.statusCompleted,
          'completed_at': now.toIso8601String(),
          'matched_items': matchedCount,
          'discrepant_items': discrepantCount,
          'notes': notes ?? session.notes,
          'updated_at': now.toIso8601String(),
          if (approval) 'approved_by': me,
          if (approval) 'approved_at': now.toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [sessionId],
      );

      if (approval) {
        await AuditService.instance.logEvent(
          txn,
          'stocktake_approved',
          entityType: 'stocktake_session',
          entityId: sessionId,
          details:
              'session="${session.sessionNumber}" submitted_by=${session.submittedBy} approved_by=$me',
        );
      }

      // Audit log
      await logAuditEvent(
        'stocktake_finalized',
        entityType: 'stocktake_session',
        entityId: sessionId,
        details:
            'session="${session.sessionNumber}" matched=$matchedCount discrepant=$discrepantCount adjusted=$adjustedCount interimConflicts=$interimConflictCount',
        txn: txn,
      );

      return {
        'matched': matchedCount,
        'discrepant': discrepantCount,
        'adjusted': adjustedCount,
        'session_number': session.sessionNumber,
        'interim_conflicts': interimConflictCount,
      };
    });
  }

  Future<void> cancelStocktakeSession(int sessionId) async {
    AccessGuard.require(PermissionRegistry.stocktakeManage);
    final db = await database;
    await db.transaction((txn) async {
      final sessionRow = await txn.query(
        'stocktake_sessions',
        where: 'id = ?',
        whereArgs: [sessionId],
        limit: 1,
      );
      if (sessionRow.isEmpty) return;
      final session = StocktakeSession.fromMap(sessionRow.first);
      if (session.isCompleted) {
        throw StateError('Cannot cancel completed stocktake session');
      }

      await txn.update(
        'stocktake_sessions',
        {
          'status': StocktakeSession.statusCancelled,
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [sessionId],
      );

      await AuditService.instance.logEvent(
        txn,
        'stocktake_cancelled',
        entityType: 'stocktake_session',
        entityId: sessionId,
        details: 'session="${session.sessionNumber}"',
      );
    });
  }

  Future<List<Map<String, dynamic>>> getAuditEvents({
    String? action,
    String? entityType,
    int? entityId,
    DateTime? from,
    DateTime? to,
    int limit = 200,
  }) async {
    final db = await database;
    final conditions = <String>[];
    final args = <Object?>[];

    if (action != null && action.isNotEmpty && action != 'all') {
      conditions.add('action = ?');
      args.add(action);
    }
    if (entityType != null && entityType.isNotEmpty) {
      conditions.add('entity_type = ?');
      args.add(entityType);
    }
    if (entityId != null) {
      conditions.add('entity_id = ?');
      args.add(entityId);
    }
    if (from != null) {
      conditions.add('timestamp >= ?');
      args.add(from.toIso8601String());
    }
    if (to != null) {
      conditions.add('timestamp <= ?');
      args.add(to.toIso8601String());
    }

    final where = conditions.isEmpty ? null : conditions.join(' AND ');
    return db.query(
      'audit_log',
      where: where,
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'timestamp DESC',
      limit: limit,
    );
  }
}
