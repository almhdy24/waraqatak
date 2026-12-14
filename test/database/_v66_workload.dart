import 'package:warqatek/database/database_helper.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/models/document_item.dart';
import 'package:warqatek/models/document_status.dart';
import 'package:warqatek/models/product.dart';

Future<int> issueInvoice() async {
  final h = DatabaseHelper.instance;
  await h.insertBusiness(
    const Business(
      name: 'Test',
      ownerName: 'Owner',
      phone: '010',
      address: 'Test',
      currencyCode: 'SDG',
      taxRate: 0,
      taxesEnabled: false,
      pricesIncludeTax: false,
    ),
  );
  final id = await h.insertProduct(
    Product(
      name: 'صنف',
      barcode: 'TEST',
      salePrice: 100,
      purchasePrice: 60,
      averageCost: 60,
      costStatus: Product.costStatusKnown,
      stockQuantity: 10,
    ),
  );
  await h.insertDocumentWithItems(
    Document(
      type: 'invoice',
      documentNumber: 'INV-1',
      date: DateTime(2026, 3, 1),
      subtotal: 100,
      discount: 0,
      taxRate: 0,
      taxAmount: 0,
      total: 100,
      paid: 0,
      remaining: 100,
      status: DocumentStatus.issued,
      currencyCode: 'SDG',
    ),
    [
      DocumentItem(
        documentId: 0,
        productId: id,
        description: 'بند',
        quantity: 1,
        price: 100,
        total: 100,
      ),
    ],
  );
  return id;
}
