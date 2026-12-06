import 'dart:typed_data';

import '../../localization/app_localizations.dart';
import '../../models/business.dart';
import '../../models/contact.dart';
import '../../models/document.dart';
import '../../models/document_item.dart';
import '../../utils/format_utils.dart';
import '../pdf/pdf_document_builder.dart';
import 'esc_pos_encoder.dart';

/// S2-11: one line of a thermal receipt.
class ReceiptLine {
  const ReceiptLine.text(
    this.left, {
    this.align = EscPosAlign.left,
    this.bold = false,
  }) : right = null,
       separator = false;
  const ReceiptLine.pair(this.left, String this.right, {this.bold = false})
    : align = EscPosAlign.left,
      separator = false;
  const ReceiptLine.separator()
    : left = '',
      right = null,
      align = EscPosAlign.left,
      bold = false,
      separator = true;

  final String left;
  final String? right;
  final EscPosAlign align;
  final bool bold;
  final bool separator;

  Iterable<String> get texts => [left, ?right];
}

/// Receipt content built from a document, with the same fields as the
/// thermal PDF (`PdfDocumentBuilder._buildThermal`): business header, title,
/// number/date, party, item lines, totals, paid/remaining, footer.
class ThermalReceiptContent {
  const ThermalReceiptContent(this.lines);

  final List<ReceiptLine> lines;

  factory ThermalReceiptContent.fromDocument({
    required Document doc,
    required Business business,
    required List<DocumentItem> items,
    required AppLocalizations l10n,
    Contact? contact,
    String paymentMethodLabel = '',
  }) {
    String money(double v) => FormatUtils.formatMoney(v);
    final cur = doc.currencyCode;
    final customTitle = business.invoiceTitle?.trim() ?? '';
    final title = doc.type == DocumentTypes.invoice && customTitle.isNotEmpty
        ? customTitle
        : PdfDocumentBuilder.documentTypeLabel(doc.type, l10n);
    final party = contact?.name ?? doc.recipientName ?? '';
    final lines = <ReceiptLine>[
      ReceiptLine.text(business.name, align: EscPosAlign.center, bold: true),
      if (business.phone.trim().isNotEmpty)
        ReceiptLine.text(business.phone.trim(), align: EscPosAlign.center),
      if (business.address.trim().isNotEmpty)
        ReceiptLine.text(business.address.trim(), align: EscPosAlign.center),
      const ReceiptLine.separator(),
      ReceiptLine.text(title, align: EscPosAlign.center, bold: true),
      ReceiptLine.pair(l10n.documentNumber, doc.documentNumber),
      ReceiptLine.pair(l10n.date, FormatUtils.formatDate(doc.date)),
      if (party.trim().isNotEmpty)
        ReceiptLine.pair(l10n.customer, party.trim()),
      if (paymentMethodLabel.isNotEmpty)
        ReceiptLine.pair(l10n.paymentMethod, paymentMethodLabel),
      const ReceiptLine.separator(),
    ];
    for (final it in items) {
      lines
        ..add(ReceiptLine.text(it.description))
        ..add(
          ReceiptLine.pair(
            '${FormatUtils.formatQuantity(it.quantity, unit: it.saleUnit)} x ${money(it.price)}',
            money(it.total),
          ),
        );
    }
    if (items.isNotEmpty) lines.add(const ReceiptLine.separator());
    if (doc.discount > 0 || doc.taxAmount > 0) {
      lines.add(ReceiptLine.pair(l10n.subtotal, money(doc.subtotal)));
    }
    if (doc.discount > 0) {
      lines.add(ReceiptLine.pair(l10n.discount, money(doc.discount)));
    }
    if (doc.taxAmount > 0) {
      lines.add(ReceiptLine.pair(l10n.tax, money(doc.taxAmount)));
    }
    lines.add(
      ReceiptLine.pair(l10n.total, '${money(doc.total)} $cur', bold: true),
    );
    if (items.isNotEmpty) {
      lines
        ..add(ReceiptLine.pair(l10n.paid, money(doc.paid)))
        ..add(ReceiptLine.pair(l10n.remaining, money(doc.remaining)));
    }
    final footer = business.legalFooter?.trim() ?? '';
    if (footer.isNotEmpty) {
      lines
        ..add(const ReceiptLine.separator())
        ..add(ReceiptLine.text(footer, align: EscPosAlign.center));
    }
    return ThermalReceiptContent(lines);
  }

  /// True when the whole receipt prints in ASCII text mode.
  bool get isTextEncodable =>
      lines.every((l) => l.texts.every(EscPosEncoder.canEncodeText));

  /// ESC/POS text-mode bytes (ASCII only; check [isTextEncodable] first,
  /// other characters print as '?').
  Uint8List encodeText(ThermalPaperWidth paper) {
    final e = EscPosEncoder(paper).initialize();
    for (final l in lines) {
      if (l.separator) {
        e.align(EscPosAlign.left).line('-' * paper.columns);
        continue;
      }
      e.align(l.align).bold(l.bold);
      if (l.right != null) {
        e.line(EscPosEncoder.pairLine(l.left, l.right!, paper.columns));
      } else {
        e.line(l.left);
      }
      if (l.bold) e.bold(false);
    }
    return e.feed(3).cut().bytes();
  }
}

/// RGBA8888 pixels of one rasterized page.
typedef RgbaPage = ({int width, int height, Uint8List pixels});

/// Rasterizes the first page of [pdf] at [dpi].
typedef PdfPageRasterizer =
    Future<RgbaPage> Function(Uint8List pdf, double dpi);

class ThermalReceiptService {
  ThermalReceiptService._();

  /// Width of the thermal PDF page (`PrintSettings.pageFormatFor`), in mm.
  static const double pdfPageWidthMm = 80;

  /// DPI at which the 80 mm thermal PDF page is exactly [paper] dots wide.
  static double dpiFor(ThermalPaperWidth paper) =>
      paper.dots / (pdfPageWidthMm / 25.4);

  /// Raster ESC/POS bytes from a thermal PDF (Arabic-safe: the PDF builder
  /// shapes the text). [rasterize] is injected (the app passes
  /// `Printing.raster`, native; tests pass fixed pixels).
  static Future<Uint8List> encodePdfRaster(
    Uint8List pdf,
    ThermalPaperWidth paper, {
    required PdfPageRasterizer rasterize,
  }) async {
    final page = await rasterize(pdf, dpiFor(paper));
    final bmp = MonoBitmap.fromRgba(
      page.width,
      page.height,
      page.pixels,
    ).fitToWidth(paper.dots).trimBottom();
    return (EscPosEncoder(paper).initialize()
          ..align(EscPosAlign.left)
          ..raster(bmp))
        .feed(3)
        .cut()
        .bytes();
  }
}
