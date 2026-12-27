import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/file_storage_service.dart';
import '../state/app_state.dart';
import '../theme/sketch_theme.dart';
import '../widgets/sketch_widgets.dart';

class _DrawStroke {
  final String tool; // pen | arrow | rect | circle
  final Color color;
  final List<Offset> points;

  _DrawStroke({required this.tool, required this.color, required this.points});
}

class _StampCallout {
  final String text;
  final Color color;
  final Offset pos; // normalized 0..1

  const _StampCallout({required this.text, required this.color, required this.pos});
}

/// Hand-drawn colored-pencil photo annotation canvas (Future Vision).
class PhotoAnnotateScreen extends StatefulWidget {
  final AppState appState;
  final PhotoItem photo;

  const PhotoAnnotateScreen({
    super.key,
    required this.appState,
    required this.photo,
  });

  @override
  State<PhotoAnnotateScreen> createState() => _PhotoAnnotateScreenState();
}

class _PhotoAnnotateScreenState extends State<PhotoAnnotateScreen> {
  String _tool = 'arrow';
  Color _color = SketchColors.danger;
  final List<_DrawStroke> _strokes = [];
  final List<_StampCallout> _stamps = [];
  _DrawStroke? _activeStroke;
  bool _saving = false;
  String? _pendingStamp;

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Future<void> _saveAnnotatedPhoto() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      const double outW = 960;
      const double outH = 720;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, outW, outH));

      // Draw photo background if local file exists, otherwise warm sketchbook fallback card
      bool drewImage = false;
      if (widget.photo.localPath != null && File(widget.photo.localPath!).existsSync()) {
        try {
          final bytes = await File(widget.photo.localPath!).readAsBytes();
          final codec = await ui.instantiateImageCodec(bytes);
          final frame = await codec.getNextFrame();
          final img = frame.image;
          final src = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
          canvas.drawImageRect(img, src, const Rect.fromLTWH(0, 0, outW, outH), Paint());
          img.dispose();
          drewImage = true;
        } catch (_) {}
      }
      if (!drewImage) {
        canvas.drawRect(const Rect.fromLTWH(0, 0, outW, outH), Paint()..color = SketchColors.paper);
        final linePaint = Paint()..color = SketchColors.softLine..strokeWidth = 1.5;
        for (double y = 36; y < outH; y += 36) {
          canvas.drawLine(Offset(0, y), Offset(outW, y), linePaint);
        }
        final tp = TextPainter(
          text: TextSpan(
            text: widget.photo.nonEmptyTags.isEmpty ? '现场照片标注底稿' : widget.photo.nonEmptyTags.join(' / '),
            style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700, color: SketchColors.muted),
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: outW - 80);
        tp.paint(canvas, const Offset(40, 40));
      }

      final painter = _AnnotationCanvasPainter(strokes: _strokes, stamps: _stamps);
      painter.paint(canvas, const Size(outW, outH));

      final picture = recorder.endRecording();
      final rendered = await picture.toImage(outW.toInt(), outH.toInt());
      final byteData = await rendered.toByteData(format: ui.ImageByteFormat.png);
      rendered.dispose();
      if (byteData == null) throw Exception('渲染标注图像失败');

      final dir = await FileStorageService.ensurePhotosDir();
      final outPath = '${dir.path}/annotated_${DateTime.now().millisecondsSinceEpoch}.png';
      await File(outPath).writeAsBytes(byteData.buffer.asUint8List(), flush: true);

      final baseTags = List<String>.from(widget.photo.tags);
      if (baseTags.isEmpty) {
        baseTags.add('彩铅标注');
      } else {
        baseTags[baseTags.length - 1] = '${baseTags.last}_标注';
      }
      widget.appState.addPhoto(localPath: outPath, tagsOverride: baseTags);
      if (mounted) {
        _toast('已保存标注副本至当前项目归档');
        Navigator.pop(context);
      }
    } catch (e) {
      _toast('保存标注失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasFile = widget.photo.localPath != null && File(widget.photo.localPath!).existsSync();
    return Scaffold(
      appBar: AppBar(
        title: const Text('彩铅标注工坊', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        actions: [
          IconButton(
            tooltip: '撤销',
            icon: const Icon(Icons.undo_rounded),
            onPressed: (_strokes.isEmpty && _stamps.isEmpty)
                ? null
                : () => setState(() {
                      if (_stamps.isNotEmpty) {
                        _stamps.removeLast();
                      } else if (_strokes.isNotEmpty) {
                        _strokes.removeLast();
                      }
                    }),
          ),
          TextButton.icon(
            onPressed: _saving ? null : _saveAnnotatedPhoto,
            icon: _saving ? const NestedSquareLoader(size: 16, strokeWidth: 1.8) : const Icon(Icons.save_outlined, size: 18),
            label: const Text('另存归档'),
          ),
        ],
      ),
      body: SketchPaperBackground(
        style: widget.appState.paperStyle,
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: SketchCard(
                  padding: const EdgeInsets.all(8),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final size = Size(constraints.maxWidth, constraints.maxHeight);
                      return GestureDetector(
                        onTapUp: (details) {
                          if (_pendingStamp == null) return;
                          setState(() {
                            _stamps.add(
                              _StampCallout(
                                text: _pendingStamp!,
                                color: _color,
                                pos: Offset(
                                  (details.localPosition.dx / size.width).clamp(0.08, 0.92),
                                  (details.localPosition.dy / size.height).clamp(0.08, 0.92),
                                ),
                              ),
                            );
                            _pendingStamp = null;
                          });
                        },
                        onPanStart: (details) {
                          if (_pendingStamp != null) return;
                          final norm = Offset(
                            (details.localPosition.dx / size.width).clamp(0.0, 1.0),
                            (details.localPosition.dy / size.height).clamp(0.0, 1.0),
                          );
                          setState(() {
                            _activeStroke = _DrawStroke(tool: _tool, color: _color, points: [norm]);
                            _strokes.add(_activeStroke!);
                          });
                        },
                        onPanUpdate: (details) {
                          if (_activeStroke == null) return;
                          final norm = Offset(
                            (details.localPosition.dx / size.width).clamp(0.0, 1.0),
                            (details.localPosition.dy / size.height).clamp(0.0, 1.0),
                          );
                          setState(() {
                            if (_activeStroke!.tool == 'pen') {
                              _activeStroke!.points.add(norm);
                            } else if (_activeStroke!.points.length == 1) {
                              _activeStroke!.points.add(norm);
                            } else {
                              _activeStroke!.points[1] = norm;
                            }
                          });
                        },
                        onPanEnd: (_) => _activeStroke = null,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (hasFile)
                                Image.file(File(widget.photo.localPath!), fit: BoxFit.contain)
                              else
                                Container(
                                  color: SketchColors.paper,
                                  child: Center(
                                    child: Text(
                                      widget.photo.nonEmptyTags.isEmpty
                                          ? '无原图文件 · 可在暖米底稿演示彩铅标注'
                                          : widget.photo.nonEmptyTags.join(' / '),
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(color: SketchColors.muted, fontSize: 13, fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                ),
                              CustomPaint(painter: _AnnotationCanvasPainter(strokes: _strokes, stamps: _stamps)),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
              decoration: const BoxDecoration(
                color: SketchColors.surface,
                border: Border(top: BorderSide(color: SketchColors.stroke, width: 1.4)),
              ),
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final (id, label, icon) in const [
                            ('arrow', '箭头', Icons.north_east_rounded),
                            ('rect', '方框', Icons.crop_square_rounded),
                            ('circle', '圆圈', Icons.circle_outlined),
                            ('pen', '画笔', Icons.draw_outlined),
                          ])
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                avatar: Icon(icon, size: 15, color: _tool == id && _pendingStamp == null ? Colors.white : SketchColors.ink),
                                label: Text(
                                  label,
                                  style: TextStyle(fontSize: 11.5, color: _tool == id && _pendingStamp == null ? Colors.white : SketchColors.ink),
                                ),
                                selected: _tool == id && _pendingStamp == null,
                                selectedColor: SketchColors.ink,
                                showCheckmark: false,
                                onSelected: (_) => setState(() {
                                  _tool = id;
                                  _pendingStamp = null;
                                }),
                              ),
                            ),
                          for (final c in const [SketchColors.danger, SketchColors.notes, SketchColors.lan, SketchColors.photo])
                            Padding(
                              padding: const EdgeInsets.only(left: 6),
                              child: GestureDetector(
                                onTap: () => setState(() => _color = c),
                                child: Container(
                                  width: 24,
                                  height: 24,
                                  decoration: BoxDecoration(
                                    color: c,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: _color == c ? SketchColors.ink : Colors.white,
                                      width: _color == c ? 2.5 : 1.5,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          const Text('印章：', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: SketchColors.muted)),
                          for (final s in const ['待整改', '接线松动', '缺标签', '合格 ✓'])
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ActionChip(
                                label: Text(s, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
                                backgroundColor: _pendingStamp == s ? SketchColors.notesSoft : SketchColors.paper,
                                onPressed: () {
                                  setState(() => _pendingStamp = s);
                                  _toast('轻点画布盖上「$s」印章');
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AnnotationCanvasPainter extends CustomPainter {
  final List<_DrawStroke> strokes;
  final List<_StampCallout> stamps;

  const _AnnotationCanvasPainter({required this.strokes, required this.stamps});

  @override
  void paint(Canvas canvas, Size size) {
    for (final s in strokes) {
      if (s.points.isEmpty) continue;
      final paint = Paint()
        ..color = s.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      final pts = s.points.map((p) => Offset(p.dx * size.width, p.dy * size.height)).toList();
      if (s.tool == 'pen') {
        final path = Path()..moveTo(pts.first.dx, pts.first.dy);
        for (int i = 1; i < pts.length; i++) {
          path.lineTo(pts[i].dx, pts[i].dy);
        }
        canvas.drawPath(path, paint);
      } else if (pts.length >= 2) {
        final a = pts.first;
        final b = pts.last;
        if (s.tool == 'rect') {
          canvas.drawRect(Rect.fromPoints(a, b), paint);
        } else if (s.tool == 'circle') {
          canvas.drawOval(Rect.fromPoints(a, b), paint);
        } else if (s.tool == 'arrow') {
          canvas.drawLine(a, b, paint);
          final dir = b - a;
          final len = dir.distance;
          if (len > 8) {
            final u = dir / len;
            final perp = Offset(-u.dy, u.dx);
            canvas.drawLine(b, b - u * 14 + perp * 7, paint);
            canvas.drawLine(b, b - u * 14 - perp * 7, paint);
          }
        }
      }
    }

    for (final stamp in stamps) {
      final center = Offset(stamp.pos.dx * size.width, stamp.pos.dy * size.height);
      final tp = TextPainter(
        text: TextSpan(
          text: stamp.text,
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: stamp.color),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final rect = RRect.fromRectAndRadius(
        Rect.fromCenter(center: center, width: tp.width + 18, height: tp.height + 10),
        const Radius.circular(8),
      );
      canvas.drawRRect(rect, Paint()..color = SketchColors.surface.withValues(alpha: 0.92));
      canvas.drawRRect(rect, Paint()..color = stamp.color..style = PaintingStyle.stroke..strokeWidth = 2.0);
      tp.paint(canvas, Offset(center.dx - tp.width / 2, center.dy - tp.height / 2));
    }
  }

  @override
  bool shouldRepaint(covariant _AnnotationCanvasPainter oldDelegate) => true;
}
