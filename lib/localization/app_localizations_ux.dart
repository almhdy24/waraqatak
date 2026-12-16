// ignore_for_file: non_constant_identifier_names

part of 'app_localizations.dart';

/// UX-1 strings (kept out of the main file).
extension UxStrings on AppLocalizations {
  // Phase 0.2: system-generated journal memos and payment notes are stored
  // in English (some are matched by SQL, e.g. 'Settlement for %'), so they
  // are translated here at display time only. Unknown text is returned
  // unchanged (user-typed memos).
  String systemMemo(String raw) {
    if (langCode != 'ar') return raw;
    final s = raw.trim();
    if (s == 'Opening balances') return memoOpeningBalances;
    if (s == 'Document hard deleted') return _t('مستند محذوف', s);
    RegExpMatch? m;
    m = RegExp(r'^Year-end closing (\d{4}-\d{2}-\d{2})$').firstMatch(s);
    if (m != null) return memoYearEndClosing(m.group(1)!);
    m = RegExp(r'^Fixed asset #(\d+): (.*)$').firstMatch(s);
    if (m != null) return memoFixedAsset(m.group(1)!, m.group(2)!);
    m = RegExp(r'^Depreciation #(\d+) (.*) (\d{4}-\d{2})$').firstMatch(s);
    if (m != null) {
      return memoDepreciation(m.group(1)!, m.group(2)!, m.group(3)!);
    }
    m = RegExp(r'^Disposal of fixed asset #(\d+) (.*)$').firstMatch(s);
    if (m != null) return memoDisposal(m.group(1)!, m.group(2)!);
    m = RegExp(r'^Deposit applied to (.+)$').firstMatch(s);
    if (m != null) return memoDepositApplied(m.group(1)!);
    m = RegExp(r'^Deposit application cancelled (.+)$').firstMatch(s);
    if (m != null) return memoDepositApplicationCancelled(m.group(1)!);
    m = RegExp(r'^Reversal: cancelled (\w+) (.+)$').firstMatch(s);
    if (m != null) {
      return memoReversalCancelled(_memoDocType(m.group(1)!), m.group(2)!);
    }
    m = RegExp(r'^Reversal of entry (\S+) \(Cancelled (.+)\)$').firstMatch(s);
    if (m != null) {
      return memoReversalOfEntryCancelled(m.group(1)!, m.group(2)!);
    }
    m = RegExp(r'^Reversal of entry (\S+)$').firstMatch(s);
    if (m != null) return memoReversalOfEntry(m.group(1)!);
    return raw;
  }

  /// Notes of an employee payment voucher written before UX-1 hold the
  /// English kind key ('salary', 'advance 2026-11'); shown translated.
  String employeeVoucherNote(String raw) {
    final m = RegExp(
      r'^(salary|advance|commission)(?: (\d{4}-\d{2}(?:-\d{2})?))?$',
    ).firstMatch(raw.trim());
    if (m == null) return raw;
    final kind = employeePayKind(m.group(1)!);
    return m.group(2) == null ? kind : '$kind ${m.group(2)}';
  }

  /// Document notes as shown on screen/PDF (see [employeeVoucherNote]).
  String documentNotes(String type, String notes) =>
      type == 'expense_voucher' ? employeeVoucherNote(notes) : notes;

  String _memoDocType(String type) => switch (type) {
    'invoice' => invoice,
    'purchase' => purchase,
    'payment_receipt' => paymentReceipt,
    'expense_voucher' => expenseVoucher,
    'sales_return' => salesReturn,
    'purchase_return' => purchaseReturn,
    _ => type,
  };

  String get memoOpeningBalances =>
      _t('الأرصدة الافتتاحية', 'Opening balances');
  String memoYearEndClosing(String date) => _t(
    'إقفال السنة المالية ${AppLocalizations._iso(date)}',
    'Year-end closing $date',
  );
  String memoFixedAsset(String id, String name) => _t(
    'أصل ثابت رقم $id: ${AppLocalizations._iso(name)}',
    'Fixed asset #$id: $name',
  );
  String memoDepreciation(String id, String name, String period) => _t(
    'إهلاك أصل رقم $id ${AppLocalizations._iso(name)} عن ${AppLocalizations._iso(period)}',
    'Depreciation #$id $name $period',
  );
  String memoDisposal(String id, String name) => _t(
    'استبعاد أصل ثابت رقم $id ${AppLocalizations._iso(name)}',
    'Disposal of fixed asset #$id $name',
  );
  String memoDepositApplied(String number) => _t(
    'خصم عربون على ${AppLocalizations._iso(number)}',
    'Deposit applied to $number',
  );
  String memoDepositApplicationCancelled(String number) => _t(
    'إلغاء خصم عربون على ${AppLocalizations._iso(number)}',
    'Deposit application cancelled $number',
  );
  String memoReversalCancelled(String type, String number) => _t(
    'عكس بسبب إلغاء $type ${AppLocalizations._iso(number)}',
    'Reversal: cancelled $type $number',
  );
  String memoReversalOfEntryCancelled(String entry, String number) => _t(
    'عكس القيد ${AppLocalizations._iso(entry)} (إلغاء ${AppLocalizations._iso(number)})',
    'Reversal of entry $entry (Cancelled $number)',
  );
  String memoReversalOfEntry(String entry) => _t(
    'عكس القيد ${AppLocalizations._iso(entry)}',
    'Reversal of entry $entry',
  );

