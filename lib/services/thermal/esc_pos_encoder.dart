import 'dart:typed_data';

/// S2-11: pure-Dart ESC/POS encoding for 58/80 mm thermal receipt printers.
///
/// Text is limited to printable ASCII (code page PC437, `ESC t 0`): printer
/// code pages for Arabic differ between vendors and none performs contextual
/// shaping. Arabic receipts are therefore printed as a raster image
/// (`GS v 0`) produced from the existing thermal PDF layout, which already
/// shapes Arabic correctly (see `ThermalReceiptService`).

/// Paper width of a thermal roll. Dots are for the common 203 dpi heads
/// (8 dots/mm): 48 mm printable on 58 mm paper, 72 mm on 80 mm paper.
enum ThermalPaperWidth {
  mm58(dots: 384, columns: 32),
  mm80(dots: 576, columns: 48);

  const ThermalPaperWidth({required this.dots, required this.columns});

  /// Printable width in dots (pixels).
  final int dots;

  /// Characters per line in the default font A (12x24).
  final int columns;
}

enum EscPosAlign { left, center, right }

/// A 1-bit image, rows packed MSB-first (bit 7 = leftmost pixel), 1 = black,
/// the layout `GS v 0` expects.
class MonoBitmap {
  MonoBitmap._(this.width, this.height, this.data)
    : bytesPerRow = (width + 7) >> 3;

  /// A white bitmap.
  factory MonoBitmap.blank(int width, int height) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('Bitmap size must be positive');
    }
    return MonoBitmap._(width, height, Uint8List(((width + 7) >> 3) * height));
  }

  /// Thresholds RGBA8888 pixels (alpha composited on white paper) using
  /// luma (0.299 R + 0.587 G + 0.114 B). A pixel darker than [threshold]
  /// (0..255) prints black.
  factory MonoBitmap.fromRgba(
    int width,
    int height,
    Uint8List rgba, {
    int threshold = 128,
  }) {
    if (rgba.length < width * height * 4) {
      throw ArgumentError('Pixel buffer too short');
    }
    final bmp = MonoBitmap.blank(width, height);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final i = (y * width + x) * 4;
        final luma =
            (299 * rgba[i] + 587 * rgba[i + 1] + 114 * rgba[i + 2]) ~/ 1000;
        final a = rgba[i + 3];
        final onWhite = 255 - (a * (255 - luma)) ~/ 255;
        if (onWhite < threshold) bmp.setBlack(x, y);
      }
    }
    return bmp;
  }

  final int width;
  final int height;
  final int bytesPerRow;
  final Uint8List data;

  bool isBlack(int x, int y) =>
      (data[y * bytesPerRow + (x >> 3)] & (0x80 >> (x & 7))) != 0;

  void setBlack(int x, int y) {
    data[y * bytesPerRow + (x >> 3)] |= 0x80 >> (x & 7);
  }

  /// Fits the bitmap into [dots] columns: wider images are scaled down
  /// (nearest neighbour, aspect kept), narrower ones are centred.
  MonoBitmap fitToWidth(int dots) {
    if (width == dots) return this;
    if (width > dots) {
      final newHeight = (height * dots / width).round().clamp(1, 1 << 20);
      final out = MonoBitmap.blank(dots, newHeight);
      for (var y = 0; y < newHeight; y++) {
        final sy = (y * height ~/ newHeight).clamp(0, height - 1);
        for (var x = 0; x < dots; x++) {
          final sx = (x * width ~/ dots).clamp(0, width - 1);
          if (isBlack(sx, sy)) out.setBlack(x, y);
        }
      }
      return out;
    }
    final out = MonoBitmap.blank(dots, height);
    final offset = (dots - width) ~/ 2;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (isBlack(x, y)) out.setBlack(x + offset, y);
      }
    }
    return out;
  }

  /// Drops white rows at the bottom (saves paper); keeps at least one row.
  MonoBitmap trimBottom() {
    var last = height - 1;
    while (last > 0) {
      final start = last * bytesPerRow;
      var white = true;
      for (var i = start; i < start + bytesPerRow; i++) {
        if (data[i] != 0) {
          white = false;
          break;
        }
      }
      if (!white) break;
      last--;
    }
    if (last == height - 1) return this;
    return MonoBitmap._(
      width,
      last + 1,
      Uint8List.fromList(data.sublist(0, (last + 1) * bytesPerRow)),
    );
  }
}

