import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/file_storage_service.dart';
import '../../services/photo_crop_service.dart';
import '../../state/app_state.dart';
import '../../theme/sketch_theme.dart';
import '../../widgets/sketch_widgets.dart';
import 'photo_painters.dart';
import 'photo_shared.dart';

class PhotoCameraTab extends StatefulWidget {
  final AppState appState;
  final ValueChanged<int> onSwitchTab;

  const PhotoCameraTab({
    super.key,
    required this.appState,
    required this.onSwitchTab,
  });

  @override
  State<PhotoCameraTab> createState() => _PhotoCameraTabState();
}

class _PhotoCameraTabState extends State<PhotoCameraTab> with WidgetsBindingObserver {
  static const List<(String, String)> _ratioOptions = [
    ('full', '全屏'),
    ('4:3', '4:3'),
    ('16:9', '16:9'),
    ('1:1', '1:1'),
  ];

  bool _showRatioMenu = false;
  List<CameraDescription> _cameras = [];
  CameraController? _cameraController;
  int _selectedCameraIndex = 0;
  int _cameraSessionId = 0;
  bool _cameraInitializing = false;
  String? _cameraError;
  bool _capturing = false;
  bool _showShutterFlash = false;
  FlashMode _flashMode = FlashMode.off;
  Directory? _photosDir;
  Directory? _originalsDir;

