import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../../utils/format_utils.dart';

/// The only way a PDF reaches the system share sheet.
///
/// Share must always hand over a real PDF (`application/pdf`, `<name>.pdf`).
/// Raw ESC/POS printer bytes (`*_escpos_*.bin`, S2-11) belong to the thermal
/// printer action only and are rejected here at runtime; the source guard in
/// `test/guards/share_pdf_guard_test.dart` keeps them out of share call sites.
class PdfShareFile {
  PdfShareFile._();

  static const String mimeType = 'application/pdf';
  static const String extension = '.pdf';

  /// True when [bytes] start with the PDF header `%PDF`.
  static bool hasPdfHeader(Uint8List bytes) =>
      bytes.length >= 4 &&
      bytes[0] == 0x25 && // %
      bytes[1] == 0x50 && // P
      bytes[2] == 0x44 && // D
      bytes[3] == 0x46; // F

  /// `<safe base name>.pdf`; a trailing `.pdf` on [baseName] is not doubled.
  static String fileNameFor(String baseName) {
    final base = baseName.toLowerCase().endsWith(extension)
        ? baseName.substring(0, baseName.length - extension.length)
        : baseName;
    return '${safeFileName(base)}$extension';
  }

  /// Throws [StateError] unless [fileName]/[bytes] form a real PDF file.
  static void assertSharable(String fileName, Uint8List bytes) {
    final lower = fileName.toLowerCase();
    if (!lower.endsWith(extension) ||
        lower.endsWith('.bin') ||
        lower.contains('escpos')) {
      throw StateError('Share accepts PDF files only, got "$fileName"');
    }
    if (!hasPdfHeader(bytes)) {
      throw StateError(
        'Share accepts PDF files only: "$fileName" is not a PDF',
      );
    }
  }

  /// Writes [bytes] as `<baseName>.pdf` in [directory] (default: the app's
  /// temporary directory, own sub-folder so the name stays exact) and returns
  /// the file. Rejects anything that is not a PDF before writing.
  static Future<File> write({
    required Uint8List bytes,
    required String baseName,
    Directory? directory,
  }) async {
    final fileName = fileNameFor(baseName);
    assertSharable(fileName, bytes);
    final root = directory ?? await getTemporaryDirectory();
    final dir = Directory('${root.path}/shared_pdf');
    await dir.create(recursive: true);
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }
}
