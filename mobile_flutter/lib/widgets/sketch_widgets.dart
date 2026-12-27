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

/// Warm sketchbook paper textures available in v2.0-vision.
enum SketchPaperStyle {
  lined('横线素描纸'),
  grid('工程方格纸'),
  dots('手账点阵纸');

  final String label;
  const SketchPaperStyle(this.label);

  static SketchPaperStyle fromName(String? raw) {
    for (final s in SketchPaperStyle.values) {
      if (s.name == raw) return s;
    }
    return SketchPaperStyle.lined;
  }
}

/// Subtle warm sketchbook ruled-paper backdrop (Theme A signature texture).
class SketchPaperBackground extends StatelessWidget {
  final Widget child;
  final double lineSpacing;
  final SketchPaperStyle style;

  const SketchPaperBackground({
    super.key,
    required this.child,
    this.lineSpacing = 28,
    this.style = SketchPaperStyle.lined,
  });

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: SketchColors.paper,
      child: CustomPaint(
        painter: _SketchPaperPainter(lineSpacing: lineSpacing, style: style),
        child: child,
      ),
    );
  }
}

class _SketchPaperPainter extends CustomPainter {
  final double lineSpacing;
  final SketchPaperStyle style;

  const _SketchPaperPainter({required this.lineSpacing, required this.style});

  @override
  void paint(Canvas canvas, Size size) {
    switch (style) {
      case SketchPaperStyle.lined:
        final linePaint = Paint()
          ..color = SketchColors.softLine.withValues(alpha: 0.45)
          ..strokeWidth = 0.8;
        for (double y = lineSpacing; y < size.height; y += lineSpacing) {
          canvas.drawLine(Offset(0, y), Offset(size.width, y), linePaint);
        }
        break;
      case SketchPaperStyle.grid:
        final step = lineSpacing * 0.85;
        final minor = Paint()
          ..color = SketchColors.softLine.withValues(alpha: 0.34)
          ..strokeWidth = 0.65;
        final major = Paint()
          ..color = SketchColors.softLine.withValues(alpha: 0.65)
          ..strokeWidth = 1.0;
        int col = 0;
        for (double x = 0; x < size.width; x += step) {
          canvas.drawLine(Offset(x, 0), Offset(x, size.height), col % 4 == 0 ? major : minor);
          col++;
        }
        int row = 0;
        for (double y = 0; y < size.height; y += step) {
          canvas.drawLine(Offset(0, y), Offset(size.width, y), row % 4 == 0 ? major : minor);
          row++;
        }
        break;
      case SketchPaperStyle.dots:
        final step = lineSpacing * 0.78;
        final dotPaint = Paint()
          ..color = SketchColors.muted.withValues(alpha: 0.22)
          ..style = PaintingStyle.fill;
        for (double y = step / 2; y < size.height; y += step) {
          for (double x = step / 2; x < size.width; x += step) {
            canvas.drawCircle(Offset(x, y), 1.15, dotPaint);
          }
        }
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _SketchPaperPainter oldDelegate) =>
      oldDelegate.lineSpacing != lineSpacing || oldDelegate.style != style;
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
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: SketchColors.paper,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: SketchColors.stroke, width: 1.4),
        boxShadow: const [
          BoxShadow(color: SketchColors.shadow, offset: Offset(2, 2), blurRadius: 0),
        ],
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

/// Hand-sketched circular colored-pencil progress ring with centered value & subtitle.
class SketchProgressRing extends StatelessWidget {
  final double progress; // 0.0 .. 1.0
  final double size;
  final double strokeWidth;
  final Color color;
  final Color trackColor;
  final String? valueText;
  final String? subtitle;

  const SketchProgressRing({
    super.key,
    required this.progress,
    this.size = 92,
    this.strokeWidth = 9,
    this.color = SketchColors.inspect,
    this.trackColor = SketchColors.softLine,
    this.valueText,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final clamped = progress.clamp(0.0, 1.0);
    final label = valueText ?? '${(clamped * 100).round()}%';
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _SketchProgressRingPainter(
          progress: clamped,
          strokeWidth: strokeWidth,
          color: color,
          trackColor: trackColor,
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: size * 0.22,
                  fontWeight: FontWeight.w800,
                  fontFamily: 'monospace',
                  color: SketchColors.ink,
                ),
              ),
              if (subtitle != null && subtitle!.isNotEmpty)
                Text(
                  subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: (size * 0.115).clamp(9.0, 12.0),
                    fontWeight: FontWeight.w600,
                    color: SketchColors.muted,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SketchProgressRingPainter extends CustomPainter {
  final double progress;
  final double strokeWidth;
  final Color color;
  final Color trackColor;

  const _SketchProgressRingPainter({
    required this.progress,
    required this.strokeWidth,
    required this.color,
    required this.trackColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - strokeWidth - 4) / 2;
    if (radius <= 0) return;

    // Subtle outer graphite ring for sketchbook feel
    canvas.drawCircle(
      center,
      radius + strokeWidth * 0.56,
      Paint()
        ..color = SketchColors.stroke.withValues(alpha: 0.22)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, radius, trackPaint);

    if (progress > 0) {
      final arcPaint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        math.pi * 2 * progress,
        false,
        arcPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SketchProgressRingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.strokeWidth != strokeWidth;
}

/// Compact colored-pencil status or tag pill badge with optional leading icon.
class SketchPillBadge extends StatelessWidget {
  final String label;
  final Color color;
  final Color fillColor;
  final IconData? icon;
  final bool monospace;

  const SketchPillBadge({
    super.key,
    required this.label,
    this.color = SketchColors.lan,
    this.fillColor = SketchColors.lanSoft,
    this.icon,
    this.monospace = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: fillColor,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.65), width: 1.1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12.5, color: color),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                fontFamily: monospace ? 'monospace' : null,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Colored square bullet + bold section title + optional trailing action widget.
class SketchSectionTitle extends StatelessWidget {
  final String title;
  final Color color;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  const SketchSectionTitle({
    super.key,
    required this.title,
    required this.color,
    this.trailing,
    this.padding = const EdgeInsets.only(left: 2, bottom: 8),
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: SketchColors.muted),
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

