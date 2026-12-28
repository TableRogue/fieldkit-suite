import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../theme/sketch_theme.dart';

/// Animation Option 4 · 双框交错 (Nested Tumbling Squares)
/// Minimalist geometric line/square morphing loader tailored for Theme A colored-pencil UI.
class NestedSquareLoader extends StatefulWidget {
  final double size;
  final Color outerColor;
  final Color innerColor;
  final double strokeWidth;
  final Duration duration;

  const NestedSquareLoader({
    super.key,
    this.size = 24,
    this.outerColor = SketchColors.lan,
    this.innerColor = SketchColors.notes,
    this.strokeWidth = 2.2,
    this.duration = const Duration(milliseconds: 2100),
  });

  @override
  State<NestedSquareLoader> createState() => _NestedSquareLoaderState();
}

class _NestedSquareLoaderState extends State<NestedSquareLoader> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.duration)..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (_, __) => CustomPaint(
          painter: _NestedSquarePainter(
            progress: _ctrl.value,
            outerColor: widget.outerColor,
            innerColor: widget.innerColor,
            strokeWidth: widget.strokeWidth,
          ),
        ),
      ),
    );
  }
}

class _NestedSquarePainter extends CustomPainter {
  final double progress;
  final Color outerColor;
  final Color innerColor;
  final double strokeWidth;

  const _NestedSquarePainter({
    required this.progress,
    required this.outerColor,
    required this.innerColor,
    required this.strokeWidth,
  });

  double _easedStep(double t, double a, double b) {
    if (t <= a) return 0.0;
    if (t >= b) return 1.0;
    return Curves.easeInOutCubic.transform((t - a) / (b - a));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final side = math.min(size.width, size.height);

    // Two smooth 90-degree tumbling phases per cycle with crisp rhythmic pauses
    final phase1 = _easedStep(progress, 0.0, 0.40);
    final phase2 = _easedStep(progress, 0.50, 0.90);
    final combined = phase1 + phase2; // 0.0 -> 2.0

    final pulse = math.sin(phase1 * math.pi) + math.sin(phase2 * math.pi);

    final outerAngle = combined * (math.pi / 2);
    final outerScale = 1.0 - 0.08 * pulse;

    final innerAngle = (math.pi / 4) - combined * (math.pi / 2);
    final innerScale = 0.74 + 0.24 * pulse;

    // Outer square (clean pencil line)
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(outerAngle);
    canvas.scale(outerScale);
    final outerDim = side * 0.64;
    final outerRect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset.zero, width: outerDim, height: outerDim),
      Radius.circular(side * 0.10),
    );
    canvas.drawRRect(
      outerRect,
      Paint()
        ..color = outerColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.restore();

    // Inner counter-rotating square (warm colored-pencil wash + stroke)
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(innerAngle);
    canvas.scale(innerScale);
    final innerDim = side * 0.34;
    final innerRect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset.zero, width: innerDim, height: innerDim),
      Radius.circular(side * 0.06),
    );
    canvas.drawRRect(
      innerRect,
      Paint()
        ..color = innerColor.withValues(alpha: 0.22)
        ..style = PaintingStyle.fill,
    );
    canvas.drawRRect(
      innerRect,
      Paint()
        ..color = innerColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = (strokeWidth * 0.92).clamp(1.2, 4.0)
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _NestedSquarePainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.outerColor != outerColor ||
      oldDelegate.innerColor != innerColor;
}

/// Subtle warm sketchbook ruled-paper backdrop (Theme A signature texture).
class SketchPaperBackground extends StatelessWidget {
  final Widget child;
  final double lineSpacing;

  const SketchPaperBackground({
    super.key,
    required this.child,
    this.lineSpacing = 28,
  });

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: SketchColors.paper,
      child: CustomPaint(
        painter: _SketchPaperPainter(lineSpacing: lineSpacing),
        child: child,
      ),
    );
  }
}

class _SketchPaperPainter extends CustomPainter {
  final double lineSpacing;

  const _SketchPaperPainter({required this.lineSpacing});

  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = SketchColors.softLine.withValues(alpha: 0.45)
      ..strokeWidth = 0.8;
    for (double y = lineSpacing; y < size.height; y += lineSpacing) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), linePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _SketchPaperPainter oldDelegate) =>
      oldDelegate.lineSpacing != lineSpacing;
}

