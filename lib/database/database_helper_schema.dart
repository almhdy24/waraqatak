part of 'database_helper.dart';

// S4-02 (F-22): additive, idempotent schema steps moved out of the main
// file (bodies unchanged; `DatabaseHelper.ensure*` delegate here).

Future<void> _ensureManualJournalImpl(DatabaseExecutor db) async {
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
    await db.execute('ALTER TABLE manual_journal_entries ADD COLUMN kind TEXT');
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

Future<void> _ensureFixedAssetsImpl(DatabaseExecutor db) async {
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
  for (final a in DatabaseHelper.fixedAssetAccountSeeds) {
    await db.insert('accounts', {
      ...a,
      'is_system': 1,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }
  // S3-R2 rule: a user's own row with one of these codes is kept as is.
}

Future<void> _ensureBudgetsImpl(DatabaseExecutor db) async {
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

Future<void> _ensureBankReconciliationImpl(DatabaseExecutor db) async {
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

Future<void> _ensureChequesImpl(DatabaseExecutor db) async {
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

Future<void> _ensureInstallmentsImpl(DatabaseExecutor db) async {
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

Future<void> _ensureCashShiftsImpl(DatabaseExecutor db) async {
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

Future<void> _ensurePriceHistoryImpl(DatabaseExecutor db) async {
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
  await db.execute('DROP TRIGGER IF EXISTS trg_products_history_average_cost');
  for (final f in DatabaseHelper.priceHistoryFields) {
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

/// Adds [column] to [table] when missing (additive, idempotent).
Future<void> _addColumnIfMissing(
  DatabaseExecutor db,
  String table,
  String column,
  String definition,
) async {
  final cols = await db.rawQuery('PRAGMA table_info($table)');
  if (cols.any((c) => c['name'] == column)) return;
  await db.execute('ALTER TABLE $table ADD COLUMN $column $definition');
}

/// S4-03: warehouses (default row id 1 seeded), transfers, and the
/// nullable `warehouse_id` on stock movements / documents (NULL = default
/// warehouse, so every existing row keeps its meaning).
Future<void> _ensureWarehousesImpl(DatabaseExecutor db) async {
  await db.execute('''
      CREATE TABLE IF NOT EXISTS warehouses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        is_default INTEGER NOT NULL DEFAULT 0,
        is_active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT
      )
    ''');
  await db.rawInsert(
    'INSERT OR IGNORE INTO warehouses (id, name, is_default, is_active, created_at) '
    "VALUES (1, 'Main', 1, 1, ?)",
    [DateTime.now().toIso8601String()],
  );
  await db.execute('''
      CREATE TABLE IF NOT EXISTS stock_transfers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER NOT NULL,
        from_warehouse_id INTEGER NOT NULL,
        to_warehouse_id INTEGER NOT NULL,
        quantity REAL NOT NULL,
        transfer_date TEXT NOT NULL,
        notes TEXT,
        out_movement_id INTEGER,
        in_movement_id INTEGER,
        created_at TEXT,
        created_by TEXT
      )
    ''');
  await _addColumnIfMissing(db, 'stock_movements', 'warehouse_id', 'INTEGER');
  await _addColumnIfMissing(db, 'documents', 'warehouse_id', 'INTEGER');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_stock_movements_warehouse '
    'ON stock_movements(warehouse_id, product_id)',
  );
}

/// S4-04: batch/lot labels with expiry for received stock (optional per
/// product: a product has batches when rows exist). Labels only: stock and
/// cost stay in StockLedger; remaining per batch is derived (FEFO).
Future<void> _ensureStockBatchesImpl(DatabaseExecutor db) async {
  await db.execute('''
      CREATE TABLE IF NOT EXISTS stock_batches (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER NOT NULL,
        batch_no TEXT NOT NULL,
        expiry_date TEXT,
        quantity REAL NOT NULL,
        received_date TEXT NOT NULL,
        document_id INTEGER,
        notes TEXT,
        is_voided INTEGER NOT NULL DEFAULT 0,
        created_at TEXT,
        created_by TEXT
      )
    ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_stock_batches_product '
    'ON stock_batches(product_id, expiry_date)',
  );
}

/// S4-06: product variants (a variant is a normal product pointing at its
/// parent) and bundle definitions (components per bundle product).
Future<void> _ensureVariantsBundlesImpl(DatabaseExecutor db) async {
  await _addColumnIfMissing(db, 'products', 'parent_product_id', 'INTEGER');
  await _addColumnIfMissing(db, 'products', 'variant_label', 'TEXT');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS product_bundle_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        bundle_product_id INTEGER NOT NULL,
        component_product_id INTEGER NOT NULL,
        quantity REAL NOT NULL
      )
    ''');
  await db.execute(
    'CREATE UNIQUE INDEX IF NOT EXISTS idx_bundle_items_key '
    'ON product_bundle_items(bundle_product_id, component_product_id)',
  );
}

/// S4-07: files attached to documents (stored in the app folder; the row
/// keeps name/size/type; removal is a soft delete kept for audit).
Future<void> _ensureDocumentAttachmentsImpl(DatabaseExecutor db) async {
  await db.execute('''
      CREATE TABLE IF NOT EXISTS document_attachments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        document_id INTEGER NOT NULL,
        file_name TEXT NOT NULL,
        stored_path TEXT NOT NULL,
        size_bytes INTEGER NOT NULL,
        created_at TEXT NOT NULL,
        created_by TEXT,
        is_deleted INTEGER NOT NULL DEFAULT 0
      )
    ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_document_attachments_doc '
    'ON document_attachments(document_id)',
  );
}

/// S4-08: non-posting order documents (sales orders, delivery notes,
/// purchase orders, goods receipts) kept apart from `documents`, so no
/// stock, journal or report path ever sees them; converted into a draft
/// invoice/purchase through the normal document path.
Future<void> _ensureOrderDocumentsImpl(DatabaseExecutor db) async {
  await db.execute('''
      CREATE TABLE IF NOT EXISTS order_documents (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL,
        number TEXT NOT NULL,
        date TEXT NOT NULL,
        contact_id INTEGER,
        recipient_name TEXT,
        notes TEXT,
        status TEXT NOT NULL DEFAULT 'open',
        converted_document_id INTEGER,
        source_order_id INTEGER,
        created_at TEXT,
        created_by TEXT
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS order_document_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        order_id INTEGER NOT NULL,
        product_id INTEGER,
        description TEXT NOT NULL,
        quantity REAL NOT NULL,
        price REAL NOT NULL,
        taxable INTEGER NOT NULL DEFAULT 1,
        pricing_category TEXT,
        sale_unit TEXT,
        unit_conversion_factor REAL NOT NULL DEFAULT 1,
        base_quantity REAL
      )
    ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_order_document_items_order '
    'ON order_document_items(order_id)',
  );
}

/// S4-09: employees (light) and links from expense vouchers to them.
Future<void> _ensureEmployeesImpl(DatabaseExecutor db) async {
  await db.execute('''
      CREATE TABLE IF NOT EXISTS employees (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        phone TEXT,
        job_title TEXT,
        monthly_salary REAL NOT NULL DEFAULT 0,
        is_active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS employee_payments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        employee_id INTEGER NOT NULL,
        document_id INTEGER NOT NULL UNIQUE,
        kind TEXT NOT NULL,
        period TEXT,
        created_at TEXT
      )
    ''');
}