  // Phase 1: home
  /// «منتج واحد يتم متابعة مخزونه»، «منتجان»، «5 منتجات»، «12 منتجاً».
  /// [n] is shown with Western digits and no grouping (counts stay small).
  String trackedProductsCount(int n) => _plural(
    n,
    zero: _t('لا توجد منتجات تتم متابعة مخزونها', 'No tracked products'),
    one: _t('منتج واحد يتم متابعة مخزونه', '1 tracked product'),
    two: _t('منتجان تتم متابعة مخزونهما', '2 tracked products'),
    few: _t('$n منتجات تتم متابعة مخزونها', '$n tracked products'),
    many: _t('$n منتجاً تتم متابعة مخزونها', '$n tracked products'),
    // 100+ in the label form (the glossary guard rejects «100 منتج»).
    other: _t('منتجات تتم متابعة مخزونها: $n', '$n tracked products'),
  );
  String outOfStockCount(int n) => _t('نفد المخزون: $n', 'Out of stock: $n');
  String lowStockCount(int n) => _t('المخزون منخفض: $n', 'Low stock: $n');
  String get viewAll => _t('عرض الكل', 'View all');
  String businessAlertsBadge(int n) =>
      _t('تنبيهات العمل: $n', 'Business alerts: $n');

  // Batch 1 X-04: contact picker
  String addContactNamed(String name) =>
      _t('إضافة «${AppLocalizations._iso(name)}»', 'Add "$name"');
  String get newCustomerTitle => _t('عميل جديد', 'New customer');
  String get newSupplierTitle => _t('مورد جديد', 'New supplier');
  String get contactNameLabel => _t('الاسم', 'Name');
  String get contactNameRequired => _t('اكتب الاسم', 'Enter the name');

  // Batch 1 C-02
  String get receivePaymentAction => _t('استلام دفعة', 'Receive payment');
  String get paySupplierAction => _t('دفع للمورد', 'Pay supplier');

  // Batch 1 D-06
  String get halfOfRemaining => _t('نصف المتبقي', 'Half of remaining');

  // Batch 1 S-01
  String get shiftShort => _t('عجز', 'short');
  String get shiftOver => _t('زيادة', 'over');

  // Batch 1 PR-02
  String addProductNamed(String name) => _t(
    'إضافة «${AppLocalizations._iso(name)}» كمنتج',
    'Add "$name" as a product',
  );

  // Batch 1 PR-01
  String get moreDetails => _t('تفاصيل إضافية', 'More details');
  String get saveAndAddAnother => _t('حفظ وإضافة آخر', 'Save & add another');
  String savedNamed(String name) =>
      _t('تم حفظ «${AppLocalizations._iso(name)}»', 'Saved "$name"');

  // Batch 2 D-02
  String get selectDocumentToView =>
      _t('اختر مستنداً لعرض تفاصيله', 'Select a document to see it here');
  String get selectContactToView =>
      _t('اختر جهة اتصال لعرض تفاصيلها', 'Select a contact to see it here');
  String get selectProductToView =>
      _t('اختر منتجاً لعرض تفاصيله', 'Select a product to see it here');

  // Batch 2 AC-04
  String get statementLineDeleted =>
      _t('تم حذف سطر الكشف', 'Statement line deleted');

  // Batch 3 X-06
  String get accountingEffect => _t('الأثر المحاسبي', 'Accounting effect');
  String get listSeparator => _t('، ', ', ');

  // Batch 3 X-07: plain wording (textbook term still in PDFs/exports)
  String get incomeStatementPlain =>
      _t('أرباحك وخسائرك', 'Your profit and loss');
  String get balanceSheetPlain =>
      _t('ما تملكه وما عليك', 'What you own and owe');
  String get trialBalancePlain => _t('مراجعة الأرصدة', 'Balances check');
  String get showAccountingTerms =>
      _t('عرض المصطلحات المحاسبية', 'Show accounting terms');
  String get usePlainWording => _t('استخدام كلمات بسيطة', 'Use plain wording');

