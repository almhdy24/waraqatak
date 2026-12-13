import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Share must always hand over a real PDF. Raw ESC/POS printer bytes (S2-11)
/// may only leave through the explicit thermal-printer-file menu item.
void main() {
  String norm(String p) => p.replaceAll('\\', '/');
  final libFiles = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  test('ESC/POS export is referenced only by the thermal module and the '
      'document detail printer-file action', () {
    const allowed = {
      'lib/services/thermal/thermal_receipt_export.dart',
      'lib/services/thermal/printer_transport.dart',
      'lib/screens/document_detail_screen.dart',
      // The runtime guard that rejects ESC/POS names.
      'lib/services/pdf/pdf_share_file.dart',
    };
    final pattern = RegExp(
      r'ThermalReceiptExport|ShareFilePrinterTransport|_escpos_',
    );
    final bad = [
      for (final f in libFiles)
        if (!allowed.contains(norm(f.path)) &&
            !norm(f.path).startsWith('lib/services/thermal/') &&
            pattern.hasMatch(f.readAsStringSync()))
          norm(f.path),
    ];
    expect(bad, isEmpty, reason: 'ESC/POS must stay out of share paths');
  });

  test('PDF share code never mentions ESC/POS, .bin or octet-stream', () {
    for (final p in ['lib/services/pdf_service.dart']) {
      final src = File(p).readAsStringSync().replaceAll(
        RegExp(r'^\s*///.*$', multiLine: true),
        '',
      );
      expect(src.toLowerCase(), isNot(contains('escpos')), reason: p);
      expect(src, isNot(contains("'.bin'")), reason: p);
      expect(src, isNot(contains('octet-stream')), reason: p);
      expect(src, isNot(contains('Thermal')), reason: p);
    }
  });

  test('only the thermal transport shares a .bin / octet-stream file', () {
    final bad = [
      for (final f in libFiles)
        if (norm(f.path) != 'lib/services/thermal/printer_transport.dart' &&
            RegExp(r"\.bin'|octet-stream").hasMatch(f.readAsStringSync()) &&
            f.readAsStringSync().contains('SharePlus'))
          norm(f.path),
    ];
    expect(bad, isEmpty);
  });

  test('document detail Share icon calls _sharePdf, which uses '
      'PdfService.sharePdf and nothing thermal', () {
    final src = File(
      'lib/screens/document_detail_screen.dart',
    ).readAsStringSync();
    expect(
      RegExp(
        r'Icons\.share_outlined\),\s*tooltip: l10n\.sharePdf,\s*onPressed: _sharePdf,',
      ).hasMatch(src),
      isTrue,
    );
    final start = src.indexOf('Future<void> _sharePdf()');
    final end = src.indexOf('Future<void> _printPdf()');
    expect(start, greaterThan(0));
    expect(end, greaterThan(start));
    final body = src.substring(start, end);
    expect(body, contains('PdfService.sharePdf('));
    expect(body, isNot(contains('Thermal')));
    expect(body, isNot(contains('showDialog')));
    expect(body.toLowerCase(), isNot(contains('escpos')));
  });

  test('every PDF file share goes through PdfService (single choke point)', () {
    final bad = [
      for (final f in libFiles)
        if (norm(f.path) != 'lib/services/pdf_service.dart' &&
            f.readAsStringSync().contains("mimeType: 'application/pdf'"))
          norm(f.path),
    ];
    expect(bad, isEmpty);
  });
}
