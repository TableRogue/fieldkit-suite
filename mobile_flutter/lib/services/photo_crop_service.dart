import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

/// Bounded FIFO background queue that prevents bursting dozens of full-resolution
/// image decode/crop/watermark isolates simultaneously (avoids Android OOM).
class PhotoProcessingQueue {
  PhotoProcessingQueue({this.maxConcurrent = 2});

  static final PhotoProcessingQueue instance = PhotoProcessingQueue(maxConcurrent: 2);

  final int maxConcurrent;
  final Queue<Future<void> Function()> _queue = Queue<Future<void> Function()>();
  int _activeCount = 0;
  Completer<void>? _idleCompleter;

  int get activeCount => _activeCount;
  int get pendingCount => _queue.length;
  int get totalCount => _activeCount + _queue.length;

  Future<void> enqueue(Future<void> Function() task) {
    final done = Completer<void>();
    _idleCompleter ??= Completer<void>();

    _queue.add(() async {
      try {
        await task();
      } catch (_) {
      } finally {
        if (!done.isCompleted) done.complete();
      }
    });
    _pump();
    return done.future;
  }

  void _pump() {
    while (_activeCount < maxConcurrent && _queue.isNotEmpty) {
      final job = _queue.removeFirst();
      _activeCount++;
      job().whenComplete(() {
        _activeCount--;
        if (_queue.isNotEmpty) {
          _pump();
        } else if (_activeCount == 0) {
          final idle = _idleCompleter;
          _idleCompleter = null;
          if (idle != null && !idle.isCompleted) {
            idle.complete();
          }
        }
      });
    }
  }

  Future<void> waitAll() {
    if (_activeCount == 0 && _queue.isEmpty) {
      return Future.value();
    }
    _idleCompleter ??= Completer<void>();
    return _idleCompleter!.future;
  }
}

class WatermarkOverlayData {
  final int width;
  final int height;
  final Uint8List rgbaBytes;

  const WatermarkOverlayData({
    required this.width,
    required this.height,
    required this.rgbaBytes,
  });
}

