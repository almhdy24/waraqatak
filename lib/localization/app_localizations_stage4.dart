// ignore_for_file: non_constant_identifier_names

part of 'app_localizations.dart';

/// Stage 4 strings (kept out of the main file, S4-02).
extension Stage4Strings on AppLocalizations {
  // S4-03: warehouses
  String get perm_warehouses_manage_name =>
      _t('إدارة المخازن والتحويلات', 'Manage Warehouses & Transfers');
  String get perm_warehouses_manage_desc => _t(
    'إضافة المخازن وتحويل المخزون بينها',
    'Add warehouses and transfer stock between them',
  );
  String get warehousesTitle => _t('المخازن والفروع', 'Warehouses & branches');
  String get warehousesEnabledLabel =>
      _t('تفعيل المخازن المتعددة', 'Enable multiple warehouses');
  String get warehousesEnabledHint => _t(
    'عند التفعيل يُتحقق من توفر الكمية في مخزن المستند ويُسمح بالتحويل بين المخازن',
    'When on, sales check stock in the document warehouse and transfers between warehouses are allowed',
  );
  String get defaultWarehouseName => _t('المخزن الرئيسي', 'Main warehouse');
  String get addWarehouse => _t('إضافة مخزن', 'Add warehouse');
  String get warehouseName => _t('اسم المخزن', 'Warehouse name');
  String get selectProduct => _t('اختر منتجاً', 'Select a product');
  String get stockTransfer => _t('تحويل مخزني', 'Stock transfer');
  String get fromWarehouse => _t('من مخزن', 'From warehouse');
  String get toWarehouse => _t('إلى مخزن', 'To warehouse');
  String get warehouseInactive => _t('غير نشط', 'Inactive');
  String get deactivateWarehouse => _t('تعطيل', 'Deactivate');
  String get activateWarehouse => _t('تفعيل', 'Activate');
  String get stockByWarehouse => _t('المخزون حسب المخزن', 'Stock by warehouse');
  String warehouseLabel(String name, bool isDefault) =>
      isDefault && name == 'Main' ? defaultWarehouseName : name;
  String warehouseErrorMessage(String code) => switch (code) {
    'disabled' => _t(
      'المخازن المتعددة غير مفعّلة',
      'Multiple warehouses are off',
    ),
    'invalid_name' => _t('اسم غير صالح', 'Invalid name'),
    'invalid_warehouse' => _t('مخزن غير صالح', 'Invalid warehouse'),
    'same_warehouse' => _t(
      'اختر مخزنين مختلفين',
      'Choose two different warehouses',
    ),
    'invalid_quantity' => _t('كمية غير صالحة', 'Invalid quantity'),
    'insufficient' => _t(
      'الكمية غير متوفرة في المخزن المصدر',
      'Not enough stock in the source warehouse',
    ),
    'not_stocked' => _t(
      'هذا المنتج لا يُتابَع مخزونه',
      'This item is not stocked',
    ),
    'default_locked' => _t(
      'لا يمكن تعطيل المخزن الرئيسي',
      'The main warehouse cannot be deactivated',
    ),
    'has_stock' => _t(
      'المخزن فيه بضاعة؛ حوّلها إلى مخزن آخر أولاً',
      'The warehouse holds stock; transfer it to another warehouse first',
    ),
    _ => _t('تعذر تنفيذ العملية', 'The operation failed'),
  };

  // S4-04: batches / expiry
  String get batchesTitle =>
      _t('التشغيلات وتواريخ الانتهاء', 'Batches & expiry');
  String get addBatch => _t('إضافة تشغيلة', 'Add batch');
  String get batchNo => _t('رقم التشغيلة', 'Batch / lot no.');
  String get expiryDate => _t('تاريخ الانتهاء', 'Expiry date');
  String get expiredLabel => _t('منتهية', 'Expired');
  String get batchRemaining => _t('المتبقي (تقديري)', 'Remaining (estimated)');
  String get batchesHint => _t(
    'المتبقي محسوب بافتراض خروج الأقرب انتهاءً أولاً',
    'Remaining assumes the earliest expiry leaves first',
  );
  String get expiringWithinDays =>
      _t('ينتهي خلال (بالأيام)', 'Expiring within (days)');
  String get noExpiringBatches =>
      _t('لا توجد تشغيلات قريبة الانتهاء', 'No batches expiring soon');
  String get voidBatch => _t('إلغاء التشغيلة', 'Void batch');
  String batchErrorMessage(String code) => switch (code) {
    'invalid_batch' => _t('رقم تشغيلة غير صالح', 'Invalid batch number'),
    'invalid_quantity' => _t('كمية غير صالحة', 'Invalid quantity'),
    'not_stocked' => _t(
      'هذا المنتج لا يُتابَع مخزونه',
      'This item is not stocked',
    ),
    'not_found' => _t('التشغيلة غير موجودة', 'Batch not found'),
    _ => _t('تعذر تنفيذ العملية', 'The operation failed'),
  };

  // S4-05: FIFO costing option
  String get fifoTitle =>
      _t('تقييم المخزون بطريقة الوارد أولاً', 'FIFO stock valuation');
  String get fifoEnabledLabel =>
      _t('عرض تقييم الوارد أولاً صادر أولاً', 'Show FIFO valuation');
  String get fifoHint => _t(
    'الدفاتر تبقى بالمتوسط المرجح؛ هذا عرض للمقارنة فقط',
    'The books stay on weighted average; this is a comparison only',
  );
  String get fifoBookValue =>
      _t('قيمة الدفاتر (متوسط)', 'Book value (average)');
  String get fifoValue => _t('قيمة الوارد أولاً', 'FIFO value');
  String get fifoDifference => _t('الفرق', 'Difference');
  String get fifoUnreliable => _t(
    'غير موثوق (تكلفة أو حركات ناقصة)',
    'Unreliable (missing cost or movements)',
  );

