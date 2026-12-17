import 'dart:io';
import 'dart:isolate';

import 'package:image/image.dart' as img;

/// Top-level entry point for running photo copy/crop in a background isolate.
/// Keeping this top-level guarantees no Widget/State/CameraController references
/// are captured in the isolate closure.
Future<void> saveAndCropPhotoInIsolate({
  required String rawPath,
  required String destPath,
  double? targetAspectRatio,
}) {
  return Isolate.run(() => _saveAndCropPhotoSync(rawPath, destPath, targetAspectRatio));
}

void _saveAndCropPhotoSync(String rawPath, String destPath, double? targetAspectRatio) {
  final srcFile = File(rawPath);
  if (targetAspectRatio == null || targetAspectRatio <= 0) {
    srcFile.copySync(destPath);
    return;
  }

  try {
    final bytes = srcFile.readAsBytesSync();
    final decoded = img.decodeImage(bytes);
    if (decoded == null) {
      srcFile.copySync(destPath);
      return;
    }
    final oriented = img.bakeOrientation(decoded);
    final w = oriented.width;
    final h = oriented.height;
    final currentRatio = w / h;

    if ((currentRatio - targetAspectRatio).abs() / targetAspectRatio < 0.02) {
      srcFile.copySync(destPath);
      return;
    }

    int cropW = w;
    int cropH = h;
    if (currentRatio > targetAspectRatio) {
      cropW = (h * targetAspectRatio).round().clamp(1, w);
    } else {
      cropH = (w / targetAspectRatio).round().clamp(1, h);
    }
    final offsetX = ((w - cropW) / 2).round().clamp(0, w - cropW);
    final offsetY = ((h - cropH) / 2).round().clamp(0, h - cropH);

    final cropped = img.copyCrop(
      oriented,
      x: offsetX,
      y: offsetY,
      width: cropW,
      height: cropH,
    );
    final jpgBytes = img.encodeJpg(cropped, quality: 90);
    File(destPath).writeAsBytesSync(jpgBytes, flush: true);
  } catch (_) {
    srcFile.copySync(destPath);
  }
}
