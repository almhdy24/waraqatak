import 'dart:typed_data';

import 'package:printing/printing.dart';

import '../../localization/app_localizations.dart';
import '../../models/business.dart';
import '../../models/contact.dart';
import '../../models/document.dart';
import '../../models/document_item.dart';
import '../../utils/format_utils.dart';
import '../../utils/print_settings.dart';
import '../pdf_service.dart';
import 'esc_pos_encoder.dart';
import 'printer_transport.dart';
import 'thermal_receipt.dart';

/// S2-11: builds the ESC/POS stream for a document and hands it to a
/// [PrinterTransport]. ASCII-only receipts use text mode; anything else
/// (Arabic) is the existing 80 mm thermal PDF rasterized by the `printing`
/// plugin (native, not unit-testable here) and encoded as `GS v 0`.
class ThermalReceiptExport {
  ThermalReceiptExport._();

  static Future<RgbaPage> printingRasterizer(Uint8List pdf, double dpi) async {
    final page = await Printing.raster(pdf, pages: const [0], dpi: dpi).first;
    return (width: page.width, height: page.height, pixels: page.pixels);
  }

  static Future<Uint8List> buildBytes({
    required Document doc,
    required Business business,
    required List<DocumentItem> items,
    required AppLocalizations l10n,
    required ThermalPaperWidth paper,
    Contact? contact,
    Document? relatedDocument,
    String paymentMethodLabel = '',
    PdfPageRasterizer rasterize = printingRasterizer,
  }) async {
    final content = ThermalReceiptContent.fromDocument(
      doc: doc,
      business: business,
      items: items,
      l10n: l10n,
      contact: contact,
      paymentMethodLabel: paymentMethodLabel,
    );
    if (content.isTextEncodable) return content.encodeText(paper);
    final pdf = await PdfService.generateDocumentPdf(
      doc: doc,
      business: business,
      contact: contact,
      items: items,
      l10n: l10n,
      relatedDocument: relatedDocument,
      paperSize: PaperSize.thermal80mm,
    );
    return ThermalReceiptService.encodePdfRaster(
      pdf,
      paper,
      rasterize: rasterize,
    );
  }

  static Future<void> export({
    required Document doc,
    required Business business,
    required List<DocumentItem> items,
    required AppLocalizations l10n,
    required ThermalPaperWidth paper,
    Contact? contact,
    Document? relatedDocument,
    PrinterTransport transport = const ShareFilePrinterTransport(),
  }) async {
    final bytes = await buildBytes(
      doc: doc,
      business: business,
      items: items,
      l10n: l10n,
      paper: paper,
      contact: contact,
      relatedDocument: relatedDocument,
    );
    await transport.send(
      bytes,
      jobName:
          '${FormatUtils.safeFileName(doc.documentNumber)}_escpos_${paper.name}',
    );
  }
}
