-- Historical _createTables and seeds from 28b4ccb lib/database/database_helper.dart;
PRAGMA user_version = 24;
CREATE TABLE payment_methods (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        key TEXT UNIQUE NOT NULL,
        label_ar TEXT NOT NULL,
        label_en TEXT NOT NULL,
        is_enabled INTEGER NOT NULL DEFAULT 0,
        is_default INTEGER NOT NULL DEFAULT 0,
        sort_order INTEGER NOT NULL DEFAULT 0,
        is_predefined INTEGER NOT NULL DEFAULT 1
      );
INSERT INTO payment_methods VALUES (1, 'cash', 'نقداً', 'Cash', 1, 1, 1, 1);
INSERT INTO payment_methods VALUES (2, 'bankak', 'بنكك', 'Bankak', 1, 0, 2, 1);
INSERT INTO payment_methods VALUES (3, 'fawry', 'فوري', 'Fawry', 1, 0, 3, 1);
INSERT INTO payment_methods VALUES (4, 'okash', 'أوكاش', 'O-Cash', 1, 0, 4, 1);
INSERT INTO payment_methods VALUES (5, 'bank', 'تحويل بنكي', 'Bank transfer', 1, 0, 5, 1);
INSERT INTO payment_methods VALUES (6, 'cheque', 'شيك', 'Cheque', 1, 0, 6, 1);
CREATE TABLE tax_profiles (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        type TEXT DEFAULT 'vat',
        rate REAL DEFAULT 0,
        is_active INTEGER DEFAULT 1,
        is_default INTEGER DEFAULT 0,
        calculation_mode TEXT DEFAULT 'exclusive',
        notes TEXT
      );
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
      );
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
        updated_at TEXT
      );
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
        created_at TEXT,
        updated_at TEXT
      );
CREATE INDEX idx_products_name ON products(name);
CREATE INDEX idx_products_barcode ON products(barcode);
CREATE INDEX idx_products_category ON products(category);
CREATE TABLE product_units (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER NOT NULL,
        unit_name TEXT NOT NULL,
        conversion_factor REAL NOT NULL,
        sale_price REAL,
        wholesale_price REAL,
        is_default_sale INTEGER DEFAULT 0,
        FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE CASCADE
      );
CREATE INDEX idx_product_units_product ON product_units(product_id);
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
        FOREIGN KEY (product_id) REFERENCES products(id),
        FOREIGN KEY (reference_document_id) REFERENCES documents(id) ON DELETE SET NULL
      );
CREATE INDEX idx_stock_movements_product ON stock_movements(product_id);
CREATE INDEX idx_stock_movements_cost ON stock_movements(cost_status);
CREATE INDEX idx_stock_movements_ref_doc ON stock_movements(reference_document_id);
CREATE INDEX idx_stock_movements_date ON stock_movements(date);
CREATE TABLE documents (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        type TEXT NOT NULL,
        document_number TEXT NOT NULL,
        date TEXT NOT NULL,
        contact_id INTEGER,
        recipient_name TEXT,
        recipient_phone TEXT,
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
        FOREIGN KEY (contact_id) REFERENCES contacts (id),
        FOREIGN KEY (related_document_id) REFERENCES documents (id)
      );
CREATE INDEX idx_documents_contact ON documents(contact_id);
CREATE INDEX idx_documents_related ON documents(related_document_id);
CREATE INDEX idx_documents_type_status_date ON documents(type, status, date);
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
        FOREIGN KEY (document_id) REFERENCES documents (id) ON DELETE CASCADE,
        FOREIGN KEY (product_id) REFERENCES products (id)
      );
CREATE INDEX idx_document_items_doc ON document_items(document_id);
CREATE INDEX idx_document_items_prod ON document_items(product_id);
CREATE TABLE document_counters (
        type TEXT PRIMARY KEY,
        next_number INTEGER NOT NULL
      );
CREATE TABLE document_payments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        document_id INTEGER NOT NULL,
        amount REAL NOT NULL,
        payment_method TEXT,
        date TEXT NOT NULL,
        notes TEXT,
        receipt_document_id INTEGER,
        payment_origin TEXT,
        FOREIGN KEY (document_id) REFERENCES documents (id) ON DELETE CASCADE,
        FOREIGN KEY (receipt_document_id) REFERENCES documents (id)
      );
CREATE INDEX idx_document_payments_doc ON document_payments(document_id);
CREATE INDEX idx_document_payments_receipt ON document_payments(receipt_document_id);
CREATE INDEX idx_document_payments_date ON document_payments(date);
CREATE INDEX idx_document_payments_origin ON document_payments(payment_origin);
CREATE TABLE audit_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        action TEXT NOT NULL,
        entity_type TEXT,
        entity_id INTEGER,
        details TEXT,
        timestamp TEXT NOT NULL
      );
CREATE TABLE cached_notifications (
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
      );
CREATE INDEX idx_cached_notif_server ON cached_notifications(server_id);
CREATE INDEX idx_cached_notif_read ON cached_notifications(is_read);
CREATE TABLE diagnostic_reports (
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
      );
CREATE INDEX idx_diag_uuid ON diagnostic_reports(report_uuid);
CREATE INDEX idx_diag_created ON diagnostic_reports(created_at);
CREATE TABLE stocktake_sessions (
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
      );
CREATE INDEX idx_stocktake_sessions_status ON stocktake_sessions(status);
CREATE TABLE stocktake_items (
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
      );
CREATE INDEX idx_stocktake_items_session ON stocktake_items(session_id);
CREATE INDEX idx_stocktake_items_product ON stocktake_items(product_id);
CREATE INDEX idx_audit_log_action ON audit_log(action);
CREATE INDEX idx_audit_log_timestamp ON audit_log(timestamp);
