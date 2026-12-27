import 'dart:typed_data';

import 'package:zxing2/qrcode.dart';

/// Pure-Dart offline QR code decoder backed by `zxing2` (zero Play Services / GMS dependencies).
class QrDecodeService {
  static final QRCodeReader _reader = QRCodeReader();

  /// Decodes a QR code from an ARGB `Int32List` buffer, trying normal and inverted luminance.
  static String? decodeQrFromArgb(Int32List pixels, int width, int height) {
    if (width <= 0 || height <= 0 || pixels.length < width * height) {
      return null;
    }
    try {
      final source = RGBLuminanceSource(width, height, pixels);
      final bitmap = BinaryBitmap(HybridBinarizer(source));
      final result = _reader.decode(bitmap);
      final text = result.text.trim();
      if (text.isNotEmpty) return text;
    } on ReaderException {
      // Fallback: try inverted polarity (e.g. light-on-dark QR)
      try {
        final source = InvertedLuminanceSource(RGBLuminanceSource(width, height, pixels));
        final bitmap = BinaryBitmap(HybridBinarizer(source));
        final result = _reader.decode(bitmap);
        final text = result.text.trim();
        if (text.isNotEmpty) return text;
      } on ReaderException {
        return null;
      } catch (_) {
        return null;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Decodes a QR code from a camera Y-plane (NV21/YUV_420_888), respecting `bytesPerRow`
  /// stride, center-cropping to a square, and downsampling to at most [maxSide] px for speed.
  static String? decodeQrFromYuvPlane({
    required Uint8List yBytes,
    required int width,
    required int height,
    required int bytesPerRow,
    int maxSide = 640,
  }) {
    if (width <= 0 || height <= 0 || bytesPerRow <= 0) return null;
    final side = width < height ? width : height;
    if (side < 32) return null;

    final startX = (width - side) ~/ 2;
    final startY = (height - side) ~/ 2;
    final step = side > maxSide ? (side / maxSide) : 1.0;
    final outSide = (side / step).floor().clamp(32, maxSide);

    final pixels = Int32List(outSide * outSide);
    for (int oy = 0; oy < outSide; oy++) {
      final sy = startY + (oy * step).floor();
      final rowOffset = sy * bytesPerRow;
      if (rowOffset < 0 || rowOffset >= yBytes.length) continue;
      for (int ox = 0; ox < outSide; ox++) {
        final sx = startX + (ox * step).floor();
        final idx = rowOffset + sx;
        if (idx >= 0 && idx < yBytes.length) {
          final y = yBytes[idx] & 0xFF;
          pixels[oy * outSide + ox] = (0xFF << 24) | (y << 16) | (y << 8) | y;
        }
      }
    }

    return decodeQrFromArgb(pixels, outSide, outSide);
  }
}