  Offset? _focusUiPos;
  Timer? _focusTimer;
  double _minZoom = 1.0;
  double _maxZoom = 1.0;
  double _currentZoom = 1.0;
  double _baseZoom = 1.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_ensureDirs());
    _initCamera();
  }

  Future<void> _ensureDirs() async {
    _photosDir ??= await FileStorageService.ensurePhotosDir();
    _originalsDir ??= await FileStorageService.ensurePhotoOriginalsDir();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusTimer?.cancel();
    _disposeCamera(notify: false);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      if (_cameraController != null) {
        _disposeCamera();
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_cameraController == null && !_cameraInitializing) {
        _initCamera(cameraIndex: _selectedCameraIndex);
      }
    }
  }

  double? _resolveTargetAspectRatio(bool isLandscape) {
    return switch (widget.appState.cameraAspectRatio) {
      '4:3' => isLandscape ? (4 / 3) : (3 / 4),
      '16:9' => isLandscape ? (16 / 9) : (9 / 16),
      '1:1' => 1.0,
      _ => null,
    };
  }

  Rect _computeCropRect(Size area, double? targetRatio) {
    if (targetRatio == null || targetRatio <= 0 || area.width <= 0 || area.height <= 0) {
      return Offset.zero & area;
    }
    final areaRatio = area.width / area.height;
    double w = area.width;
    double h = area.height;
    if (areaRatio > targetRatio) {
      w = area.height * targetRatio;
    } else {
      h = area.width / targetRatio;
    }
    return Rect.fromCenter(
      center: Offset(area.width / 2, area.height / 2),
      width: w,
      height: h,
    );
  }

  String _ratioLabel(String key) {
    for (final (k, label) in _ratioOptions) {
      if (k == key) return label;
    }
    return '全屏';
  }

  Future<void> _disposeCamera({bool notify = true}) async {
    _cameraSessionId++;
    final ctrl = _cameraController;
    _cameraController = null;
    if (notify && mounted) {
      setState(() => _cameraInitializing = false);
    }
    if (ctrl != null) {
      try {
        if (_flashMode == FlashMode.torch) {
          await ctrl.setFlashMode(FlashMode.off);
        }
      } catch (_) {}
      try {
        await ctrl.dispose();
      } catch (_) {}
    }
  }

  Future<void> _initCamera({int? cameraIndex}) async {
    final session = ++_cameraSessionId;
    final prev = _cameraController;
    _cameraController = null;

    if (mounted) {
      setState(() {
        _cameraInitializing = true;
        _cameraError = null;
      });
    }

    if (prev != null) {
      try {
        await prev.dispose();
      } catch (_) {}
    }

    if (session != _cameraSessionId || !mounted) return;

    try {
      if (_cameras.isEmpty) {
        _cameras = await availableCameras();
      }
      if (session != _cameraSessionId || !mounted) return;

      if (_cameras.isEmpty) {
        setState(() {
          _cameraInitializing = false;
          _cameraError = '未检测到可用摄像头';
        });
        return;
      }

      int idx = cameraIndex ?? _selectedCameraIndex;
      if (cameraIndex == null) {
        final backIdx = _cameras.indexWhere((c) => c.lensDirection == CameraLensDirection.back);
        if (backIdx != -1) idx = backIdx;
      }
      idx = idx.clamp(0, _cameras.length - 1);
      _selectedCameraIndex = idx;

      final controller = CameraController(
        _cameras[idx],
        ResolutionPreset.veryHigh,
        enableAudio: false,
      );

      await controller.initialize();
      if (session != _cameraSessionId || !mounted) {
        await controller.dispose();
        return;
      }

      try {
        await controller.setJpegImageQuality(widget.appState.photoJpegQuality);
      } catch (_) {}

      try {
        if (await controller.isZeroShutterLagSupported()) {
          await controller.setZeroShutterLagEnabled(true);
        }
      } catch (_) {}

      if (_cameras[idx].lensDirection == CameraLensDirection.front && _flashMode != FlashMode.off) {
        _flashMode = FlashMode.off;
      }
      try {
        await controller.setFlashMode(_flashMode);
      } catch (_) {}

      try {
        _minZoom = await controller.getMinZoomLevel();
        _maxZoom = await controller.getMaxZoomLevel();
        if (_maxZoom < _minZoom) _maxZoom = _minZoom;
        _currentZoom = 1.0.clamp(_minZoom, _maxZoom);
      } catch (_) {
        _minZoom = 1.0;
        _maxZoom = 1.0;
        _currentZoom = 1.0;
      }

      if (session != _cameraSessionId || !mounted) {
        await controller.dispose();
        return;
      }

      setState(() {
        _cameraController = controller;
        _cameraInitializing = false;
        _cameraError = null;
      });
    } on CameraException catch (e) {
      if (session != _cameraSessionId || !mounted) return;
      String msg = '相机启动失败：${e.description ?? e.code}';
      if (e.code == 'CameraAccessDenied' ||
          e.code == 'CameraAccessDeniedWithoutPrompt' ||
          e.code == 'cameraPermission') {
        msg = '未获得相机权限，请在系统设置 -> 应用权限中允许相机访问后点击重试';
      }
      setState(() {
        _cameraInitializing = false;
        _cameraError = msg;
      });
    } catch (e) {
      if (session != _cameraSessionId || !mounted) return;
      setState(() {
        _cameraInitializing = false;
        _cameraError = '相机初始化异常：$e';
      });
    }
  }

  Future<void> _cycleFlashMode() async {
    final ctrl = _cameraController;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    if (_cameras.isNotEmpty &&
        _cameras[_selectedCameraIndex].lensDirection == CameraLensDirection.front) {
      showPhotoToast(context, '前置镜头不支持闪光灯');
      return;
    }
    const modes = [FlashMode.off, FlashMode.auto, FlashMode.always, FlashMode.torch];
    final nextIdx = (modes.indexOf(_flashMode) + 1) % modes.length;
    final nextMode = modes[nextIdx];
    try {
      await ctrl.setFlashMode(nextMode);
      if (!mounted) return;
      setState(() => _flashMode = nextMode);
      final label = switch (nextMode) {
        FlashMode.auto => '闪光灯：自动',
        FlashMode.always => '闪光灯：拍照闪光',
        FlashMode.torch => '闪光灯：常亮补光',
        _ => '闪光灯：已关闭',
      };
      showPhotoToast(context, label);
    } catch (_) {
      if (mounted) showPhotoToast(context, '当前镜头不支持该闪光模式');
    }
  }

  IconData _flashModeIcon() => switch (_flashMode) {
        FlashMode.auto => Icons.flash_auto,
        FlashMode.always => Icons.flash_on,
        FlashMode.torch => Icons.flashlight_on,
        _ => Icons.flash_off,
      };

  Future<void> _switchCamera() async {
    if (_cameras.length < 2 || _cameraInitializing) return;
    final nextIndex = (_selectedCameraIndex + 1) % _cameras.length;
    await _initCamera(cameraIndex: nextIndex);
  }

  Future<void> _resetZoom() async {
    final ctrl = _cameraController;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    final target = 1.0.clamp(_minZoom, _maxZoom);
    _currentZoom = target;
    try {
      await ctrl.setZoomLevel(target);
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _handleTapFocus(TapUpDetails details, BoxConstraints constraints) async {
    if (_showRatioMenu) {
      setState(() => _showRatioMenu = false);
    }
    final ctrl = _cameraController;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    final w = constraints.maxWidth;
    final h = constraints.maxHeight;
    if (w <= 0 || h <= 0) return;

    final local = details.localPosition;
    final normalized = Offset(
      (local.dx / w).clamp(0.0, 1.0),
      (local.dy / h).clamp(0.0, 1.0),
    );

    _focusTimer?.cancel();
    setState(() => _focusUiPos = local);
    _focusTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _focusUiPos = null);
    });

    try {
      await ctrl.setFocusPoint(normalized);
    } catch (_) {}
    try {
      await ctrl.setExposurePoint(normalized);
    } catch (_) {}
  }

  Future<void> _handleScaleUpdate(ScaleUpdateDetails details) async {
    final ctrl = _cameraController;
    if (ctrl == null || !ctrl.value.isInitialized || _maxZoom <= _minZoom) return;
    final target = (_baseZoom * details.scale).clamp(_minZoom, _maxZoom);
    if ((target - _currentZoom).abs() < 0.03) return;
    _currentZoom = target;
    try {
      await ctrl.setZoomLevel(target);
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _capturePhoto() async {
    if (_capturing) return;
    final ctrl = _cameraController;
    if (ctrl == null || !ctrl.value.isInitialized) {
      if (!_cameraInitializing) {
        _initCamera(cameraIndex: _selectedCameraIndex);
      }
      showPhotoToast(context, '相机尚未就绪，正在尝试启动...');
      return;
    }

    final isLandscape = MediaQuery.of(context).orientation == Orientation.landscape;
    final targetRatio = _resolveTargetAspectRatio(isLandscape);
    final shouldWatermark = widget.appState.watermarkEnabled;
    final snapshotTags = List<String>.from(widget.appState.selectedTags);
    final snapshotProject = widget.appState.activeProject;

    setState(() {
      _capturing = true;
      _showShutterFlash = true;
      _showRatioMenu = false;
    });
    HapticFeedback.lightImpact();

    Future.delayed(const Duration(milliseconds: 110), () {
      if (mounted) setState(() => _showShutterFlash = false);
    });

    try {
      final XFile rawFile = await ctrl.takePicture();
      await _ensureDirs();
      final ts = DateTime.now().millisecondsSinceEpoch;
      final destPath = '${_photosDir!.path}/photo_$ts.jpg';

      await moveCapturedFileFast(
        rawPath: rawFile.path,
        destPath: destPath,
      );

      // Keep a clean un-watermarked copy when watermarking so tag edits can re-burn cleanly.
      String? originalPath;
      if (shouldWatermark) {
        try {
          originalPath = '${_originalsDir!.path}/orig_$ts.jpg';
          await File(destPath).copy(originalPath);
        } catch (_) {
          originalPath = null;
        }
      }

      widget.appState.addPhoto(
        localPath: destPath,
        originalPath: originalPath,
        tagsOverride: snapshotTags,
      );
      final activeTags = snapshotTags.where((t) => t.trim().isNotEmpty).toList();
      if (mounted) {
        showPhotoToast(
          context,
          activeTags.isEmpty ? '已拍摄并归档' : '已拍摄归档 · ${activeTags.join(' / ')}',
        );
      }

      if (targetRatio != null || shouldWatermark) {
        unawaited(
          enqueuePhotoRenderJob(
            appState: widget.appState,
            sourcePath: originalPath ?? destPath,
            destPath: destPath,
            targetRatio: targetRatio,
            applyWatermark: shouldWatermark,
            tagsOverride: snapshotTags,
            projectOverride: snapshotProject,
            onCompleted: () {
              if (mounted) setState(() {});
            },
          ),
        );
      }
    } on CameraException catch (e) {
      if (mounted) showPhotoToast(context, '拍摄失败：${e.description ?? e.code}');
    } catch (e) {
      if (mounted) showPhotoToast(context, '拍摄失败：$e');
    } finally {
      if (mounted) {
        setState(() => _capturing = false);
      }
    }
  }

  Widget _buildLiveViewfinderContent(BoxConstraints constraints) {
    final ctrl = _cameraController;
    if (ctrl != null && ctrl.value.isInitialized) {
      final previewSize = ctrl.value.previewSize;
      final isLandscape = MediaQuery.of(context).orientation == Orientation.landscape;

      Widget previewWidget;
      if (previewSize != null) {
        previewWidget = FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(
            width: isLandscape ? previewSize.width : previewSize.height,
            height: isLandscape ? previewSize.height : previewSize.width,
            child: CameraPreview(ctrl),
          ),
        );
      } else {
        previewWidget = CameraPreview(ctrl);
      }

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) => _handleTapFocus(details, constraints),
        onScaleStart: (_) => _baseZoom = _currentZoom,
        onScaleUpdate: _handleScaleUpdate,
        child: previewWidget,
      );
    }

    if (_cameraInitializing) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            NestedSquareLoader(
              size: 36,
              outerColor: SketchColors.surface,
              innerColor: SketchColors.notes,
              strokeWidth: 2.4,
            ),
            SizedBox(height: 12),
            Text('正在启动摄像头...', style: TextStyle(color: Color(0xFFD6CEC2), fontSize: 12)),
          ],
        ),
      );
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.videocam_off_outlined, color: Color(0xFFB5AA9A), size: 42),
            const SizedBox(height: 10),
            Text(
              _cameraError ?? '相机未启动',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFFD6CEC2), fontSize: 13, height: 1.5),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: () => _initCamera(cameraIndex: _selectedCameraIndex),
              style: OutlinedButton.styleFrom(
                foregroundColor: SketchColors.surface,
                backgroundColor: SketchColors.darkPanel,
                side: const BorderSide(color: Color(0xFF6B6257)),
              ),
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('重试启动相机', style: TextStyle(fontSize: 13)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildViewfinderBox(bool isLandscape) {
    final st = widget.appState;
    final targetRatio = _resolveTargetAspectRatio(isLandscape);
    final wmLines = buildPhotoWatermarkLines(st);

    return Container(
      margin: isLandscape ? const EdgeInsets.fromLTRB(12, 4, 8, 12) : const EdgeInsets.fromLTRB(12, 4, 12, 10),
      decoration: BoxDecoration(
        color: SketchColors.darkPanel,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white12),
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final area = Size(constraints.maxWidth, constraints.maxHeight);
          final cropRect = _computeCropRect(area, targetRatio);
          final showCropGuide = targetRatio != null &&
              _cameraController != null &&
              _cameraController!.value.isInitialized;
          final watermarkLeft = (cropRect.left + 10).clamp(10.0, area.width);
          final watermarkBottom = (area.height - cropRect.bottom + 10).clamp(10.0, area.height);

          return Stack(
            fit: StackFit.expand,
            children: [
              _buildLiveViewfinderContent(constraints),

              if (showCropGuide)
                IgnorePointer(
                  child: CustomPaint(painter: CropFrameOverlayPainter(cropRect: cropRect)),
                ),

              if (st.gridEnabled)
                IgnorePointer(
                  child: CustomPaint(painter: ViewfinderGridPainter(rect: cropRect)),
                ),

              if (_focusUiPos != null)
                Positioned(
                  left: (_focusUiPos!.dx - 26).clamp(8.0, (area.width - 60).clamp(8.0, double.infinity)),
                  top: (_focusUiPos!.dy - 26).clamp(8.0, (area.height - 60).clamp(8.0, double.infinity)),
                  child: IgnorePointer(
                    child: Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: SketchColors.notes, width: 1.8),
                      ),
                    ),
                  ),
                ),

              Positioned(
                top: 10,
                left: 10,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!_showRatioMenu)
                      GestureDetector(
                        onTap: () => setState(() => _showRatioMenu = true),
                        child: Container(
                          height: 36,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: Colors.white24),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.aspect_ratio, size: 15, color: SketchColors.surface),
                              const SizedBox(width: 5),
                              Text(
                                _ratioLabel(st.cameraAspectRatio),
                                style: const TextStyle(color: SketchColors.surface, fontSize: 12, fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                        ),
                      )
                    else
                      Container(
                        height: 36,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: SketchColors.darkCanvas.withValues(alpha: 0.90),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: Colors.white24),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final (key, label) in _ratioOptions)
                              GestureDetector(
                                onTap: () {
                                  st.setCameraAspectRatio(key);
                                  setState(() => _showRatioMenu = false);
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: st.cameraAspectRatio == key ? SketchColors.surface : Colors.transparent,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    label,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: st.cameraAspectRatio == key ? SketchColors.darkCanvas : Colors.white70,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    if (!_showRatioMenu && (_currentZoom - 1.0).abs() > 0.05) ...[
                      const SizedBox(width: 6),
                      GestureDetector(
                        onTap: _resetZoom,
                        child: Container(
                          height: 36,
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: Colors.white24),
                          ),
                          child: Text(
                            '${_currentZoom.toStringAsFixed(1)}x ↺',
                            style: const TextStyle(color: SketchColors.surface, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              if (!_showRatioMenu)
                Positioned(
                  top: 10,
                  right: 10,
                  child: Row(
                    children: [
                      _glassIconBtn(
                        icon: _flashModeIcon(),
                        tooltip: '切换闪光灯模式',
                        active: _flashMode != FlashMode.off,
                        onTap: _cycleFlashMode,
                      ),
                      if (_cameras.length > 1) ...[
                        const SizedBox(width: 8),
                        _glassIconBtn(
                          icon: Icons.cameraswitch_outlined,
                          tooltip: '切换前后镜头',
                          active: false,
                          onTap: _switchCamera,
                        ),
                      ],
                      const SizedBox(width: 8),
                      _glassIconBtn(
                        icon: Icons.grid_3x3,
                        tooltip: '九宫格参考线',
                        active: st.gridEnabled,
                        onTap: st.toggleGrid,
                      ),
                      const SizedBox(width: 8),
                      _glassIconBtn(
                        icon: Icons.branding_watermark_outlined,
                        tooltip: '水印开关（实拍自动烧录）',
                        active: st.watermarkEnabled,
                        onTap: st.toggleWatermark,
                      ),
                    ],
                  ),
                ),

              // Tappable bottom-left live watermark preview for quick project switching
              if (st.watermarkEnabled && wmLines.isNotEmpty)
                Positioned(
                  left: watermarkLeft,
                  bottom: watermarkBottom,
                  right: 10,
                  child: Align(
                    alignment: Alignment.bottomLeft,
                    child: GestureDetector(
                      key: const ValueKey('watermark_project_switcher'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => showQuickProjectSwitcherSheet(context, st),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.white24),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (int i = 0; i < wmLines.length; i++)
                              Text(
                                wmLines[i],
                                style: TextStyle(
                                  color: i == 0 ? SketchColors.surface : Colors.white70,
                                  fontSize: i == 0 ? 11 : 10,
                                  fontWeight: i == 0 ? FontWeight.w600 : FontWeight.normal,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

              IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _showShutterFlash ? 0.55 : 0.0,
                  duration: const Duration(milliseconds: 100),
                  child: Container(color: SketchColors.surface),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTagSelectorBox({double maxHeight = 172}) {
    final st = widget.appState;
    final tpl = st.currentTags;
    if (tpl == null) {
      return GestureDetector(
        onTap: () => widget.onSwitchTab(2),
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 12),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color: SketchColors.darkPanel,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white12),
          ),
          child: const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.sell_outlined, size: 16, color: Color(0xFFD6CEC2)),
              SizedBox(width: 8),
              Text('暂无标签模板，点击前往「标签」新建或导入', style: TextStyle(color: Color(0xFFD6CEC2), fontSize: 12)),
            ],
          ),
        ),
      );
    }
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: SketchColors.darkPanel,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white12),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (int lvl = 0; lvl < tpl.levelCount; lvl++)
                Builder(
                  builder: (_) {
                    final levelItem = tpl.levelItems[lvl];
                    final opts = tpl.getOptionsForLevel(lvl, st.selectedTags);
                    final selectedVal = lvl < st.selectedTags.length ? st.selectedTags[lvl] : '';
                    final missingParent = tpl.missingParentLevelName(lvl, st.selectedTags);

                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 56,
                            child: Text(
                              levelItem.name,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Color(0xFFB5AA9A), fontSize: 12),
                            ),
                          ),
                          Expanded(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  for (final opt in opts)
                                    GestureDetector(
                                      onTap: () => st.selectTag(lvl, opt),
                                      onLongPress: () => showTagActionSheet(context, st, lvl, opt),
                                      child: Container(
                                        constraints: const BoxConstraints(minHeight: 30),
                                        alignment: Alignment.center,
                                        margin: const EdgeInsets.only(right: 6),
                                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                                        decoration: BoxDecoration(
                                          color: selectedVal == opt
                                              ? SketchColors.photo.withValues(alpha: 0.42)
                                              : Colors.transparent,
                                          borderRadius: BorderRadius.circular(8),
                                          border: selectedVal == opt
                                              ? Border.all(color: SketchColors.photoSoft.withValues(alpha: 0.7))
                                              : null,
                                        ),
                                        child: Text(
                                          opt,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: selectedVal == opt ? SketchColors.surface : const Color(0xFFD6CEC2),
                                            fontWeight: selectedVal == opt ? FontWeight.w700 : FontWeight.normal,
                                          ),
                                        ),
                                      ),
                                    ),
                                  GestureDetector(
                                    onTap: () => showAddTagDialog(context, st, lvl),
                                    child: Container(
                                      height: 30,
                                      padding: EdgeInsets.symmetric(horizontal: opts.isEmpty ? 10 : 7),
                                      decoration: BoxDecoration(
                                        color: Colors.white12,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.add, size: 15, color: SketchColors.surface),
                                          if (opts.isEmpty) ...[
                                            const SizedBox(width: 4),
                                            Text(
                                              missingParent != null ? '先选$missingParent' : '添加',
                                              style: const TextStyle(fontSize: 11, color: Color(0xFFD6CEC2)),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text(
                  '长按标签可重命名或删除 · 点左下水印切换项目',
                  style: TextStyle(fontSize: 10, color: Color(0xFF948A7E)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildShutterBar() {
    final projectPhotos = widget.appState.currentProjectPhotos;
    final latestPhotoPath = projectPhotos.isNotEmpty ? projectPhotos.first.localPath : null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 10, 28, 14),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          InkWell(
            onTap: () => widget.onSwitchTab(1),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: SketchColors.darkPanel,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white24),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (latestPhotoPath != null)
                    Image.file(
                      File(latestPhotoPath),
                      fit: BoxFit.cover,
                      cacheWidth: 180,
                      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                    ),
                  Container(
                    color: latestPhotoPath != null ? Colors.black38 : Colors.transparent,
                    alignment: Alignment.center,
                    child: Text(
                      '${projectPhotos.length}',
                      style: const TextStyle(color: SketchColors.surface, fontSize: 14, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
          GestureDetector(
            onTap: _capturing ? null : _capturePhoto,
            child: AnimatedScale(
              scale: _capturing ? 0.92 : 1.0,
              duration: const Duration(milliseconds: 90),
              child: Container(
                width: 68,
                height: 68,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: SketchColors.surface, width: 2.5),
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _capturing ? SketchColors.photoSoft : SketchColors.surface,
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '导出归档',
            onPressed: () => widget.onSwitchTab(3),
            style: IconButton.styleFrom(
              minimumSize: const Size(48, 48),
              backgroundColor: SketchColors.darkPanel,
              foregroundColor: SketchColors.surface,
              side: const BorderSide(color: Colors.white24),
            ),
            icon: const Icon(Icons.download_outlined),
          ),
        ],
      ),
    );
  }

  Widget _glassIconBtn({
    required IconData icon,
    required String tooltip,
    required bool active,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: active ? SketchColors.surface : Colors.black54,
            shape: BoxShape.circle,
            border: Border.all(color: active ? SketchColors.surface : Colors.white24),
          ),
          child: Icon(icon, size: 19, color: active ? SketchColors.darkCanvas : SketchColors.surface),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isLandscape = MediaQuery.of(context).orientation == Orientation.landscape;
    if (isLandscape) {
      return SafeArea(
        top: false,
        child: Row(
          children: [
            Expanded(flex: 3, child: _buildViewfinderBox(true)),
            SizedBox(
              width: 270,
              child: Column(
                children: [
                  Expanded(child: Center(child: _buildTagSelectorBox(maxHeight: 220))),
                  _buildShutterBar(),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return SafeArea(
      top: false,
      child: Column(
        children: [
          Expanded(child: _buildViewfinderBox(false)),
          _buildTagSelectorBox(),
          _buildShutterBar(),
        ],
      ),
    );
  }
}
