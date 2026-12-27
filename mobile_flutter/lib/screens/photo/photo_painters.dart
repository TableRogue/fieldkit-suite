import 'package:flutter/material.dart';

class CropFrameOverlayPainter extends CustomPainter {
  final Rect cropRect;

  const CropFrameOverlayPainter({required this.cropRect});

  @override
  void paint(Canvas canvas, Size size) {
    final fullPath = Path()..addRect(Offset.zero & size);
    final holePath = Path()..addRect(cropRect);
    final veilPath = Path.combine(PathOperation.difference, fullPath, holePath);

    final veilPaint = Paint()..color = Colors.black.withValues(alpha: 0.42);
    canvas.drawPath(veilPath, veilPaint);

    final borderPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawRect(cropRect, borderPaint);

    final cornerPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.square;
    const len = 14.0;
    final l = cropRect.left;
    final t = cropRect.top;
    final r = cropRect.right;
    final b = cropRect.bottom;

    canvas.drawLine(Offset(l, t + len), Offset(l, t), cornerPaint);
    canvas.drawLine(Offset(l, t), Offset(l + len, t), cornerPaint);
    canvas.drawLine(Offset(r - len, t), Offset(r, t), cornerPaint);
    canvas.drawLine(Offset(r, t), Offset(r, t + len), cornerPaint);
    canvas.drawLine(Offset(l, b - len), Offset(l, b), cornerPaint);
    canvas.drawLine(Offset(l, b), Offset(l + len, b), cornerPaint);
    canvas.drawLine(Offset(r - len, b), Offset(r, b), cornerPaint);
    canvas.drawLine(Offset(r, b), Offset(r, b - len), cornerPaint);
  }

  @override
  bool shouldRepaint(covariant CropFrameOverlayPainter oldDelegate) => oldDelegate.cropRect != cropRect;
}

class ViewfinderGridPainter extends CustomPainter {
  final Rect rect;

  const ViewfinderGridPainter({required this.rect});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.30)
      ..strokeWidth = 0.8;

    final dx = rect.width / 3;
    final dy = rect.height / 3;

    canvas.drawLine(Offset(rect.left + dx, rect.top), Offset(rect.left + dx, rect.bottom), paint);
    canvas.drawLine(Offset(rect.left + dx * 2, rect.top), Offset(rect.left + dx * 2, rect.bottom), paint);
    canvas.drawLine(Offset(rect.left, rect.top + dy), Offset(rect.right, rect.top + dy), paint);
    canvas.drawLine(Offset(rect.left, rect.top + dy * 2), Offset(rect.right, rect.top + dy * 2), paint);
  }

  @override
  bool shouldRepaint(covariant ViewfinderGridPainter oldDelegate) => oldDelegate.rect != rect;
}
