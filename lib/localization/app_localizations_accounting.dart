// ignore_for_file: non_constant_identifier_names

part of 'app_localizations.dart';

/// S4-02 (F-22): Stage 3 accounting strings, split out of the main file
/// (same library, so `_t` stays private).
extension AccountingStrings on AppLocalizations {
  // S3-R2: owner equity / opening balance document errors
  String equityDocumentErrorMessage(String code) => switch (code) {
    'invalid_equity_voucher' => _t(
      'سند المالك يجب أن يكون بدون عميل أو مورد أو بند مصروف، وبالعملة الأساسية',
      'Owner vouchers must have no customer, supplier or expense category, and be in the base currency',
    ),
    'invalid_opening' => _t('رصيد افتتاحي غير صالح', 'Invalid opening balance'),
    'not_editable' => _t(
      'لا يمكن تعديل هذا المستند؛ ألغِه وسجّله من جديد',
      'This document cannot be edited; cancel it and record it again',
    ),
    'opening_exists' => _t(
      'يوجد رصيد افتتاحي مُرحّل لهذا الطرف؛ ألغِه أولاً',
      'This party already has an opening balance; cancel it first',
    ),
    _ => _t(
      'تعذّر حفظ المستند. حاول مرة أخرى.',
      'Could not save the document. Try again.',
    ),
  };
  // S3-15: accounting tools hub
  String get accountingToolsTitle => _t('أدوات المحاسبة', 'Accounting tools');
  String get accountingToolsDesc => _t(
    'الحسابات والأرصدة الافتتاحية والقيود والمطابقة والأصول وإقفال الفترات والتقارير',
    'Accounts, opening balances, entries, reconciliation, assets, period end and reports',
  );
  String get toolsGroupSetup => _t('الإعداد', 'Setup');
  String get toolsGroupDaily => _t('العمل اليومي', 'Daily work');
  String get toolsGroupPeriodEnd => _t('نهاية الفترة', 'Period end');
  String get toolsGroupReports => _t('التقارير والتصدير', 'Reports & export');
  // S3-14: accountant export pack
  String get accountantExportTitle =>
      _t('حزمة المحاسب', 'Accountant export pack');
  String get accountantExportIntro => _t(
    'ملفات CSV للفترة: دليل الحسابات، القيود، ميزان المراجعة، قائمة الدخل، الميزانية، أرصدة العملاء والموردين، إقرار الضريبة.',
    'CSV files for the period: chart of accounts, journal, trial balance, income statement, balance sheet, customer and supplier balances, VAT return.',
  );
  String get accountantExportShare => _t('مشاركة الملفات', 'Share files');
  String get exportCodeHeader => _t('الرمز', 'Code');
  String get exportReferenceHeader => _t('المرجع', 'Reference');
  // S3-13: budgets
  String get budgetsTitle => _t('الموازنات', 'Budgets');
  String get budgetLabel => _t('الموازنة', 'Budget');
  String get actualLabel => _t('الفعلي', 'Actual');
  String get varianceLabel => _t('الفرق', 'Variance');
  String get budgetAnnual => _t('المبلغ السنوي', 'Annual amount');
  String get budgetSetAnnual => _t('موازنة حساب', 'Set account budget');
  String get budgetProfit =>
      _t('صافي الربح (موازنة / فعلي)', 'Net profit (budget / actual)');
  String budgetThroughMonth(String m) => _t('حتى الشهر $m', 'Through month $m');
  String budgetErrorMessage(String code) => switch (code) {
    'invalid_year' => _t('سنة غير صالحة', 'Invalid year'),
    'invalid_amount' => _t('مبلغ غير صالح', 'Invalid amount'),
    'invalid_account' => _t(
      'اختر حساب إيرادات أو مصروفات',
      'Choose a revenue or expense account',
    ),
    'invalid_month' => _t('شهر غير صالح', 'Invalid month'),
    _ => _t('تعذر حفظ الموازنة', 'Could not save the budget'),
  };
  String get perm_budgets_manage_name =>
      _t('إدارة الموازنات', 'Manage Budgets');
  String get perm_budgets_manage_desc => _t(
    'إدخال وتعديل موازنات الإيرادات والمصروفات',
    'Enter and change revenue and expense budgets',
  );
  // S3-12: fixed assets & depreciation
  String get fixedAssetsTitle => _t('الأصول الثابتة', 'Fixed assets');
  String get fixedAssetsIntro => _t(
    'سجّل الأصول (أجهزة، أثاث، سيارات…) بتكلفتها وعمرها الإنتاجي. يُرحَّل الإهلاك شهرياً بالقسط الثابت (مصروف الإهلاك 6300 مقابل مجمع الإهلاك 1590)، وعند البيع أو الاستبعاد يُحسب الربح أو الخسارة.',
    'Register assets (equipment, furniture, vehicles...) with their cost and useful life. Depreciation is posted monthly on a straight-line basis (depreciation expense 6300 against accumulated depreciation 1590); selling or scrapping computes the gain or loss.',
  );
  String get newFixedAsset => _t('أصل جديد', 'New asset');
  String get assetName => _t('اسم الأصل', 'Asset name');
  String get acquisitionDate => _t('تاريخ الشراء', 'Acquisition date');
  String get assetCost => _t('التكلفة', 'Cost');
  String get salvageValue => _t('القيمة التخريدية', 'Salvage value');
  String get usefulLifeMonths =>
      _t('العمر الإنتاجي (بالأشهر)', 'Useful life (months)');
  String get fundingAccount => _t('دُفع من حساب', 'Paid from account');
  String get accumulatedDepreciation =>
      _t('مجمع الإهلاك', 'Accumulated depreciation');
  String get bookValue => _t('القيمة الدفترية', 'Book value');
  String get runDepreciation => _t('ترحيل الإهلاك', 'Post depreciation');
  String get depreciateThrough =>
      _t('ترحيل الإهلاك حتى تاريخ', 'Post depreciation through');
  String depreciationPosted(int count, String total) => _t(
    'قيود الإهلاك المرحَّلة: $count، بإجمالي $total',
    'Depreciation entries posted: $count, totalling $total',
  );
  String get disposeAsset => _t('بيع / استبعاد', 'Sell / dispose');
  String get disposalDate => _t('تاريخ البيع أو الاستبعاد', 'Disposal date');
  String get disposalProceeds => _t('مبلغ البيع', 'Sale proceeds');
  String get proceedsAccount => _t('استُلم في حساب', 'Received into account');
  String get disposeAssetConfirm => _t(
    'سيُرحَّل الإهلاك المستحق حتى تاريخ الاستبعاد ثم قيد الاستبعاد بالربح أو الخسارة. لا يمكن التراجع.',
    'Due depreciation up to the disposal date will be posted, then the disposal entry with the gain or loss. This cannot be undone.',
  );
  String get voidAsset => _t('إلغاء التسجيل', 'Void registration');
  String get voidAssetConfirm => _t(
    'سيُعكس قيد شراء الأصل بتاريخه الأصلي. متاح فقط قبل ترحيل أي إهلاك.',
    'The purchase entry will be reversed at its original date. Only possible before any depreciation is posted.',
  );
  String get noFixedAssets =>
      _t('لا توجد أصول ثابتة مسجلة', 'No fixed assets registered');
  String assetMonthsProgress(int done, int life) =>
      _t('أشهر الإهلاك: $done من $life', 'Depreciated: $done of $life months');
  String assetStatusLabel(String status) => switch (status) {
    'active' => _t('قيد الاستخدام', 'In use'),
    'disposed' => _t('مُستبعد', 'Disposed'),
    'voided' => _t('ملغى', 'Voided'),
    _ => status,
  };
  String fixedAssetErrorMessage(String code) => switch (code) {
    'name_required' => _t('أدخل اسم الأصل', 'Enter the asset name'),
    'invalid_amount' => _t(
      'مبلغ غير صالح (يجب أن تكون التكلفة أكبر من القيمة التخريدية)',
      'Invalid amount (cost must exceed the salvage value)',
    ),
    'invalid_life' => _t('عمر إنتاجي غير صالح', 'Invalid useful life'),
    'invalid_account' => _t('حساب غير صالح', 'Invalid account'),
    'not_found' => _t('الأصل غير موجود', 'Asset not found'),
    'not_active' => _t(
      'الأصل مُستبعد أو ملغى',
      'The asset is disposed or voided',
    ),
    'has_depreciation' => _t(
      'تم ترحيل إهلاك لهذا الأصل؛ استخدم البيع / الاستبعاد',
      'Depreciation was posted for this asset; use sell / dispose',
    ),
    'date_before_depreciation' => _t(
      'تاريخ الاستبعاد يسبق آخر إهلاك مُرحّل',
      'The disposal date is before the last posted depreciation',
    ),
    'date_before_acquisition' => _t(
      'التاريخ يسبق تاريخ الشراء',
      'The date is before the acquisition date',
    ),
    _ => _t('تعذرت عملية الأصل الثابت', 'Fixed-asset operation failed'),
  };
  String get perm_assets_manage_name => _t('الأصول الثابتة', 'Fixed Assets');
  String get perm_assets_manage_desc => _t(
    'تسجيل الأصول الثابتة وترحيل الإهلاك والبيع أو الاستبعاد',
    'Register fixed assets, post depreciation, sell or dispose',
  );