/// Hand-sketched colored-pencil card with warm offset shadow, optional left accent stripe,
/// and proper Material surface so InkWell / ListTile splashes always render cleanly.
class SketchCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final Color color;
  final Color borderColor;
  final Color? accentStripeColor;
  final double radius;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  const SketchCard({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.color = SketchColors.surface,
    this.borderColor = SketchColors.stroke,
    this.accentStripeColor,
    this.radius = 16,
    this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    Widget inner = child;
    if (padding != null) {
      inner = Padding(padding: padding!, child: inner);
    }
    if (accentStripeColor != null) {
      inner = DecoratedBox(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: accentStripeColor!, width: 4.5)),
        ),
        child: inner,
      );
    }
    if (onTap != null || onLongPress != null) {
      inner = InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(radius),
        child: inner,
      );
    }

    final card = Container(
      margin: margin,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: const [
          BoxShadow(
            color: SketchColors.shadow,
            offset: Offset(3, 3),
            blurRadius: 0,
          ),
        ],
      ),
      child: Material(
        color: color,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: BorderSide(color: borderColor, width: 1.5),
        ),
        child: inner,
      ),
    );
    return card;
  }
}

/// Colored-pencil hatched icon container for modules & empty states.
class SketchIconBadge extends StatelessWidget {
  final IconData icon;
  final Color color;
  final Color fillColor;
  final double size;
  final double iconSize;

  const SketchIconBadge({
    super.key,
    required this.icon,
    required this.color,
    required this.fillColor,
    this.size = 42,
    this.iconSize = 21,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: fillColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color, width: 1.6),
      ),
      clipBehavior: Clip.antiAlias,
      child: CustomPaint(
        painter: _PencilHatchPainter(color: color.withValues(alpha: 0.14)),
        child: Center(child: Icon(icon, color: color, size: iconSize)),
      ),
    );
  }
}

class _PencilHatchPainter extends CustomPainter {
  final Color color;

  const _PencilHatchPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.2;
    for (double d = -size.height; d < size.width + size.height; d += 6) {
      canvas.drawLine(Offset(d, size.height), Offset(d + size.height, 0), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _PencilHatchPainter oldDelegate) => oldDelegate.color != color;
}

/// Warm colored-pencil framed company logo badge.
class CompanyLogoBadge extends StatelessWidget {
  final double size;

  const CompanyLogoBadge({super.key, this.size = 38});

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size * 0.3);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: SketchColors.paper,
        borderRadius: radius,
        boxShadow: const [
          BoxShadow(color: SketchColors.shadow, offset: Offset(3, 3), blurRadius: 0),
        ],
      ),
      // Paint the stroke on top of the image; otherwise the full-bleed logo covers the border.
      foregroundDecoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: SketchColors.stroke, width: 1.5),
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.asset(
        'assets/app_icon.png',
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => Icon(
          Icons.handyman_outlined,
          size: size * 0.56,
          color: SketchColors.lan,
        ),
      ),
    );
  }
}

/// Inline loading banner featuring NestedSquareLoader + message + optional determinate progress bar.
class SketchLoadingBanner extends StatelessWidget {
  final String label;
  final double? progress;
  final Color accentColor;
  final Color fillColor;

  const SketchLoadingBanner({
    super.key,
    required this.label,
    this.progress,
    this.accentColor = SketchColors.lan,
    this.fillColor = SketchColors.lanSoft,
  });

  @override
  Widget build(BuildContext context) {
    return SketchCard(
      color: fillColor,
      borderColor: accentColor,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              NestedSquareLoader(
                size: 20,
                outerColor: accentColor,
                innerColor: SketchColors.notes,
                strokeWidth: 2.0,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: SketchColors.ink),
                ),
              ),
              if (progress != null)
                Text(
                  '${(progress! * 100).round()}%',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, fontFamily: 'monospace', color: accentColor),
                ),
            ],
          ),
          if (progress != null) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 5,
                backgroundColor: SketchColors.surface,
                valueColor: AlwaysStoppedAnimation<Color>(accentColor),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Friendly warm colored-pencil empty state card.
class SketchEmptyState extends StatelessWidget {
  final IconData icon;
  final Color color;
  final Color fillColor;
  final String message;
  final Widget? action;

  const SketchEmptyState({
    super.key,
    required this.icon,
    required this.color,
    required this.fillColor,
    required this.message,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SketchIconBadge(icon: icon, color: color, fillColor: fillColor, size: 54, iconSize: 26),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: SketchColors.muted, height: 1.55),
            ),
            if (action != null) ...[
              const SizedBox(height: 14),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}
