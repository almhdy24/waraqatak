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
    'عند التفعيل يُتحقق من توفر المخزون في مخزن المستند وتُسمح التحويلات',
    'When on, sales check stock in the document warehouse and transfers are allowed',
  );
  String get defaultWarehouseName => _t('المخزن الرئيسي', 'Main warehouse');
  String get addWarehouse => _t('إضافة مخزن', 'Add warehouse');
  String get warehouseName => _t('اسم المخزن', 'Warehouse name');
  String get selectProduct => _t('اختر صنفاً', 'Select a product');
  String get stockTransfer => _t('تحويل مخزني', 'Stock transfer');
  String get fromWarehouse => _t('من مخزن', 'From warehouse');
  String get toWarehouse => _t('إلى مخزن', 'To warehouse');
  String get warehouseInactive => _t('موقوف', 'Inactive');
  String get deactivateWarehouse => _t('إيقاف', 'Deactivate');
  String get activateWarehouse => _t('تفعيل', 'Activate');
  String get stockByWarehouse => _t('المخزون حسب المخزن', 'Stock by warehouse');
  String warehouseLabel(String name, bool isDefault) =>
      isDefault && name == 'Main' ? defaultWarehouseName : name;
  String warehouseErrorMessage(String code) => switch (code) {
    'disabled' => _t(
      'المخازن المتعددة غير مفعلة',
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
    'not_stocked' => _t('الصنف لا يُتابع مخزونه', 'This item is not stocked'),
    'default_locked' => _t(
      'لا يمكن إيقاف المخزن الرئيسي',
      'The main warehouse cannot be deactivated',
    ),
    'has_stock' => _t(
      'المخزن به رصيد؛ حوّله أولاً',
      'The warehouse holds stock; transfer it first',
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
    'المتبقي محسوب بافتراض صرف الأقرب انتهاءً أولاً',
    'Remaining assumes the earliest expiry leaves first',
  );
  String get expiringWithinDays =>
      _t('ينتهي خلال (يوم)', 'Expiring within (days)');
  String get noExpiringBatches =>
      _t('لا توجد تشغيلات قريبة الانتهاء', 'No batches expiring soon');
  String get voidBatch => _t('إلغاء التشغيلة', 'Void batch');
  String batchErrorMessage(String code) => switch (code) {
    'invalid_batch' => _t('رقم تشغيلة غير صالح', 'Invalid batch number'),
    'invalid_quantity' => _t('كمية غير صالحة', 'Invalid quantity'),
    'not_stocked' => _t('الصنف لا يُتابع مخزونه', 'This item is not stocked'),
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
      'الملف أكبر من 10 ميجابايت',
      'The file is larger than 10 MB',
    ),
    'empty' => _t('الملف فارغ', 'The file is empty'),
    'not_found' => _t('غير موجود', 'Not found'),
    _ => _t('تعذر تنفيذ العملية', 'The operation failed'),
  };
}