  // S4-07: attachments
  String get attachmentsTitle => _t('المرفقات', 'Attachments');
  String get addAttachment => _t('إرفاق ملف', 'Attach a file');
  String get noAttachments => _t('لا توجد مرفقات', 'No attachments');
  String get removeAttachment => _t('حذف المرفق', 'Remove attachment');
  String attachmentErrorMessage(String code) => switch (code) {
    'too_large' => _t(
      'الملف أكبر من 10 ميغابايت. اختر ملفاً أصغر.',
      'The file is larger than 10 MB. Choose a smaller file.',
    ),
    'empty' => _t('الملف فارغ', 'The file is empty'),
    'not_found' => _t('غير موجود', 'Not found'),
    _ => _t('تعذر تنفيذ العملية', 'The operation failed'),
  };

  // S4-08: orders / delivery notes / POs / goods receipts
  String get ordersTitle => _t(
    'الطلبات وأذونات التسليم والاستلام',
    'Orders, delivery notes & receipts',
  );
  String orderKindLabel(String k) => switch (k) {
    'sales_order' => _t('أمر بيع', 'Sales order'),
    'delivery_note' => _t('إذن تسليم', 'Delivery note'),
    'purchase_order' => _t('أمر شراء', 'Purchase order'),
    _ => _t('إذن استلام', 'Goods receipt'),
  };
  String orderStatusLabel(String s) => switch (s) {
    'open' => _t('مفتوح', 'Open'),
    'converted' => _t('محوّل', 'Converted'),
    _ => _t('ملغى', 'Cancelled'),
  };
  String get newOrder => _t('مستند جديد', 'New document');
  String get convertToDraft =>
      _t('تحويل إلى مسودة فاتورة', 'Convert to draft invoice');
  String get toFulfilment =>
      _t('إنشاء إذن تسليم أو استلام', 'Create delivery/receipt note');
  String get ordersHint => _t(
    'هذه المستندات لا تغيّر المخزون ولا الحسابات حتى تُصدَر الفاتورة',
    'These documents do not change stock or accounts until the invoice is issued',
  );
  String orderErrorMessage(String code) => switch (code) {
    'no_lines' => _t('أضف بنداً واحداً على الأقل', 'Add at least one line'),
    'invalid_line' => _t('بند غير صالح', 'Invalid line'),
    'not_open' => _t('المستند ليس مفتوحاً', 'The document is not open'),
    _ => _t('تعذر تنفيذ العملية', 'The operation failed'),
  };

  // S4-09: employees
  String get perm_employees_manage_name =>
      _t('إدارة الموظفين والرواتب', 'Manage Employees & Pay');
  String get perm_employees_manage_desc => _t(
    'إضافة الموظفين وتسجيل الرواتب والسلف والعمولات',
    'Add employees and record salaries, advances and commissions',
  );
  String get employeesTitle => _t('الموظفون', 'Employees');
  String get addEmployee => _t('إضافة موظف', 'Add employee');
  String get employeeName => _t('اسم الموظف', 'Employee name');
  String get monthlySalary => _t('الراتب الشهري', 'Monthly salary');
  String get recordEmployeePayment => _t('تسجيل دفعة', 'Record payment');
  String get totalPaidLabel => _t('إجمالي المدفوع', 'Total paid');
  String employeePayKind(String k) => switch (k) {
    'salary' => _t('راتب', 'Salary'),
    'advance' => _t('سلفة', 'Advance'),
    _ => _t('عمولة', 'Commission'),
  };
  String employeeErrorMessage(String code) => switch (code) {
    'invalid_name' => _t('اسم غير صالح', 'Invalid name'),
    'invalid_amount' => _t('مبلغ غير صالح', 'Invalid amount'),
    'inactive' => _t('الموظف غير نشط', 'The employee is inactive'),
    _ => _t('تعذر تنفيذ العملية', 'The operation failed'),
  };

  // S4-12: import helpers
  String get importContactsCsv => _t(
    'استيراد العملاء والموردين (CSV)',
    'Import customers & suppliers (CSV)',
  );
  String importContactsSummary(int ok, int skipped) => _t(
    'سيتم استيراد $ok، وتجاهل $skipped (مكرر أو ناقص)',
    '$ok will be imported, $skipped skipped (duplicate or incomplete)',
  );

  // S4-13: labels, onboarding, forecasting-lite
  String get insightsTitle =>
      _t('البدء والتوقعات والملصقات', 'Getting started, forecast & labels');
  String get gettingStarted => _t('خطوات البدء', 'Getting started');
  String onboardingStep(String k) => switch (k) {
    'business' => _t('بيانات النشاط التجاري', 'Business details'),
    'product' => _t('إضافة منتج', 'Add a product'),
    'contact' => _t('إضافة عميل أو مورد', 'Add a customer or supplier'),
    'invoice' => _t('إصدار أول فاتورة', 'Issue a first invoice'),
    'payment_methods' => _t(
      'تفعيل طرق دفع (بنكك…)',
      'Enable payment methods (Bankak…)',
    ),
    _ => _t('إنشاء نسخة احتياطية', 'Make a backup'),
  };
  String get stockForecast =>
      _t('توقع نفاد المخزون (30 يوماً)', 'Stock forecast (30 days)');
  String get daysOfStockLabel => _t('أيام متبقية', 'Days left');
  String get suggestedOrderLabel => _t('اقتراح طلب', 'Suggested order');
  String get printBarcodeLabels =>
      _t('طباعة ملصقات الباركود', 'Print barcode labels');
}