/// Builds an ESC/POS byte stream.
class EscPosEncoder {
  EscPosEncoder(this.paper);

  final ThermalPaperWidth paper;
  final BytesBuilder _out = BytesBuilder(copy: false);

  static const int esc = 0x1B;
  static const int gs = 0x1D;
  static const int lf = 0x0A;

  /// Max rows per `GS v 0` block; long receipts are sent in bands so
  /// printers with small receive buffers do not drop data.
  static const int rasterBandRows = 128;

  Uint8List bytes() => _out.toBytes();

  /// `ESC @` reset, then `ESC t 0` (PC437).
  EscPosEncoder initialize() {
    _out.add(const [esc, 0x40, esc, 0x74, 0x00]);
    return this;
  }

  EscPosEncoder align(EscPosAlign a) {
    _out.add([esc, 0x61, a.index]);
    return this;
  }

  EscPosEncoder bold(bool on) {
    _out.add([esc, 0x45, on ? 1 : 0]);
    return this;
  }

  /// True when every character of [s] prints as itself in text mode.
  static bool canEncodeText(String s) =>
      s.codeUnits.every((c) => c == lf || (c >= 0x20 && c <= 0x7E));

  /// Printable ASCII only; any other character becomes '?'.
  static List<int> encodeText(String s) => [
    for (final c in s.codeUnits)
      (c == lf || (c >= 0x20 && c <= 0x7E)) ? c : 0x3F,
  ];

  EscPosEncoder text(String s) {
    _out.add(encodeText(s));
    return this;
  }

  EscPosEncoder line([String s = '']) {
    _out.add(encodeText(s));
    _out.addByte(lf);
    return this;
  }

  /// `ESC d n`: print and feed [lines] lines (0..255).
  EscPosEncoder feed(int lines) {
    _out.add([esc, 0x64, lines.clamp(0, 255)]);
    return this;
  }

  /// `GS V 66 0`: feed to the cutter and partial cut (ignored by printers
  /// without a cutter).
  EscPosEncoder cut() {
    _out.add(const [gs, 0x56, 0x42, 0x00]);
    return this;
  }

  /// `GS v 0` normal-density raster, split into bands of [rasterBandRows].
  /// The bitmap must not be wider than the paper (use [MonoBitmap.fitToWidth]).
  EscPosEncoder raster(MonoBitmap bmp) {
    if (bmp.width > paper.dots) {
      throw ArgumentError(
        'Bitmap wider than paper (${bmp.width} > ${paper.dots})',
      );
    }
    final xBytes = bmp.bytesPerRow;
    for (var top = 0; top < bmp.height; top += rasterBandRows) {
      final rows = (bmp.height - top) < rasterBandRows
          ? bmp.height - top
          : rasterBandRows;
      _out.add([
        gs,
        0x76,
        0x30,
        0x00,
        xBytes & 0xFF,
        (xBytes >> 8) & 0xFF,
        rows & 0xFF,
        (rows >> 8) & 0xFF,
      ]);
      _out.add(
        Uint8List.sublistView(bmp.data, top * xBytes, (top + rows) * xBytes),
      );
    }
    return this;
  }

  /// Left text and right text on one line of [paper] columns; the left part
  /// is truncated when both do not fit.
  static String pairLine(String left, String right, int columns) {
    final space = columns - right.length - 1;
    if (space <= 0) {
      return right.length > columns ? right.substring(0, columns) : right;
    }
    final l = left.length > space ? left.substring(0, space) : left;
    return '$l${' ' * (columns - l.length - right.length)}$right';
  }
}
