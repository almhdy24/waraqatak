import 'dart:typed_data';

import 'package:share_plus/share_plus.dart';

/// S2-11: where ESC/POS bytes go. A Bluetooth (SPP/BLE) transport needs a
/// native plugin that is not in pubspec.yaml and a device test, so it is not
/// implemented; the app shares the raw bytes as a `.bin` file instead (e.g.
/// to a printer vendor's "print raw file" app).
abstract class PrinterTransport {
  Future<void> send(Uint8List bytes, {required String jobName});
}

/// Collects the bytes (tests, previews).
class MemoryPrinterTransport implements PrinterTransport {
  final List<Uint8List> jobs = [];
  final List<String> names = [];

  @override
  Future<void> send(Uint8List bytes, {required String jobName}) async {
    jobs.add(bytes);
    names.add(jobName);
  }
}

/// Shares the raw ESC/POS stream through the system share sheet.
class ShareFilePrinterTransport implements PrinterTransport {
  const ShareFilePrinterTransport();

  @override
  Future<void> send(Uint8List bytes, {required String jobName}) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile.fromData(bytes, mimeType: 'application/octet-stream')],
        fileNameOverrides: ['$jobName.bin'],
      ),
    );
  }
}