  // Batch 3 P-04
  String get posOpenShiftFirst => _t(
    'يجب فتح وردية قبل البيع في هذا المتجر.',
    'This shop requires an open shift before selling.',
  );

  // Polish X-13
  String doneForDocument(String number) =>
      _t('تمت العملية: ${AppLocalizations._iso(number)}', 'Done: $number');

  // Polish D-01
  String get newDocumentAction => _t('مستند جديد', 'New document');

  // Batch 3 AC-03
  String journalDifference(String amount) =>
      _t('الفرق: ${AppLocalizations._iso(amount)}', 'Difference: $amount');
  String get fillDifference => _t('إكمال الفرق', 'Fill difference');

  // Batch 3 U-01
  String get overrideRoleDefault => _t('حسب الدور', 'Role default');
  String get overrideAllow => _t('سماح', 'Allow');
  String get overrideDeny => _t('منع', 'Deny');

  // Batch 3 U-02: role summary
  String get roleCanSell =>
      _t('يبيع ويُصدر الفواتير', 'Sells and issues invoices');
  String get roleCannotSell => _t('لا يبيع', 'Cannot sell');
  String get roleHandlesCash =>
      _t('يستلم ويدفع المبالغ', 'Receives and pays money');
  String get roleNoCash => _t('لا يستلم ولا يدفع مبالغ', 'No cash handling');
  String get roleSeesReports =>
      _t('يرى التقارير المالية', 'Sees financial reports');
  String get roleNoReports =>
      _t('لا يرى التقارير المالية', 'No financial reports');

  // Polish R-02
  String get increaseQuantity => _t('زيادة الكمية', 'Increase quantity');
  String get decreaseQuantity => _t('إنقاص الكمية', 'Decrease quantity');

  String get tourTitle => _t('جولة سريعة دون إنترنت', 'Quick offline tour');
  String get tourCatalog => _t(
    'من «المنتجات»، أضف منتجاً وحدّد سعر البيع.',
    'In Products, add a product and set its selling price.',
  );
  String get tourCash => _t(
    'للبيع نقداً، افتح «بيع سريع» واختر المنتج وراجع المبلغ قبل إتمام البيع.',
    'For cash sales, open Quick Sale, choose a product and check the amount before completing the sale.',
  );
  String get tourCredit => _t(
    'للبيع الآجل، اختر «آجل بالكامل» وحدّد العميل. افتح اسمه في «العملاء» عند استلام دفعة.',
    'For a credit sale, choose Full Credit and select the customer. Open their name in Customers to receive a payment.',
  );
  String get tourBackup => _t(
    'من الإعدادات، احفظ نسخة احتياطية واحتفظ بها خارج الهاتف.',
    'In Settings, save a backup and keep a copy off your phone.',
  );

  String get supplierStartHint => _t(
    'أضف المورد لتتابع ما دفعته له وما تبقّى عليك.',
    'Add a supplier to track what you paid and what you still owe.',
  );

  String get loadingBusiness =>
      _t('جارٍ فتح بيانات النشاط…', 'Opening business details…');
  String get businessLoadError => _t(
    'تعذّر فتح بيانات النشاط. أعد المحاولة قبل إدخال البيانات.',
    'Could not load business details. Retry before entering any data.',
  );
  String get businessSaveError => _t(
    'تعذّر حفظ بيانات النشاط. راجع البيانات وحاول مرة أخرى.',
    'Could not save business details. Check your entries and try again.',
  );

  String get statementLoadError => _t(
    'تعذّر فتح كشف الحساب. أعد المحاولة.',
    'Could not open the statement. Try again.',
  );
  String get statementPdfError => _t(
    'تعذّر تجهيز كشف الحساب. راجع الفترة وحاول مرة أخرى.',
    'Could not prepare the statement. Check the period and try again.',
  );

  String removeContactPrompt(String name) => _t(
    'هل تريد حذف «${AppLocalizations._iso(name)}»؟ سيُحذف الاسم وبيانات الاتصال من القائمة.',
    'Delete “$name”? This removes the name and contact details from the list.',
  );

  String get linkOpenFailed => _t(
    'تعذّر فتح الرابط. تحقّق من التطبيق المناسب والاتصال بالإنترنت ثم حاول مرة أخرى.',
    'Could not open the link. Check the app and your connection, then try again.',
  );
}
