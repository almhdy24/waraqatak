// S2-11: pure-Dart ESC/POS encoder (58/80 mm), receipt content from a
// document, raster path for Arabic (thermal PDF rasterized; rasterizer
// injected), transport abstraction. Byte-exact assertions.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/models/document_item.dart';
import 'package:warqatek/services/thermal/esc_pos_encoder.dart';
import 'package:warqatek/services/thermal/printer_transport.dart';
import 'package:warqatek/services/thermal/thermal_receipt.dart';
import 'package:warqatek/services/thermal/thermal_receipt_export.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Uint8List rgba(int w, int h, bool Function(int x, int y) black) {
    final p = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = (y * w + x) * 4;
        final v = black(x, y) ? 0 : 255;
        p[i] = v;
        p[i + 1] = v;
        p[i + 2] = v;
        p[i + 3] = 255;
      }
    }
    return p;
  }

  int count(List<int> hay, List<int> needle) {
    var n = 0;
    for (var i = 0; i + needle.length <= hay.length; i++) {
      var ok = true;
      for (var j = 0; j < needle.length; j++) {
        if (hay[i + j] != needle[j]) {
          ok = false;
          break;
        }
      }
      if (ok) n++;
    }
    return n;
  }

  group('EscPosEncoder', () {
    test('paper widths', () {
      expect(ThermalPaperWidth.mm58.dots, 384);
      expect(ThermalPaperWidth.mm80.dots, 576);
      expect(ThermalPaperWidth.mm58.columns, 32);
      expect(ThermalPaperWidth.mm80.columns, 48);
    });

    test('init, align, bold, text, feed, cut are byte exact', () {
      final b =
          (EscPosEncoder(ThermalPaperWidth.mm58)
                ..initialize()
                ..align(EscPosAlign.center)
                ..bold(true)
                ..line('Hi'))
              .feed(2)
              .cut()
              .bytes();
      expect(b, [
        0x1B, 0x40, 0x1B, 0x74, 0x00, // ESC @, ESC t 0
        0x1B, 0x61, 0x01, // center
        0x1B, 0x45, 0x01, // bold on
        0x48, 0x69, 0x0A, // "Hi\n"
        0x1B, 0x64, 0x02, // feed 2
        0x1D, 0x56, 0x42, 0x00, // cut
      ]);
    });

    test('non-ASCII text is replaced, never emitted raw', () {
      expect(EscPosEncoder.encodeText('Aب1'), [0x41, 0x3F, 0x31]);
      expect(EscPosEncoder.canEncodeText('Total 1,000.00'), isTrue);
      expect(EscPosEncoder.canEncodeText('الإجمالي'), isFalse);
    });

    test('pairLine fills the line and truncates the left part', () {
      expect(EscPosEncoder.pairLine('Total', '10.00', 16), 'Total      10.00');
      expect(EscPosEncoder.pairLine('A very long label', '9', 8), 'A very 9');
      expect(EscPosEncoder.pairLine('x', '123456789', 5), '12345');
    });

    test('GS v 0 raster: header + MSB-first rows', () {
      final bmp = MonoBitmap.fromRgba(
        10,
        2,
        rgba(10, 2, (x, y) => (y == 0 && x == 0) || (y == 1 && x == 9)),
      );
      final b = EscPosEncoder(ThermalPaperWidth.mm58).raster(bmp).bytes();
      expect(b, [
        0x1D, 0x76, 0x30, 0x00, 0x02, 0x00, 0x02, 0x00, //
        0x80, 0x00, // row 0: pixel 0
        0x00, 0x40, // row 1: pixel 9
      ]);
    });

    test('long images are split into 128-row bands', () {
      final bmp = MonoBitmap.blank(8, 300);
      final b = EscPosEncoder(ThermalPaperWidth.mm58).raster(bmp).bytes();
      expect(count(b, [0x1D, 0x76, 0x30, 0x00]), 3);
      expect(b.length, 3 * 8 + 300);
      // last band height 44
      expect(b.sublist(2 * (8 + 128), 2 * (8 + 128) + 8), [
        0x1D, 0x76, 0x30, 0x00, 0x01, 0x00, 44, 0x00, //
      ]);
    });

    test('bitmap wider than the paper is refused', () {
      expect(
        () => EscPosEncoder(
          ThermalPaperWidth.mm58,
        ).raster(MonoBitmap.blank(385, 1)),
        throwsArgumentError,
      );
    });
  });

  group('MonoBitmap', () {
    test('threshold uses luma and composites alpha on white', () {
      final p = Uint8List.fromList([
        0, 0, 0, 0, // transparent black -> white paper
        0, 0, 0, 255, // black
        200, 200, 200, 255, // light grey -> white
        255, 0, 0, 255, // red: luma 76 -> black
      ]);
      final b = MonoBitmap.fromRgba(4, 1, p);
      expect(
        [for (var x = 0; x < 4; x++) b.isBlack(x, 0)],
        [false, true, false, true],
      );
    });

    test('fitToWidth scales wider images and centres narrower ones', () {
      final wide = MonoBitmap.fromRgba(
        8,
        4,
        rgba(8, 4, (x, y) => x < 4),
      ).fitToWidth(4);
      expect(wide.width, 4);
      expect(wide.height, 2);
      expect(
        [for (var x = 0; x < 4; x++) wide.isBlack(x, 0)],
        [true, true, false, false],
      );
      final narrow = MonoBitmap.fromRgba(
        2,
        1,
        rgba(2, 1, (x, y) => true),
      ).fitToWidth(6);
      expect(
        [for (var x = 0; x < 6; x++) narrow.isBlack(x, 0)],
        [false, false, true, true, false, false],
      );
    });

    test('trimBottom drops trailing white rows only', () {
      final b = MonoBitmap.fromRgba(
        8,
        5,
        rgba(8, 5, (x, y) => y == 1),
      ).trimBottom();
      expect(b.height, 2);
      expect(MonoBitmap.blank(8, 3).trimBottom().height, 1);
    });
  });

  group('Receipt content from a document', () {
    const business = Business(
      name: 'Nile Store',
      ownerName: 'A',
      phone: '0912345678',
      address: 'Khartoum',
      currencyCode: 'SDG',
    );
    final doc = Document(
      type: 'invoice',
      documentNumber: 'INV-0007',
      date: DateTime(2026, 3, 4),
      recipientName: 'Ali',
      subtotal: 250,
      discount: 0,
      taxRate: 0,
      taxAmount: 0,
      total: 250,
      paid: 100,
      remaining: 150,
      currencyCode: 'SDG',
    );
    const items = [
      DocumentItem(
        documentId: 0,
        description: 'Pen',
        quantity: 2,
        price: 125,
        total: 250,
      ),
    ];

    test('English receipt prints in text mode with document data', () {
      final c = ThermalReceiptContent.fromDocument(
        doc: doc,
        business: business,
        items: items,
        l10n: AppLocalizations('en'),
      );
      expect(c.isTextEncodable, isTrue);
      final b = c.encodeText(ThermalPaperWidth.mm58);
      final s = String.fromCharCodes(b);
      expect(b.sublist(0, 5), [0x1B, 0x40, 0x1B, 0x74, 0x00]);
      expect(s, contains('INV-0007'));
      expect(s, contains('04/03/2026'));
      expect(s, contains('2 x 125.00'));
      expect(s, contains('${'-' * 32}\n'));
      // every text line fits the 58 mm roll
      for (final l in s.split('\n')) {
        final printable = l.replaceAll(RegExp(r'[\x00-\x1F]..?'), '');
        expect(printable.length, lessThanOrEqualTo(40));
      }
      expect(b.sublist(b.length - 4), [0x1D, 0x56, 0x42, 0x00]);
      expect(s, contains(EscPosEncoder.pairLine('Remaining', '150.00', 32)));
    });

    test('Arabic receipt is not text-encodable (raster path)', () {
      final c = ThermalReceiptContent.fromDocument(
        doc: doc,
        business: business,
        items: items,
        l10n: AppLocalizations('ar'),
      );
      expect(c.isTextEncodable, isFalse);
    });

    test(
      'raster path: dpi fits the paper, 80 mm page scaled to 58 mm',
      () async {
        double? seenDpi;
        Future<RgbaPage> fake(Uint8List pdf, double dpi) async {
          seenDpi = dpi;
          // 576 x 3, top row black, then white rows (trimmed)
          return (
            width: 576,
            height: 3,
            pixels: rgba(576, 3, (x, y) => y == 0),
          );
        }

        final b80 = await ThermalReceiptService.encodePdfRaster(
          Uint8List(0),
          ThermalPaperWidth.mm80,
          rasterize: fake,
        );
        expect(seenDpi! * 80 / 25.4, closeTo(576, 1e-9));
        // header: 72 bytes/row, 1 row after trimming
        expect(count(b80, [0x1D, 0x76, 0x30, 0x00, 72, 0, 1, 0]), 1);
        final b58 = await ThermalReceiptService.encodePdfRaster(
          Uint8List(0),
          ThermalPaperWidth.mm58,
          rasterize: fake,
        );
        expect(seenDpi! * 80 / 25.4, closeTo(384, 1e-9));
        expect(count(b58, [0x1D, 0x76, 0x30, 0x00, 48, 0, 1, 0]), 1);
      },
    );

    test('export: Arabic goes through the thermal PDF + rasterizer, '
        'English stays text; bytes reach the transport', () async {
      SharedPreferences.setMockInitialValues({});
      Uint8List? pdfSeen;
      Future<RgbaPage> fake(Uint8List pdf, double dpi) async {
        pdfSeen = pdf;
        return (width: 576, height: 1, pixels: rgba(576, 1, (x, y) => true));
      }

      final ar = await ThermalReceiptExport.buildBytes(
        doc: doc,
        business: business,
        items: items,
        l10n: AppLocalizations('ar'),
        paper: ThermalPaperWidth.mm80,
        rasterize: fake,
      );
      expect(String.fromCharCodes(pdfSeen!.sublist(0, 4)), '%PDF');
      expect(count(ar, [0x1D, 0x76, 0x30, 0x00, 72, 0, 1, 0]), 1);
      expect(ar.sublist(8 + 5 + 3, 8 + 5 + 3 + 72), List.filled(72, 0xFF));

      pdfSeen = null;
      final en = await ThermalReceiptExport.buildBytes(
        doc: doc,
        business: business,
        items: items,
        l10n: AppLocalizations('en'),
        paper: ThermalPaperWidth.mm80,
        rasterize: fake,
      );
      expect(pdfSeen, isNull);
      final t = MemoryPrinterTransport();
      await t.send(en, jobName: 'INV-0007_escpos_mm80');
      expect(t.jobs.single, en);
      expect(count(en, [0x1D, 0x76, 0x30, 0x00]), 0);
    });
  });
}
