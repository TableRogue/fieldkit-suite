import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Fast atomic move from camera cache to persistent storage (< 2ms on same volume),
/// falling back to copy + delete if cache and documents reside on different mounts.
Future<void> moveCapturedFileFast({
  required String rawPath,
  required String destPath,
}) async {
  final src = File(rawPath);
  try {
    await src.rename(destPath);
  } on FileSystemException {
    await src.copy(destPath);
    try {
      await src.delete();
    } catch (_) {}
  }
}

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

/// Atomically crops an already-saved JPEG in place in a background isolate,
/// writing to a temporary file first and renaming over [filePath] so readers
/// never observe a partially written file.
Future<bool> cropPhotoInPlaceInIsolate({
  required String filePath,
  required double targetAspectRatio,
}) {
  return Isolate.run(() => _cropPhotoInPlaceSync(filePath, targetAspectRatio));
}

void _saveAndCropPhotoSync(String rawPath, String destPath, double? targetAspectRatio) {
  final srcFile = File(rawPath);
  if (targetAspectRatio == null || targetAspectRatio <= 0) {
    srcFile.copySync(destPath);
    return;
  }

  try {
    final bytes = srcFile.readAsBytesSync();
    final croppedBytes = _cropJpegBytesIfNeeded(bytes, targetAspectRatio);
    if (croppedBytes == null) {
      srcFile.copySync(destPath);
      return;
    }
    File(destPath).writeAsBytesSync(croppedBytes, flush: true);
  } catch (_) {
    srcFile.copySync(destPath);
  }
}

bool _cropPhotoInPlaceSync(String filePath, double targetAspectRatio) {
  if (targetAspectRatio <= 0) return false;
  final file = File(filePath);
  if (!file.existsSync()) return false;

  try {
    final bytes = file.readAsBytesSync();
    final croppedBytes = _cropJpegBytesIfNeeded(bytes, targetAspectRatio);
    if (croppedBytes == null) return false;

    final tmpPath = '$filePath.crop.tmp';
    final tmpFile = File(tmpPath);
    tmpFile.writeAsBytesSync(croppedBytes, flush: true);
    tmpFile.renameSync(filePath);
    return true;
  } catch (_) {
    try {
      final tmpFile = File('$filePath.crop.tmp');
      if (tmpFile.existsSync()) tmpFile.deleteSync();
    } catch (_) {}
    return false;
  }
}

List<int>? _cropJpegBytesIfNeeded(Uint8List bytes, double targetAspectRatio) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;

  final oriented = img.bakeOrientation(decoded);
  final w = oriented.width;
  final h = oriented.height;
  final currentRatio = w / h;

  if ((currentRatio - targetAspectRatio).abs() / targetAspectRatio < 0.02) {
    return null;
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
  return img.encodeJpg(cropped, quality: 88);
}
