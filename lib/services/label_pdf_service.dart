import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/product.dart';
import '../utils/format_utils.dart';

/// S4-13: barcode labels (one page per label, 50 x 30 mm, Code 128 of the
/// product barcode, else its code, else `P<id>`; name and sale price).
/// [font] is the app's Arabic font (PdfFontData) for names; tests pass none.
class LabelPdfService {
  LabelPdfService._();

  static String barcodeValue(Product p) {
    final b = (p.barcode ?? '').trim();
    if (b.isNotEmpty) return b;
    final c = (p.code ?? '').trim();
    if (c.isNotEmpty) return c;
    return 'P${p.id ?? 0}';
  }

  static Future<Uint8List> build(
    List<Product> products, {
    int copies = 1,
    pw.Font? font,
  }) async {
    final doc = pw.Document();
    const format = PdfPageFormat(
      50 * PdfPageFormat.mm,
      30 * PdfPageFormat.mm,
      marginAll: 2 * PdfPageFormat.mm,
    );
    final style = pw.TextStyle(font: font, fontSize: 7);
    for (final p in products) {
      for (var i = 0; i < copies.clamp(1, 100); i++) {
        doc.addPage(
          pw.Page(
            pageFormat: format,
            textDirection: pw.TextDirection.rtl,
            build: (_) => pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Text(p.name, style: style, maxLines: 1),
                pw.Expanded(
                  child: pw.BarcodeWidget(
                    barcode: pw.Barcode.code128(),
                    data: barcodeValue(p),
                    textStyle: const pw.TextStyle(fontSize: 6),
                  ),
                ),
                pw.Text(FormatUtils.formatMoney(p.salePrice), style: style),
              ],
            ),
          ),
        );
      }
    }
    return doc.save();
  }
}