/// Renders a crisp, CJK-capable translucent dark watermark badge into raw RGBA bytes
/// using Flutter's native text layout engine (takes ~2-4ms on the UI isolate).
Future<WatermarkOverlayData?> renderWatermarkBadgeRgba({
  required List<String> lines,
  double baseFontSize = 28,
}) async {
  final validLines = lines.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  if (validLines.isEmpty) return null;

  const double padH = 22;
  const double padV = 14;
  const double lineGap = 6;
  const double maxTextWidth = 960;

  final painters = <TextPainter>[];
  double contentWidth = 0;
  double contentHeight = 0;

  for (int i = 0; i < validLines.length; i++) {
    final isPrimary = i == 0;
    final tp = TextPainter(
      text: TextSpan(
        text: validLines[i],
        style: TextStyle(
          color: isPrimary ? Colors.white : const Color(0xFFE4E4E7),
          fontSize: isPrimary ? baseFontSize : baseFontSize * 0.82,
          fontWeight: isPrimary ? FontWeight.w600 : FontWeight.w400,
          height: 1.25,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 2,
      ellipsis: '...',
    )..layout(maxWidth: maxTextWidth);

    painters.add(tp);
    if (tp.width > contentWidth) contentWidth = tp.width;
    contentHeight += tp.height;
    if (i > 0) contentHeight += lineGap;
  }

  final badgeW = (contentWidth + padH * 2).ceil().clamp(16, 1200);
  final badgeH = (contentHeight + padV * 2).ceil().clamp(16, 600);

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, badgeW.toDouble(), badgeH.toDouble()));

  final rrect = RRect.fromRectAndRadius(
    Rect.fromLTWH(0, 0, badgeW.toDouble(), badgeH.toDouble()),
    const Radius.circular(16),
  );
  canvas.drawRRect(rrect, Paint()..color = const Color(0xB8000000));
  canvas.drawRRect(
    rrect,
    Paint()
      ..color = const Color(0x40FFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5,
  );

  double y = padV;
  for (int i = 0; i < painters.length; i++) {
    painters[i].paint(canvas, Offset(padH, y));
    y += painters[i].height + lineGap;
  }

  final picture = recorder.endRecording();
  final image = await picture.toImage(badgeW, badgeH);
  final byteData = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  picture.dispose();
  if (byteData == null) return null;

  return WatermarkOverlayData(
    width: badgeW,
    height: badgeH,
    rgbaBytes: byteData.buffer.asUint8List(),
  );
}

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
Future<void> saveAndCropPhotoInIsolate({
  required String rawPath,
  required String destPath,
  double? targetAspectRatio,
  int jpegQuality = 88,
}) {
  return Isolate.run(() => _saveAndCropPhotoSync(rawPath, destPath, targetAspectRatio, jpegQuality));
}

/// Atomically crops an already-saved JPEG in place in a background isolate.
Future<bool> cropPhotoInPlaceInIsolate({
  required String filePath,
  required double targetAspectRatio,
  int jpegQuality = 88,
}) {
  return processPhotoInIsolate(
    sourcePath: filePath,
    destPath: filePath,
    targetAspectRatio: targetAspectRatio,
    jpegQuality: jpegQuality,
  );
}

/// Atomically crops and/or burns a watermark overlay into an already-saved JPEG in place.
Future<bool> processPhotoInPlaceInIsolate({
  required String filePath,
  double? targetAspectRatio,
  WatermarkOverlayData? watermarkOverlay,
  List<String>? fallbackWatermarkLines,
  int jpegQuality = 88,
}) {
  return processPhotoInIsolate(
    sourcePath: filePath,
    destPath: filePath,
    targetAspectRatio: targetAspectRatio,
    watermarkOverlay: watermarkOverlay,
    fallbackWatermarkLines: fallbackWatermarkLines,
    jpegQuality: jpegQuality,
  );
}

/// Reads from [sourcePath] (typically an un-watermarked original), applies optional crop and
/// watermark overlay in a background isolate, and atomically replaces [destPath].
Future<bool> processPhotoInIsolate({
  required String sourcePath,
  required String destPath,
  double? targetAspectRatio,
  WatermarkOverlayData? watermarkOverlay,
  List<String>? fallbackWatermarkLines,
  int jpegQuality = 88,
}) {
  final overlayW = watermarkOverlay?.width ?? 0;
  final overlayH = watermarkOverlay?.height ?? 0;
  final overlayRgba = watermarkOverlay?.rgbaBytes;
  final lines = fallbackWatermarkLines == null ? null : List<String>.from(fallbackWatermarkLines);
  final quality = jpegQuality.clamp(60, 100);

  return Isolate.run(
    () => _processPhotoSync(
      sourcePath,
      destPath,
      targetAspectRatio,
      overlayW,
      overlayH,
      overlayRgba,
      lines,
      quality,
    ),
  );
}

void _saveAndCropPhotoSync(String rawPath, String destPath, double? targetAspectRatio, int jpegQuality) {
  final srcFile = File(rawPath);
  if (targetAspectRatio == null || targetAspectRatio <= 0) {
    srcFile.copySync(destPath);
    return;
  }

  try {
    final bytes = srcFile.readAsBytesSync();
    final croppedBytes = _processJpegBytes(
      bytes,
      targetAspectRatio: targetAspectRatio,
      jpegQuality: jpegQuality,
    );
    if (croppedBytes == null) {
      srcFile.copySync(destPath);
      return;
    }
    File(destPath).writeAsBytesSync(croppedBytes, flush: true);
  } catch (_) {
    srcFile.copySync(destPath);
  }
}

bool _processPhotoSync(
  String sourcePath,
  String destPath,
  double? targetAspectRatio,
  int overlayW,
  int overlayH,
  Uint8List? overlayRgba,
  List<String>? fallbackLines,
  int jpegQuality,
) {
  final hasCrop = targetAspectRatio != null && targetAspectRatio > 0;
  final hasOverlay = overlayRgba != null && overlayW > 0 && overlayH > 0;
  final hasFallbackText = !hasOverlay && fallbackLines != null && fallbackLines.any((e) => e.trim().isNotEmpty);
  if (!hasCrop && !hasOverlay && !hasFallbackText) return false;

  final srcFile = File(sourcePath);
  if (!srcFile.existsSync()) return false;

  final tmpPath = '$destPath.crop.tmp';
  try {
    final bytes = srcFile.readAsBytesSync();
    final processed = _processJpegBytes(
      bytes,
      targetAspectRatio: targetAspectRatio,
      overlayW: overlayW,
      overlayH: overlayH,
      overlayRgba: overlayRgba,
      fallbackLines: fallbackLines,
      jpegQuality: jpegQuality,
    );
    if (processed == null) return false;

    final destFile = File(destPath);
    destFile.parent.createSync(recursive: true);
    final tmpFile = File(tmpPath);
    tmpFile.writeAsBytesSync(processed, flush: true);
    tmpFile.renameSync(destPath);
    return true;
  } catch (_) {
    try {
      final tmpFile = File(tmpPath);
      if (tmpFile.existsSync()) tmpFile.deleteSync();
    } catch (_) {}
    return false;
  }
}

List<int>? _processJpegBytes(
  Uint8List bytes, {
  double? targetAspectRatio,
  int overlayW = 0,
  int overlayH = 0,
  Uint8List? overlayRgba,
  List<String>? fallbackLines,
  int jpegQuality = 88,
}) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;

  img.Image work = img.bakeOrientation(decoded);
  bool modified = false;

  if (targetAspectRatio != null && targetAspectRatio > 0) {
    final w = work.width;
    final h = work.height;
    final currentRatio = w / h;

    if ((currentRatio - targetAspectRatio).abs() / targetAspectRatio >= 0.02) {
      int cropW = w;
      int cropH = h;
      if (currentRatio > targetAspectRatio) {
        cropW = (h * targetAspectRatio).round().clamp(1, w);
      } else {
        cropH = (w / targetAspectRatio).round().clamp(1, h);
      }
      final offsetX = ((w - cropW) / 2).round().clamp(0, w - cropW);
      final offsetY = ((h - cropH) / 2).round().clamp(0, h - cropH);

      work = img.copyCrop(
        work,
        x: offsetX,
        y: offsetY,
        width: cropW,
        height: cropH,
      );
      modified = true;
    }
  }

  if (overlayRgba != null && overlayW > 0 && overlayH > 0) {
    img.Image overlay = img.Image.fromBytes(
      width: overlayW,
      height: overlayH,
      bytes: overlayRgba.buffer,
      bytesOffset: overlayRgba.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );

    final minDim = work.width < work.height ? work.width : work.height;
    final targetScale = (minDim / 1080.0).clamp(0.45, 2.2);
    int scaledW = (overlayW * targetScale).round();
    int scaledH = (overlayH * targetScale).round();

    final maxAllowedW = (work.width * 0.88).round().clamp(16, work.width);
    if (scaledW > maxAllowedW) {
      final ratio = maxAllowedW / scaledW;
      scaledW = maxAllowedW;
      scaledH = (scaledH * ratio).round().clamp(8, work.height);
    }

    if (scaledW != overlayW || scaledH != overlayH) {
      overlay = img.copyResize(
        overlay,
        width: scaledW,
        height: scaledH,
        interpolation: img.Interpolation.linear,
      );
    }

    final margin = (minDim * 0.025).round().clamp(8, 48);
    final dstX = margin.clamp(0, (work.width - overlay.width).clamp(0, work.width));
    final dstY = (work.height - overlay.height - margin).clamp(0, (work.height - overlay.height).clamp(0, work.height));

    img.compositeImage(work, overlay, dstX: dstX, dstY: dstY);
    modified = true;
  } else if (fallbackLines != null && fallbackLines.any((e) => e.trim().isNotEmpty)) {
    final clean = fallbackLines.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    final margin = (work.width * 0.025).round().clamp(8, 32);
    final boxH = clean.length * 28 + 16;
    final boxW = (work.width * 0.7).round().clamp(120, work.width - margin * 2);
    final top = (work.height - boxH - margin).clamp(0, work.height - 1);
    img.fillRect(
      work,
      x1: margin,
      y1: top,
      x2: (margin + boxW).clamp(margin, work.width - 1),
      y2: (top + boxH).clamp(top, work.height - 1),
      color: img.ColorRgba8(0, 0, 0, 170),
    );
    for (int i = 0; i < clean.length; i++) {
      img.drawString(
        work,
        clean[i],
        font: img.arial24,
        x: margin + 10,
        y: top + 8 + i * 28,
        color: img.ColorRgba8(255, 255, 255, 255),
      );
    }
    modified = true;
  }

  if (!modified) return null;
  return img.encodeJpg(work, quality: jpegQuality);
}