  // S3-11: statement of cash flows
  String get cashFlowTitle =>
      _t('قائمة التدفقات النقدية', 'Statement of cash flows');
  String get cashFlowSubtitle => _t(
    'المقبوضات والمدفوعات النقدية والبنكية حسب النشاط مع التحقق من الرصيد',
    'Cash and bank receipts and payments by activity, with balance check',
  );
  String get cfOpeningCash => _t('النقدية أول الفترة', 'Opening cash');
  String get cfClosingCash => _t('النقدية آخر الفترة', 'Closing cash');
  String get cfCustomers => _t('مقبوضات من العملاء', 'Received from customers');
  String get cfSuppliers => _t('مدفوعات للموردين', 'Paid to suppliers');
  String get cfExpenses => _t('مصروفات مدفوعة', 'Expenses paid');
  String get cfTaxes => _t('ضرائب', 'Taxes');
  String get cfOtherOperating => _t('تشغيلية أخرى', 'Other operating');
  String get cfOperatingTotal => _t(
    'صافي التدفق من الأنشطة التشغيلية',
    'Net cash from operating activities',
  );
  String get cfInvesting => _t('الأنشطة الاستثمارية', 'Investing activities');
  String get cfFinancing => _t(
    'التمويل (مساهمات ومسحوبات المالك والقروض)',
    'Financing (owner contributions, drawings, loans)',
  );
  String get cfOpeningBalances =>
      _t('أرصدة افتتاحية مدخلة', 'Opening balances entered');
  String get cfFinancingTotal => _t(
    'صافي التدفق من الأنشطة التمويلية',
    'Net cash from financing activities',
  );
  String get cfNetChange => _t('صافي التغير في النقدية', 'Net change in cash');
  String get cfNetProfit => _t('صافي ربح الفترة', 'Net profit of the period');
  String get cfOperatingAdjustments => _t(
    'تسويات غير نقدية ورأس المال العامل',
    'Non-cash items and working capital',
  );
  String get cfNotReconciled => _t(
    'تحذير: الرصيد الافتتاحي + صافي التغير لا يساوي الرصيد الختامي',
    'Warning: opening + net change does not equal closing',
  );
  // S3-10: VAT return
  String get vatReturnTitle => _t('إقرار ضريبة القيمة المضافة', 'VAT return');
  String get vatReturnSubtitle => _t(
    'ضريبة المخرجات والمدخلات والتسويات والصافي المستحق من الدفاتر',
    'Output and input tax, adjustments and net payable from the books',
  );
  String get vatOutputTax =>
      _t('ضريبة المخرجات (المبيعات)', 'Output tax (sales)');
  String get vatInputTax =>
      _t('ضريبة المدخلات (المشتريات)', 'Input tax (purchases)');
  String get vatSalesReturnsTax =>
      _t('ضريبة مردودات المبيعات', 'Tax on sales returns');
  String get vatPurchaseReturnsTax =>
      _t('ضريبة مردودات المشتريات', 'Tax on purchase returns');
  String get vatOtherAdjustments =>
      _t('تسويات أخرى (قيود)', 'Other adjustments (entries)');
  String get vatNetPayable => _t('صافي الضريبة المستحقة', 'Net VAT payable');
  String get vatBookNetChange =>
      _t('حركة الدفاتر (2120 - 1150)', 'Book movement (2120 - 1150)');
  String get vatReturnsNotNetted => _t(
    'المردودات معروضة ولا تُخصم من الصافي (إعداد إظهار المردودات في التقارير متوقف).',
    'Returns are shown but not netted (returns-in-reports setting is off).',
  );
  // S3-09: year-end closing
  String get entryYearEndClosing => _t('قيد إقفال السنة', 'Year-end closing');
  String get yearEndClosingTitle =>
      _t('إقفال السنة المالية', 'Year-end closing');
  String get yearEndIntro => _t(
    'يُقفل حسابات الإيرادات والمصروفات في الأرباح المحتجزة (3400) بقيد في نهاية السنة. قائمة الدخل للسنة المقفلة تبقى كما هي. التصحيح بعكس آخر إقفال فقط.',
    'Closes revenue and expense accounts into retained earnings (3400) with an entry dated at the year end. The income statement of the closed year is unchanged. Correct only by reversing the latest closing.',
  );
  String get fiscalYearEnd => _t('نهاية السنة المالية', 'Fiscal year end');
  String get yearEndPreview => _t('معاينة (بدون ترحيل)', 'Preview (dry run)');
  String get yearEndLockBooks => _t(
    'يُغلق الإقفال الفترة حتى نهاية السنة (لا ترحيل بعده في السنة المقفلة)',
    'Closing locks the books through the year end (no later postings into the closed year)',
  );
  String get yearEndClose => _t('إقفال السنة', 'Close the year');
  String get yearEndCloseConfirm => _t(
    'ترحيل قيد الإقفال؟ لا يمكن تعديله، فقط عكسه قبل أي إقفال لاحق.',
    'Post the closing entry? It cannot be edited, only reversed before a later closing.',
  );
  String get yearEndNetProfit => _t('صافي الربح المُقفل', 'Net profit closed');
  String get yearEndClosings => _t('عمليات الإقفال', 'Closings');
  String yearEndErrorMessage(String code) => switch (code) {
    'nothing_to_close' => _t(
      'لا توجد أرصدة إيرادات أو مصروفات لإقفالها',
      'No revenue or expense balances to close',
    ),
    'not_after_last_closing' => _t(
      'تاريخ الإقفال يجب أن يكون بعد آخر إقفال',
      'The closing date must be after the latest closing',
    ),
    'not_latest' => _t(
      'يمكن عكس آخر إقفال فقط',
      'Only the latest closing can be reversed',
    ),
    'already_reversed' => _t('الإقفال معكوس مسبقاً', 'Already reversed'),
    _ => _t('تعذر إقفال السنة', 'Could not close the year'),
  };
  String get perm_accounting_year_end_name =>
      _t('إقفال السنة المالية', 'Year-end Closing');
  String get perm_accounting_year_end_desc => _t(
    'إقفال الإيرادات والمصروفات في الأرباح المحتجزة وعكس آخر إقفال',
    'Close revenue and expenses into retained earnings and reverse the latest closing',
  );
  String get manualJournal => _t('القيود اليدوية', 'Manual Journal');
  String get newManualEntry => _t('قيد يدوي جديد', 'New manual entry');
  String get memoRequired => _t('البيان (إلزامي)', 'Memo (required)');
  String get addLine => _t('إضافة سطر', 'Add line');
  String get reverseEntry => _t('عكس القيد', 'Reverse entry');
  String get reversedLabel => _t('معكوس', 'Reversed');
  String get reversalOf => _t('عكس للقيد', 'Reversal of');
  String get reverseEntryConfirm => _t(
    'سيُرحّل قيد عكسي بتاريخ القيد الأصلي. لا يمكن التراجع.',
    'A reversing entry dated at the original date will be posted. This cannot be undone.',
  );
  String get noManualEntries => _t('لا توجد قيود يدوية', 'No manual entries');
  // S3-08: opening balances wizard
  String get openingBalancesTitle =>
      _t('الأرصدة الافتتاحية', 'Opening balances');
  String get openingBalancesIntro => _t(
    'أدخل ما لك على العملاء وما عليك للموردين ورصيد النقدية والبنوك في تاريخ البداية. تُرحّل مقابل حقوق الملكية الافتتاحية (3100) مرة واحدة لكل طرف أو حساب؛ للتصحيح ألغِ المستند أو اعكس القيد.',
    'Enter what customers owe you, what you owe suppliers and your cash/bank balances on the start date. They are posted against opening equity (3100) once per party or account; to correct, cancel the document or reverse the entry.',
  );
  String get openingDate => _t('تاريخ الأرصدة الافتتاحية', 'Opening date');
  String get openingReceivables =>
      _t('أرصدة العملاء (المستحق لك)', 'Customer balances (owed to you)');
  String get openingPayables =>
      _t('أرصدة الموردين (المستحق عليك)', 'Supplier balances (you owe)');
  String get openingMoney =>
      _t('النقدية والبنوك والمحافظ', 'Cash, bank and wallets');
  String get openingInventory => _t('المخزون الافتتاحي', 'Opening inventory');
  String openingInventoryPointer(int count, String value) => _t(
    'المخزون الافتتاحي يُسجَّل من شاشة المنتج (الكمية الافتتاحية). عدد الحركات: $count، بقيمة $value.',
    'Opening inventory is entered per product (opening stock). Movements: $count, worth $value.',
  );
  String get openingAlreadyPosted => _t('مُرحّل مسبقاً', 'Already posted');
  String get openingPostConfirm => _t(
    'ترحيل الأرصدة الافتتاحية؟ لا يمكن تعديلها بعد الترحيل، فقط إلغاؤها أو عكسها.',
    'Post the opening balances? They cannot be edited afterwards, only cancelled or reversed.',
  );
  String get openingEquityTotal =>
      _t('الأثر على حقوق الملكية الافتتاحية', 'Effect on opening equity');
  String get postAction => _t('ترحيل', 'Post');
  String openingBalanceErrorMessage(String code) => switch (code) {
    'nothing_to_post' => _t('لا توجد أرصدة لترحيلها', 'No balances to post'),
    'invalid_amount' => _t('مبلغ غير صالح', 'Invalid amount'),
    'already_has_opening' => _t(
      'يوجد رصيد افتتاحي مُرحّل لهذا الطرف أو الحساب؛ ألغِه أو اعكسه أولاً',
      'This party or account already has an opening balance; cancel or reverse it first',
    ),
    'invalid_account' => _t('حساب غير صالح', 'Invalid account'),
    'invalid_contact' => _t('جهة اتصال غير صالحة', 'Invalid contact'),
    _ => _t('تعذر ترحيل الأرصدة الافتتاحية', 'Could not post opening balances'),
  };
  String get perm_accounts_opening_balances_name =>
      _t('الأرصدة الافتتاحية', 'Opening Balances');
  String get perm_accounts_opening_balances_desc => _t(
    'ترحيل الأرصدة الافتتاحية للعملاء والموردين والنقدية والبنوك',
    'Post opening balances of customers, suppliers, cash and bank',
  );
}
