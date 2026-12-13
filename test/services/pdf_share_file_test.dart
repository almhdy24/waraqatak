import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/business.dart';
import 'package:warqatek/models/document.dart';
import 'package:warqatek/models/document_item.dart';
import 'package:warqatek/services/pdf/pdf_share_file.dart';
import 'package:warqatek/services/pdf_service.dart';
import 'package:warqatek/utils/print_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  final shared = <ShareParams>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('share_pdf_test');
    shared.clear();
    PdfService.shareDirectoryOverride = tmp;
    PdfService.shareSinkOverride = (p) async => shared.add(p);
  });

  tearDown(() async {
    PdfService.shareDirectoryOverride = null;
    PdfService.shareSinkOverride = null;
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  const business = Business(
    name: 'متجر النيل',
    ownerName: 'أحمد',
    phone: '+249 912 345 678',
    address: 'الخرطوم',
  );

  Document receipt(String type, String number) => Document(
    type: type,
    documentNumber: number,
    date: DateTime(2026, 12, 1),
    recipientName: 'محمد علي',
    subtotal: 1500,
    discount: 0,
    taxRate: 0,
    taxAmount: 0,
    total: 1500,
    paid: 1500,
    remaining: 0,
    notes: 'دفعة أولى',
  );

  final items = [
    DocumentItem(
      documentId: 0,
      description: 'خدمة',
      quantity: 1,
      price: 1500,
      total: 1500,
    ),
  ];

  for (final (type, number) in [
    ('payment_receipt', 'PAY-00001'),
    ('invoice', 'INV-00001'),
    ('quotation', 'QUO-00001'),
  ]) {
    for (final paper in [null, PaperSize.thermal80mm]) {
      test('sharePdf($type, ${paper?.name ?? 'default'}) shares $number.pdf '
          'starting with %PDF, never an ESC/POS .bin', () async {
        final file = await PdfService.sharePdf(
          doc: receipt(type, number),
          business: business,
          items: items,
          l10n: AppLocalizations('ar'),
          paperSize: paper,
        );
        final name = file.uri.pathSegments.last;
        expect(name, '$number.pdf');
        expect(name.toLowerCase(), isNot(contains('escpos')));
        expect(name.toLowerCase().endsWith('.bin'), isFalse);
        final bytes = await file.readAsBytes();
        expect(String.fromCharCodes(bytes.take(4)), '%PDF');

        expect(shared, hasLength(1));
        final xf = shared.single.files!.single;
        expect(xf.path, file.path);
        expect(xf.mimeType, 'application/pdf');
        expect(shared.single.fileNameOverrides, isNull);
      });
    }
  }

  group('PdfShareFile runtime guard', () {
    final pdf = Uint8List.fromList('%PDF-1.4 x'.codeUnits);
    final escpos = Uint8List.fromList([0x1B, 0x40, 0x1D, 0x76, 0x30, 0x00]);

    test('fileNameFor keeps one .pdf extension', () {
      expect(PdfShareFile.fileNameFor('PAY-00001'), 'PAY-00001.pdf');
      expect(PdfShareFile.fileNameFor('report.pdf'), 'report.pdf');
    });

    test('rejects ESC/POS bytes even under a .pdf name', () async {
      await expectLater(
        PdfShareFile.write(
          bytes: escpos,
          baseName: 'PAY-00001',
          directory: tmp,
        ),
        throwsStateError,
      );
      expect(tmp.listSync(recursive: true).whereType<File>(), isEmpty);
    });

    test('rejects escpos / .bin names', () {
      expect(
        () => PdfShareFile.assertSharable('PAY-00001_escpos_mm80.bin', pdf),
        throwsStateError,
      );
      expect(
        () => PdfShareFile.assertSharable('PAY-00001_escpos_mm80.pdf', pdf),
        throwsStateError,
      );
      expect(
        () => PdfShareFile.assertSharable('PAY-00001.pdf', escpos),
        throwsStateError,
      );
      PdfShareFile.assertSharable('PAY-00001.pdf', pdf);
    });
  });
}
