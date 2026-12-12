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
}
