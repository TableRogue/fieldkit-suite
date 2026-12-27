import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams;

import '../models/models.dart';
import '../services/export_service.dart';
import '../services/file_storage_service.dart';
import '../services/lan_service.dart';
import '../services/photo_crop_service.dart';
import '../state/app_state.dart';
import '../theme/sketch_theme.dart';
import '../widgets/sketch_widgets.dart';
import 'lan_screen.dart';
import 'photo_annotate_screen.dart';

class PhotoModuleScreen extends StatefulWidget {
  final AppState appState;
  final int initialTab; // 0: 拍摄, 1: 归档, 2: 标签, 3: 导出

  const PhotoModuleScreen({super.key, required this.appState, this.initialTab = 0});

  @override
  State<PhotoModuleScreen> createState() => _PhotoModuleScreenState();
}

class _PhotoModuleScreenState extends State<PhotoModuleScreen> with WidgetsBindingObserver {
  static const List<(String, String)> _ratioOptions = [
    ('full', '全屏'),
    ('4:3', '4:3'),
    ('16:9', '16:9'),
    ('1:1', '1:1'),
  ];

  // Track background crop/watermark jobs across screen re-entries so Export always waits cleanly.
  static final Set<Future<void>> _globalPendingPhotoJobs = {};

  late int _subTab = widget.initialTab;
  final ExportService _exportService = ExportService();
  final LanService _lanService = LanService();
  bool _nestedExport = true;
  bool _exporting = false;
  double? _exportProgress;
  String? _exportStatus;
  bool _importingGallery = false;
  String? _importGalleryStatus;
  bool _sendingSinglePhoto = false;
  bool _showRatioMenu = false;

  // Archive view state
  final TextEditingController _archiveSearchCtrl = TextEditingController();
  String _archiveSearch = '';
  String _archiveViewMode = 'list'; // 'list' | 'grid' | 'tree'
  bool _multiSelectMode = false;
  final Set<String> _selectedPhotoIds = {};

  // In-app live camera state
  List<CameraDescription> _cameras = [];
  CameraController? _cameraController;
  int _selectedCameraIndex = 0;
  int _cameraSessionId = 0;
  bool _cameraInitializing = false;
  bool _cameraPaused = false;
  String? _cameraError;
  bool _capturing = false;
  bool _showShutterFlash = false;
  FlashMode _flashMode = FlashMode.off;
  Directory? _photosDir;

  // Focus & zoom state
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
    unawaited(_ensurePhotosDir());
    if (_subTab == 0) {
      _initCamera();
    }
  }

  Future<Directory> _ensurePhotosDir() async {
    if (_photosDir != null) return _photosDir!;
    _photosDir = await FileStorageService.ensurePhotosDir();
    return _photosDir!;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusTimer?.cancel();
    _archiveSearchCtrl.dispose();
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
      if (_subTab == 0 && _cameraController == null && !_cameraInitializing) {
        _initCamera(cameraIndex: _selectedCameraIndex);
      }
    }
  }

  void _selectSubTab(int idx) {
    if (_subTab == idx) return;
    final leavingCamera = _subTab == 0 && idx != 0;
    final enteringCamera = _subTab != 0 && idx == 0;
    setState(() {
      _subTab = idx;
      _showRatioMenu = false;
      if (idx != 1) {
        _multiSelectMode = false;
        _selectedPhotoIds.clear();
      }
    });
    if (leavingCamera) {
      _pauseCameraPreview();
    } else if (enteringCamera) {
      if (_cameraController != null && _cameraController!.value.isInitialized) {
        _resumeCameraPreview();
      } else {
        _initCamera(cameraIndex: _selectedCameraIndex);
      }
    }
  }

  Future<void> _pauseCameraPreview() async {
    final ctrl = _cameraController;
    if (ctrl == null || !ctrl.value.isInitialized || _cameraPaused) return;
    _cameraPaused = true;
    try {
      if (_flashMode == FlashMode.torch) {
        await ctrl.setFlashMode(FlashMode.off);
      }
      await ctrl.pausePreview();
    } catch (_) {}
  }

  Future<void> _resumeCameraPreview() async {
    final ctrl = _cameraController;
    if (ctrl == null || !ctrl.value.isInitialized) {
      _cameraPaused = false;
      await _initCamera(cameraIndex: _selectedCameraIndex);
      return;
    }
    try {
      if (_cameraPaused) {
        await ctrl.resumePreview();
        _cameraPaused = false;
      }
      if (_flashMode == FlashMode.torch) {
        await ctrl.setFlashMode(FlashMode.torch);
      }
      if (mounted) setState(() {});
    } catch (_) {
      _cameraPaused = false;
      await _initCamera(cameraIndex: _selectedCameraIndex);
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
    _cameraPaused = false;
    final ctrl = _cameraController;
    _cameraController = null;
    if (notify && mounted) {
      setState(() {
        _cameraInitializing = false;
      });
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
    _cameraPaused = false;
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
      _toast('前置镜头不支持闪光灯');
      return;
    }
    const modes = [FlashMode.off, FlashMode.auto, FlashMode.always, FlashMode.torch];
    final nextIdx = (modes.indexOf(_flashMode) + 1) % modes.length;
    final nextMode = modes[nextIdx];
    try {
      await ctrl.setFlashMode(nextMode);
      if (mounted) setState(() => _flashMode = nextMode);
      final label = switch (nextMode) {
        FlashMode.auto => '闪光灯：自动',
        FlashMode.always => '闪光灯：拍照闪光',
        FlashMode.torch => '闪光灯：常亮补光',
        _ => '闪光灯：已关闭',
      };
      _toast(label);
    } catch (_) {
      _toast('当前镜头不支持该闪光模式');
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

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(msg), duration: const Duration(milliseconds: 1600)),
      );
  }

  List<String> _buildWatermarkLines({List<String>? tagsOverride, DateTime? time}) {
    final st = widget.appState;
    final now = time ?? DateTime.now();
    final tags = (tagsOverride ?? st.selectedTags).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    final lines = <String>[];
    if (tags.isNotEmpty) {
      lines.add(tags.join(' · '));
    }
    final dateStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} '
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    lines.add(st.watermarkShowTime ? '${st.activeProject} · $dateStr' : st.activeProject);
    if (st.watermarkCustomText.trim().isNotEmpty) {
      lines.add(st.watermarkCustomText.trim());
    }
    return lines;
  }

  Future<void> _enqueuePhotoProcessing({
    required String filePath,
    double? targetRatio,
    required bool applyWatermark,
    List<String>? tagsOverride,
  }) async {
    WatermarkOverlayData? overlay;
    List<String>? wmLines;
    if (applyWatermark) {
      wmLines = _buildWatermarkLines(tagsOverride: tagsOverride);
      try {
        overlay = await renderWatermarkBadgeRgba(lines: wmLines);
      } catch (_) {}
    }

    if (targetRatio == null && overlay == null && wmLines == null) return;

    late final Future<void> job;
    job = processPhotoInPlaceInIsolate(
      filePath: filePath,
      targetAspectRatio: targetRatio,
      watermarkOverlay: overlay,
      fallbackWatermarkLines: wmLines,
      jpegQuality: widget.appState.photoJpegQuality,
    ).then((updated) async {
      if (updated) {
        await FileImage(File(filePath)).evict();
        if (mounted) setState(() {});
      }
    }).catchError((_) {}).whenComplete(() {
      _globalPendingPhotoJobs.remove(job);
    });
    _globalPendingPhotoJobs.add(job);
  }

  Future<void> _capturePhoto() async {
    if (_capturing) return;
    final ctrl = _cameraController;
    if (ctrl == null || !ctrl.value.isInitialized) {
      if (!_cameraInitializing) {
        _initCamera(cameraIndex: _selectedCameraIndex);
      }
      _toast('相机尚未就绪，正在尝试启动...');
      return;
    }

    final isLandscape = MediaQuery.of(context).orientation == Orientation.landscape;
    final targetRatio = _resolveTargetAspectRatio(isLandscape);
    final shouldWatermark = widget.appState.watermarkEnabled;
    final snapshotTags = List<String>.from(widget.appState.selectedTags);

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
      final photosDir = await _ensurePhotosDir();
      final destPath = '${photosDir.path}/photo_${DateTime.now().millisecondsSinceEpoch}.jpg';

      await moveCapturedFileFast(
        rawPath: rawFile.path,
        destPath: destPath,
      );

      widget.appState.addPhoto(localPath: destPath, tagsOverride: snapshotTags);
      final activeTags = snapshotTags.where((t) => t.trim().isNotEmpty).toList();
      _toast(activeTags.isEmpty ? '已拍摄并归档' : '已拍摄归档 · ${activeTags.join(' / ')}');

      if (targetRatio != null || shouldWatermark) {
        unawaited(
          _enqueuePhotoProcessing(
            filePath: destPath,
            targetRatio: targetRatio,
            applyWatermark: shouldWatermark,
            tagsOverride: snapshotTags,
          ),
        );
      }
    } on CameraException catch (e) {
      _toast('拍摄失败：${e.description ?? e.code}');
    } catch (e) {
      _toast('拍摄失败：$e');
    } finally {
      if (mounted) {
        setState(() => _capturing = false);
      }
    }
  }

  Future<void> _importGalleryPhotos() async {
    if (_importingGallery) return;
    final pickedList = await FilePicker.pickFiles(type: FileType.image);
    if (pickedList.isEmpty) return;

    setState(() {
      _importingGallery = true;
      _importGalleryStatus = '正在导入 ${pickedList.length} 张相册照片...';
    });

    int imported = 0;
    final snapshotTags = List<String>.from(widget.appState.selectedTags);
    final shouldWatermark = widget.appState.watermarkEnabled;
    try {
      for (int i = 0; i < pickedList.length; i++) {
        final picked = pickedList[i];
        if (picked.path == null) continue;
        final src = File(picked.path!);
        if (!await src.exists()) continue;
        if (mounted) {
          setState(() => _importGalleryStatus = '正在导入 (${i + 1}/${pickedList.length})...');
        }
        final dst = await FileStorageService.copyToPhotosStorage(src);
        widget.appState.addPhoto(localPath: dst.path, tagsOverride: snapshotTags);
        if (shouldWatermark) {
          unawaited(
            _enqueuePhotoProcessing(
              filePath: dst.path,
              applyWatermark: true,
              tagsOverride: snapshotTags,
            ),
          );
        }
        imported++;
      }
      if (imported > 0) {
        _toast('已从相册导入 $imported 张照片并归档');
      }
    } finally {
      if (mounted) {
        setState(() {
          _importingGallery = false;
          _importGalleryStatus = null;
        });
      }
    }
  }

  Future<void> _showQuickProjectSwitcher() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: SketchColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('快速切换当前项目', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: SketchColors.ink)),
              const SizedBox(height: 8),
              for (final p in widget.appState.projects)
                ListTile(
                  dense: true,
                  title: Text(p, overflow: TextOverflow.ellipsis),
                  subtitle: Text('归档 ${widget.appState.photosForProject(p).length} 张', style: const TextStyle(color: SketchColors.muted)),
                  trailing: p == widget.appState.activeProject ? const Icon(Icons.check, size: 18, color: SketchColors.photo) : null,
                  onTap: () {
                    widget.appState.switchProject(p);
                    Navigator.pop(ctx);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showAddTagDialog(int level) async {
    final tpl = widget.appState.currentTags;
    if (tpl == null || level < 0 || level >= tpl.levelCount) {
      _toast('请先新建或导入标签模板');
      return;
    }
    final item = tpl.levelItems[level];
    final missingParent = tpl.missingParentLevelName(level, widget.appState.selectedTags);
    if (missingParent != null) {
      _toast('请先添加并选择上级「$missingParent」');
      return;
    }

    final ancestorPath = (!item.shared && level > 0)
        ? tpl.resolveAncestorPath(level, widget.appState.selectedTags)
        : null;
    final title = (ancestorPath != null && ancestorPath.isNotEmpty)
        ? '在「${ancestorPath.join(' / ')}」下新增「${item.name}」'
        : '新增「${item.name}」';

    final ctrl = TextEditingController();
    final val = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(ctx, v),
          decoration: const InputDecoration(
            hintText: '输入标签名（支持逗号批量添加，如：1楼, 2楼）',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('添加')),
        ],
      ),
    );
    ctrl.dispose();
    if (val != null && val.trim().isNotEmpty) {
      final parts = val.split(RegExp(r'[,，\n]+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
      if (parts.length > 1) {
        final count = widget.appState.addTagValuesBatch(level, parts);
        _toast('已批量添加 $count 个标签');
      } else if (parts.isNotEmpty) {
        widget.appState.addTagValue(level, parts.first);
      }
    }
  }

  Future<void> _showRenameTagDialog(int level, String oldTag) async {
    final tpl = widget.appState.currentTags;
    if (tpl == null || level < 0 || level >= tpl.levelCount) return;
    final ctrl = TextEditingController(text: oldTag);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('重命名「${tpl.levelItems[level].name}」标签', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(ctx, v),
          decoration: const InputDecoration(hintText: '输入新的标签名称（子标签完整保留）'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('保存')),
        ],
      ),
    );
    ctrl.dispose();
    if (res != null && res.trim().isNotEmpty && res.trim() != oldTag) {
      final ok = widget.appState.renameTagValue(level, oldTag, res.trim());
      _toast(ok ? '已重命名为「${res.trim()}」' : '重命名失败：同级已存在相同名称');
    }
  }

  Future<void> _showTagActionSheet(int level, String tag) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: SketchColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text('重命名标签「$tag」'),
              subtitle: const Text('下级子标签会完整保留', style: TextStyle(fontSize: 12)),
              onTap: () {
                Navigator.pop(ctx);
                _showRenameTagDialog(level, tag);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: SketchColors.danger),
              title: Text('删除标签「$tag」', style: const TextStyle(color: SketchColors.danger)),
              onTap: () {
                Navigator.pop(ctx);
                _confirmDeleteTag(level, tag);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDeleteTag(int level, String tag) async {
    final tpl = widget.appState.currentTags;
    if (tpl == null || level < 0 || level >= tpl.levelCount) return;
    final item = tpl.levelItems[level];
    final levelName = item.name;

    bool hasSubtree = false;
    if (!item.shared) {
      final ancestorPath = tpl.resolveAncestorPath(level, widget.appState.selectedTags);
      if (ancestorPath != null) {
        final siblings = tpl.findChildrenListForPath(ancestorPath);
        if (siblings != null) {
          for (final n in siblings) {
            if (n.name == tag && n.children.isNotEmpty) {
              hasSubtree = true;
              break;
            }
          }
        }
      }
    }

    final extra = hasSubtree ? '（该节点下的全部子标签也会一并删除）' : '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除「$levelName」标签', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: Text('确认删除标签「$tag」？$extra'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SketchColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      widget.appState.deleteTagValue(level, tag);
      _toast('已删除标签「$tag」');
    }
  }

  Future<void> _confirmToggleLevelShared(int lvl, bool makeShared) async {
    final tpl = widget.appState.currentTags;
    if (tpl == null || lvl <= 0 || lvl >= tpl.levelCount) return;
    final levelName = tpl.levelItems[lvl].name;
    final msg = makeShared
        ? '将「$levelName」切换为跨分支通用后，会合并各分支下该层级的同名标签并调整树结构，是否继续？'
        : '将「$levelName」切换为树状归属后，现有通用标签将挂载到当前选中上级分支下，是否继续？';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('切换层级归属模式', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: Text(msg),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认切换')),
        ],
      ),
    );
    if (ok == true) {
      widget.appState.toggleTemplateLevelShared(lvl, makeShared);
    }
  }

  Future<void> _showAddLevelDialog() async {
    final tpl = widget.appState.currentTags;
    if (tpl == null) return;
    final nameCtrl = TextEditingController();
    bool shared = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('新增标签层级', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                autofocus: true,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => Navigator.pop(ctx, true),
                decoration: InputDecoration(
                  labelText: '第 ${tpl.levelCount + 1} 级名称',
                  hintText: '例如：子区域 / 设备 / 状态',
                ),
              ),
              if (tpl.levelCount >= 1) ...[
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('跨分支通用（不按上级隔离）', style: TextStyle(fontSize: 13)),
                  subtitle: const Text('默认关闭：按树状归属到当前上级；仅“状态”等所有分支共用项建议开启', style: TextStyle(fontSize: 11)),
                  value: shared,
                  onChanged: (v) => setDialogState(() => shared = v),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('添加')),
          ],
        ),
      ),
    );
    final nameText = nameCtrl.text.trim();
    nameCtrl.dispose();
    if (ok == true && nameText.isNotEmpty) {
      widget.appState.addTemplateLevel(nameText, shared: shared);
      _toast('已新增层级「$nameText」');
    }
  }

  Future<void> _showRenameLevelDialog(int levelIndex) async {
    final tpl = widget.appState.currentTags;
    if (tpl == null || levelIndex < 0 || levelIndex >= tpl.levelCount) return;
    final oldName = tpl.levelItems[levelIndex].name;
    final ctrl = TextEditingController(text: oldName);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('重命名第 ${levelIndex + 1} 级', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(ctx, v),
          decoration: const InputDecoration(hintText: '输入新的层级名称'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('保存')),
        ],
      ),
    );
    ctrl.dispose();
    if (res != null && res.trim().isNotEmpty && res.trim() != oldName) {
      widget.appState.renameTemplateLevel(levelIndex, res.trim());
    }
  }

  Future<void> _showRenameTemplateDialog(String key, String oldName) async {
    final ctrl = TextEditingController(text: oldName);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名标签模板', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(ctx, v),
          decoration: const InputDecoration(hintText: '输入新的模板名称'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('保存')),
        ],
      ),
    );
    ctrl.dispose();
    if (res != null && res.trim().isNotEmpty && res.trim() != oldName) {
      widget.appState.renameTagTemplate(key, res.trim());
      _toast('模板已重命名为「${res.trim()}」');
    }
  }

  Future<void> _confirmDeleteLevel(int levelIndex) async {
    final tpl = widget.appState.currentTags;
    if (tpl == null || levelIndex < 0 || levelIndex >= tpl.levelCount) return;
    if (tpl.levelCount <= 1) {
      _toast('模板至少保留 1 个标签层级');
      return;
    }
    final name = tpl.levelItems[levelIndex].name;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除标签层级', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: Text('确认删除第 ${levelIndex + 1} 级「$name」及其下全部标签？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SketchColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      widget.appState.deleteTemplateLevel(levelIndex);
      _toast('已删除层级「$name」');
    }
  }

  Future<void> _showCreateTemplateDialog() async {
    final nameCtrl = TextEditingController();
    final levelCtrls = <TextEditingController>[
      TextEditingController(text: '区域'),
      TextEditingController(text: '子区域'),
      TextEditingController(text: '设备'),
    ];

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('新建标签模板', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: nameCtrl,
                    autofocus: true,
                    decoration: const InputDecoration(labelText: '模板名称', hintText: '输入自定义模板名称'),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('标签层级（共 ${levelCtrls.length} 级）',
                          style: const TextStyle(fontSize: 12, color: Color(0xFF52525B), fontWeight: FontWeight.w500)),
                      TextButton.icon(
                        onPressed: () {
                          setDialogState(() {
                            levelCtrls.add(TextEditingController(text: '${levelCtrls.length + 1}级'));
                          });
                        },
                        icon: const Icon(Icons.add, size: 15),
                        label: const Text('添加层级', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                  for (int i = 0; i < levelCtrls.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 34,
                            child: Text('${i + 1}级', style: const TextStyle(fontSize: 12, color: Color(0xFF52525B))),
                          ),
                          Expanded(
                            child: TextField(
                              controller: levelCtrls[i],
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: '层级名称',
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                            ),
                          ),
                          if (levelCtrls.length > 1)
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.remove_circle_outline, size: 18, color: SketchColors.danger),
                              onPressed: () {
                                setDialogState(() {
                                  final removed = levelCtrls.removeAt(i);
                                  removed.dispose();
                                });
                              },
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('创建')),
          ],
        ),
      ),
    );

    final names = levelCtrls.map((c) => c.text.trim()).where((s) => s.isNotEmpty).toList();
    for (final c in levelCtrls) {
      c.dispose();
    }
    final tplName = nameCtrl.text.trim();
    nameCtrl.dispose();

    if (ok == true && tplName.isNotEmpty) {
      widget.appState.createTagTemplate(
        name: tplName,
        levelNames: names.isNotEmpty ? names : ['区域'],
      );
      _toast('已创建模板「$tplName」');
    }
  }

  Future<void> _confirmDeleteTemplate(String key, String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除标签模板', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: Text('确认删除模板「$name」及其下全部标签？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SketchColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      widget.appState.deleteTagTemplate(key);
      _toast('已删除模板「$name」');
    }
  }

  Future<void> _exportTemplate() async {
    final tpl = widget.appState.currentTags;
    if (tpl == null) {
      _toast('当前没有可导出的标签模板');
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: SketchColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('导出标签模板 · ${tpl.name}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              FilledButton.icon(
                icon: const Icon(Icons.download, size: 16),
                label: const Text('导出 .json 文件并分享'),
                onPressed: () async {
                  final f = await _exportService.exportTagTemplateJson(tpl);
                  if (mounted) Navigator.pop(ctx);
                  await SharePlus.instance.share(ShareParams(files: [XFile(f.path)], text: '${tpl.name} 标签模板'));
                },
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('复制 JSON 文本'),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: tpl.toPrettyJson()));
                  if (mounted) Navigator.pop(ctx);
                  _toast('已复制模板 JSON');
                },
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.folder_outlined, size: 16),
                label: const Text('存入全局文件管理'),
                onPressed: () async {
                  final f = await _exportService.exportTagTemplateJson(tpl);
                  final copied = await FileStorageService.copyToManagedStorage(f, '${tpl.name}_标签模板.json');
                  widget.appState.addManagedFile(
                    name: '${tpl.name}_标签模板.json',
                    project: '全局',
                    isGlobal: true,
                    size: FileStorageService.formatBytes(await copied.length()),
                    note: '导出自「${widget.appState.activeProject}」标签模板',
                    localPath: copied.path,
                  );
                  if (mounted) Navigator.pop(ctx);
                  _toast('已存入全局文件管理');
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _importTemplate() async {
    final ctrl = TextEditingController();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SketchColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, 18, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('导入标签模板', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                icon: const Icon(Icons.upload_file, size: 16),
                label: const Text('从本机选择 .json 文件'),
                onPressed: () async {
                  final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['json']);
                  if (picked != null && picked.path != null) {
                    try {
                      final raw = await File(picked.path!).readAsString();
                      final name = widget.appState.importTagTemplateJson(raw);
                      if (mounted) Navigator.pop(ctx);
                      _toast('已导入模板「$name」');
                    } catch (e) {
                      _toast('导入失败：$e');
                    }
                  }
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                maxLines: 4,
                style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                decoration: const InputDecoration(
                  hintText: '或粘贴模板 JSON 文本...',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              FilledButton(
                onPressed: () {
                  if (ctrl.text.trim().isEmpty) return;
                  try {
                    final name = widget.appState.importTagTemplateJson(ctrl.text.trim());
                    Navigator.pop(ctx);
                    _toast('已导入模板「$name」');
                  } catch (e) {
                    _toast('JSON 格式错误：$e');
                  }
                },
                child: const Text('解析并应用'),
              ),
            ],
          ),
        ),
      ),
    );
    ctrl.dispose();
  }

  Future<void> _confirmDeletePhoto(PhotoItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除照片', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: const Text('确认删除这张归档照片？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SketchColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      widget.appState.deletePhoto(item.id);
      _selectedPhotoIds.remove(item.id);
      _toast('已删除照片');
    }
  }

  Future<void> _confirmBatchDeletePhotos() async {
    if (_selectedPhotoIds.isEmpty) return;
    final count = _selectedPhotoIds.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('批量删除照片', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: Text('确认永久删除选中的 $count 张归档照片？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SketchColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      widget.appState.deletePhotos(_selectedPhotoIds);
      setState(() {
        _selectedPhotoIds.clear();
        _multiSelectMode = false;
      });
      _toast('已删除 $count 张照片');
    }
  }

  Future<void> _editPhotoTagsDialog(PhotoItem item) async {
    final tpl = widget.appState.currentTags;
    final levelCount = tpl?.levelCount ?? (item.tags.isNotEmpty ? item.tags.length : 3);
    final ctrls = List<TextEditingController>.generate(
      levelCount,
      (i) => TextEditingController(text: i < item.tags.length ? item.tags[i] : ''),
    );

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('修改照片标签', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (int i = 0; i < levelCount; i++) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextField(
                            controller: ctrls[i],
                            onChanged: (_) => setDialogState(() {}),
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: (tpl != null && i < tpl.levelCount) ? tpl.levelItems[i].name : '第 ${i + 1} 级标签',
                              border: const OutlineInputBorder(),
                            ),
                          ),
                          if (tpl != null && i < tpl.levelCount) ...[
                            Builder(
                              builder: (_) {
                                final currentDraft = ctrls.map((c) => c.text.trim()).toList();
                                final opts = tpl.getOptionsForLevel(i, currentDraft);
                                if (opts.isEmpty) return const SizedBox.shrink();
                                return Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    children: opts
                                        .map(
                                          (o) => ActionChip(
                                            label: Text(o, style: const TextStyle(fontSize: 11)),
                                            onPressed: () {
                                              ctrls[i].text = o;
                                              setDialogState(() {});
                                            },
                                          ),
                                        )
                                        .toList(),
                                  ),
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存标签')),
          ],
        ),
      ),
    );

    final updatedTags = ctrls.map((c) => c.text.trim()).toList();
    for (final c in ctrls) {
      c.dispose();
    }
    if (ok == true) {
      widget.appState.updatePhotoTags(item.id, updatedTags);
      _toast('已更新照片标签');
    }
  }

  Future<void> _sendSinglePhotoOverLan(PhotoItem item, int index, {VoidCallback? onStateChanged}) async {
    if (_sendingSinglePhoto) return;
    if (item.localPath == null || !await File(item.localPath!).exists()) {
      _toast('本地图片文件不存在');
      return;
    }
    final dev = widget.appState.activeLanDevice;
    if (dev == null) {
      _toast('请先在「局域网传输」中连接 Windows 终端');
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => LanScreen(appState: widget.appState, initialTab: 1)),
      );
      return;
    }
    setState(() => _sendingSinglePhoto = true);
    onStateChanged?.call();
    try {
      await _lanService.uploadFile(
        dev,
        file: File(item.localPath!),
        sender: widget.appState.deviceName,
        project: item.project,
        fileNameOverride: item.buildFilename(index),
      );
      _toast('已发送照片至 ${dev.name}');
    } catch (_) {
      _toast('发送失败：请检查与 Windows 端的连接');
    } finally {
      if (mounted) {
        setState(() => _sendingSinglePhoto = false);
        onStateChanged?.call();
      }
    }
  }

  void _showPhotoPreview(List<PhotoItem> list, int initialIndex) {
    final pageCtrl = PageController(initialPage: initialIndex);
    int current = initialIndex;
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final safeIdx = current.clamp(0, list.length - 1);
          final item = list[safeIdx];
          final tagLabel = item.nonEmptyTags.isEmpty ? '未打标' : item.nonEmptyTags.join(' · ');
          final fileExists = item.localPath != null && File(item.localPath!).existsSync();

          return Dialog(
            backgroundColor: SketchColors.darkPanel,
            insetPadding: const EdgeInsets.all(14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: const BorderSide(color: Colors.white12),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 8, 4),
                  child: Row(
                    children: [
                      Text(
                        '${safeIdx + 1} / ${list.length}',
                        style: const TextStyle(color: Color(0xFFD6CEC2), fontSize: 12, fontFamily: 'monospace'),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close, color: Color(0xFFD6CEC2), size: 20),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  height: 360,
                  child: PageView.builder(
                    controller: pageCtrl,
                    itemCount: list.length,
                    onPageChanged: (idx) => setDialogState(() => current = idx),
                    itemBuilder: (_, idx) {
                      final p = list[idx];
                      final ok = p.localPath != null && File(p.localPath!).existsSync();
                      return ok
                          ? InteractiveViewer(child: Image.file(File(p.localPath!), fit: BoxFit.contain))
                          : const Center(child: Icon(Icons.image_not_supported_outlined, color: Colors.white38, size: 48));
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(tagLabel, style: const TextStyle(color: SketchColors.surface, fontSize: 14, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      Text(
                        item.buildFilename(safeIdx),
                        style: const TextStyle(color: Color(0xFFD6CEC2), fontSize: 11, fontFamily: 'monospace'),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: SketchColors.surface,
                              backgroundColor: Colors.transparent,
                              side: const BorderSide(color: Colors.white30),
                            ),
                            icon: const Icon(Icons.sell_outlined, size: 15),
                            label: const Text('改标签', style: TextStyle(fontSize: 12)),
                            onPressed: () async {
                              Navigator.pop(ctx);
                              await _editPhotoTagsDialog(item);
                            },
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: SketchColors.surface,
                              backgroundColor: Colors.transparent,
                              side: const BorderSide(color: Colors.white30),
                            ),
                            icon: const Icon(Icons.draw_outlined, size: 15),
                            label: const Text('彩铅标注', style: TextStyle(fontSize: 12)),
                            onPressed: () {
                              Navigator.pop(ctx);
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => PhotoAnnotateScreen(appState: widget.appState, photo: item),
                                ),
                              );
                            },
                          ),
                          if (fileExists)
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: SketchColors.surface,
                                backgroundColor: Colors.transparent,
                                side: const BorderSide(color: Colors.white30),
                              ),
                              icon: const Icon(Icons.share_outlined, size: 15),
                              label: const Text('分享', style: TextStyle(fontSize: 12)),
                              onPressed: () async {
                                await SharePlus.instance.share(
                                  ShareParams(files: [XFile(item.localPath!)], text: item.buildFilename(safeIdx)),
                                );
                              },
                            ),
                          if (fileExists)
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: SketchColors.surface,
                                backgroundColor: Colors.transparent,
                                side: const BorderSide(color: Colors.white30),
                              ),
                              icon: _sendingSinglePhoto
                                  ? const NestedSquareLoader(
                                      size: 14,
                                      outerColor: SketchColors.surface,
                                      innerColor: SketchColors.notes,
                                      strokeWidth: 1.7,
                                    )
                                  : const Icon(Icons.wifi_tethering_rounded, size: 15),
                              label: Text(_sendingSinglePhoto ? '发送中...' : '局域网发送', style: const TextStyle(fontSize: 12)),
                              onPressed: _sendingSinglePhoto
                                  ? null
                                  : () => _sendSinglePhotoOverLan(
                                        item,
                                        safeIdx,
                                        onStateChanged: () {
                                          if (ctx.mounted) setDialogState(() {});
                                        },
                                      ),
                            ),
                          TextButton.icon(
                            icon: const Icon(Icons.delete_outline, size: 16, color: Color(0xFFFF8F8B)),
                            label: const Text('删除', style: TextStyle(color: Color(0xFFFF8F8B), fontSize: 12)),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _confirmDeletePhoto(item);
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    ).whenComplete(pageCtrl.dispose);
  }

  Future<File?> _buildArchiveZipSafe(List<PhotoItem> photos) async {
    setState(() {
      _exporting = true;
      _exportProgress = null;
      _exportStatus = '正在等待照片处理完成...';
    });
    try {
      if (_globalPendingPhotoJobs.isNotEmpty) {
        await Future.wait(List<Future<void>>.from(_globalPendingPhotoJobs));
      }
      if (mounted) setState(() => _exportStatus = '正在后台打包 ${photos.length} 张照片...');
      // Export chronologically (oldest first) while preserving stable seqNo filenames
      final ordered = photos.reversed.toList();
      final zipFile = await _exportService.buildPhotoArchiveZip(
        projectName: widget.appState.activeProject,
        photos: ordered,
        nestedFolders: _nestedExport,
      );
      return zipFile;
    } catch (e) {
      _toast('打包失败：$e');
      return null;
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
          _exportProgress = null;
          _exportStatus = null;
        });
      }
    }
  }

  Future<void> _exportAndSharePhotos(List<PhotoItem> photos) async {
    final zipFile = await _buildArchiveZipSafe(photos);
    if (zipFile == null) return;
    await SharePlus.instance.share(
      ShareParams(files: [XFile(zipFile.path)], text: '${widget.appState.activeProject} 照片归档包'),
    );
  }

  Future<void> _exportAndSendViaLan(List<PhotoItem> photos) async {
    final dev = widget.appState.activeLanDevice;
    if (dev == null) {
      _toast('请先在「局域网传输」中连接 Windows 终端');
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => LanScreen(appState: widget.appState, initialTab: 1)),
      );
      return;
    }
    final zipFile = await _buildArchiveZipSafe(photos);
    if (zipFile == null) return;
    setState(() {
      _exporting = true;
      _exportProgress = 0.0;
      _exportStatus = '正在上传至 ${dev.name}...';
    });
    try {
      await _lanService.uploadFile(
        dev,
        file: zipFile,
        sender: widget.appState.deviceName,
        project: widget.appState.activeProject,
        onProgress: (sent, total) {
          if (!mounted || total <= 0) return;
          setState(() {
            _exportProgress = (sent / total).clamp(0.0, 1.0);
            _exportStatus = '正在上传至 ${dev.name}...';
          });
        },
      );
      _toast('已发送归档包至 ${dev.name}');
    } catch (_) {
      _toast('局域网发送失败：请检查与 ${dev.name} 的连接');
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
          _exportProgress = null;
          _exportStatus = null;
        });
      }
    }
  }

  Future<void> _exportAndSaveToFileManager(List<PhotoItem> photos) async {
    final zipFile = await _buildArchiveZipSafe(photos);
    if (zipFile == null) return;
    final zipName = zipFile.path.split(Platform.pathSeparator).last;
    final copied = await FileStorageService.copyToManagedStorage(zipFile, zipName);
    final sizeText = FileStorageService.formatBytes(await copied.length());
    widget.appState.addManagedFile(
      name: zipName,
      project: widget.appState.activeProject,
      size: sizeText,
      note: '归档导出 (${photos.length} 张)',
      localPath: copied.path,
    );
    _toast('归档包已存入文件管理');
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.appState,
      builder: (context, _) {
        final isDark = _subTab == 0;
        return Scaffold(
          backgroundColor: isDark ? SketchColors.darkCanvas : SketchColors.paper,
          appBar: AppBar(
            backgroundColor: isDark ? SketchColors.darkCanvas : SketchColors.paper,
            foregroundColor: isDark ? SketchColors.surface : SketchColors.ink,
            title: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _subTabBtn(0, '拍摄', isDark),
                  _subTabBtn(1, '归档 ${widget.appState.currentProjectPhotos.length}', isDark),
                  _subTabBtn(2, '标签', isDark),
                  _subTabBtn(3, '导出', isDark),
                ],
              ),
            ),
            centerTitle: true,
          ),
          body: switch (_subTab) {
            0 => _buildCameraBody(),
            1 => SketchPaperBackground(child: _buildArchiveBody()),
            2 => SketchPaperBackground(child: _buildTagsBody()),
            _ => SketchPaperBackground(child: _buildExportBody()),
          },
        );
      },
    );
  }

  Widget _subTabBtn(int idx, String label, bool isDark) {
    final active = _subTab == idx;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: () => _selectSubTab(idx),
      child: Container(
        constraints: const BoxConstraints(minHeight: 34),
        alignment: Alignment.center,
        margin: const EdgeInsets.symmetric(horizontal: 2),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: active ? (isDark ? SketchColors.surface : SketchColors.photo) : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: active && !isDark ? Border.all(color: SketchColors.stroke, width: 1.2) : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active
                ? (isDark ? SketchColors.darkCanvas : Colors.white)
                : (isDark ? const Color(0xFFD6CEC2) : SketchColors.muted),
          ),
        ),
      ),
    );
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
    final wmLines = _buildWatermarkLines();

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
                  child: CustomPaint(painter: _CropFrameOverlayPainter(cropRect: cropRect)),
                ),

              if (st.gridEnabled)
                IgnorePointer(
                  child: CustomPaint(painter: _GridPainter(rect: cropRect)),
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

              // Top-Left Aspect Ratio Selector + Tappable Zoom Reset Badge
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

              // Top-Right Viewfinder Controls (40x40 touch targets + tooltips)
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

              // Live Watermark Preview (matches burned-in image watermark)
              if (st.watermarkEnabled && wmLines.isNotEmpty)
                Positioned(
                  left: watermarkLeft,
                  bottom: watermarkBottom,
                  right: 10,
                  child: IgnorePointer(
                    child: Align(
                      alignment: Alignment.bottomLeft,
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
        onTap: () => _selectSubTab(2),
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
                                      onLongPress: () => _showTagActionSheet(lvl, opt),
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
                                    onTap: () => _showAddTagDialog(lvl),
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
                  '长按标签可重命名或删除 · 点左下水印归属项目',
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
    final latestPhotoPath =
        (projectPhotos.isNotEmpty && projectPhotos.first.localPath != null && File(projectPhotos.first.localPath!).existsSync())
            ? projectPhotos.first.localPath!
            : null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 10, 28, 14),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          InkWell(
            onTap: () => _selectSubTab(1),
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
                  if (latestPhotoPath != null) Image.file(File(latestPhotoPath), fit: BoxFit.cover),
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
            onPressed: () => _selectSubTab(3),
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

  Widget _buildCameraBody() {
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

  Widget _buildProjectContextBar(String projectName, {String? trailingText}) {
    return SketchCard(
      radius: 13,
      accentStripeColor: SketchColors.photo,
      onTap: _showQuickProjectSwitcher,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          const Icon(Icons.folder_outlined, size: 16, color: SketchColors.photo),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              '当前项目：$projectName',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: SketchColors.ink),
            ),
          ),
          if (trailingText != null) ...[
            const SizedBox(width: 8),
            Text(
              trailingText,
              style: const TextStyle(fontSize: 12, color: SketchColors.muted, fontWeight: FontWeight.w600),
            ),
          ],
          const SizedBox(width: 4),
          const Icon(Icons.swap_horiz, size: 16, color: SketchColors.muted),
        ],
      ),
    );
  }

  Widget _buildArchiveBody() {
    final st = widget.appState;
    final allPhotos = st.currentProjectPhotos;
    if (allPhotos.isEmpty) {
      return Column(
        children: [
          if (_importingGallery && _importGalleryStatus != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: SketchLoadingBanner(
                label: _importGalleryStatus!,
                accentColor: SketchColors.photo,
                fillColor: SketchColors.photoSoft,
              ),
            ),
          Expanded(
            child: SketchEmptyState(
              icon: Icons.photo_library_outlined,
              color: SketchColors.photo,
              fillColor: SketchColors.photoSoft,
              message: '当前项目「${st.activeProject}」暂无已拍摄的归档照片',
              action: OutlinedButton.icon(
                onPressed: _importingGallery ? null : _importGalleryPhotos,
                icon: _importingGallery
                    ? const NestedSquareLoader(size: 16, outerColor: SketchColors.photo, innerColor: SketchColors.notes, strokeWidth: 1.8)
                    : const Icon(Icons.add_photo_alternate_outlined, size: 18, color: SketchColors.photo),
                label: Text(_importingGallery ? '正在导入...' : '从相册导入照片归档'),
              ),
            ),
          ),
        ],
      );
    }

    final photos = allPhotos.where((p) => p.matchesQuery(_archiveSearch)).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: _buildProjectContextBar(st.activeProject, trailingText: '共 ${allPhotos.length} 张'),
        ),
        if (_importingGallery && _importGalleryStatus != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: SketchLoadingBanner(
              label: _importGalleryStatus!,
              accentColor: SketchColors.photo,
              fillColor: SketchColors.photoSoft,
            ),
          ),
        if (_exporting && _exportStatus != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: SketchLoadingBanner(
              label: _exportStatus!,
              progress: _exportProgress,
              accentColor: SketchColors.photo,
              fillColor: SketchColors.photoSoft,
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _archiveSearchCtrl,
                  onChanged: (v) => setState(() => _archiveSearch = v),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search, size: 18, color: SketchColors.muted),
                    suffixIcon: _archiveSearch.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close, size: 16),
                            onPressed: () {
                              _archiveSearchCtrl.clear();
                              setState(() => _archiveSearch = '');
                            },
                          )
                        : null,
                    hintText: '搜索标签或日期...',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.outlined(
                tooltip: '从相册导入照片',
                style: IconButton.styleFrom(
                  backgroundColor: SketchColors.surface,
                  side: const BorderSide(color: SketchColors.stroke, width: 1.3),
                ),
                onPressed: _importingGallery ? null : _importGalleryPhotos,
                icon: _importingGallery
                    ? const NestedSquareLoader(size: 18, outerColor: SketchColors.photo, innerColor: SketchColors.notes, strokeWidth: 2.0)
                    : const Icon(Icons.add_photo_alternate_outlined, size: 19, color: SketchColors.photo),
              ),
            ],
          ),
        ),
        // View mode switcher & multi-select bar
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Row(
            children: [
              _archiveModeChip('list', '列表'),
              const SizedBox(width: 6),
              _archiveModeChip('grid', '网格'),
              const SizedBox(width: 6),
              _archiveModeChip('tree', '目录'),
              const Spacer(),
              TextButton(
                onPressed: () {
                  setState(() {
                    _multiSelectMode = !_multiSelectMode;
                    _selectedPhotoIds.clear();
                  });
                },
                child: Text(_multiSelectMode ? '取消多选' : '多选', style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
        if (_multiSelectMode)
          SketchCard(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            color: SketchColors.ink,
            borderColor: SketchColors.ink,
            radius: 12,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              children: [
                Text('已选 ${_selectedPhotoIds.length} 张', style: const TextStyle(color: SketchColors.surface, fontSize: 12, fontWeight: FontWeight.w600)),
                const Spacer(),
                TextButton(
                  onPressed: () {
                    setState(() {
                      if (_selectedPhotoIds.length == photos.length) {
                        _selectedPhotoIds.clear();
                      } else {
                        _selectedPhotoIds.addAll(photos.map((e) => e.id));
                      }
                    });
                  },
                  child: const Text('全选', style: TextStyle(color: SketchColors.surface, fontSize: 12)),
                ),
                TextButton(
                  onPressed: _selectedPhotoIds.isEmpty
                      ? null
                      : () {
                          final picked = photos.where((p) => _selectedPhotoIds.contains(p.id)).toList();
                          _exportAndSharePhotos(picked);
                        },
                  child: const Text('导出所选', style: TextStyle(color: SketchColors.photoSoft, fontSize: 12)),
                ),
                TextButton(
                  onPressed: _selectedPhotoIds.isEmpty ? null : _confirmBatchDeletePhotos,
                  child: const Text('删除', style: TextStyle(color: Color(0xFFFFA5A2), fontSize: 12)),
                ),
              ],
            ),
          ),
        Expanded(
          child: photos.isEmpty
              ? const SketchEmptyState(
                  icon: Icons.search_off_rounded,
                  color: SketchColors.photo,
                  fillColor: SketchColors.photoSoft,
                  message: '无匹配照片',
                )
              : switch (_archiveViewMode) {
                  'grid' => _buildArchiveGrid(photos),
                  'tree' => _buildArchiveTree(photos),
                  _ => _buildArchiveList(photos),
                },
        ),
      ],
    );
  }

  Widget _archiveModeChip(String key, String label) {
    final active = _archiveViewMode == key;
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: active ? Colors.white : SketchColors.ink,
        ),
      ),
      selected: active,
      selectedColor: SketchColors.photo,
      backgroundColor: SketchColors.surface,
      side: BorderSide(color: active ? SketchColors.photo : SketchColors.softLine, width: 1.2),
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      onSelected: (_) => setState(() => _archiveViewMode = key),
    );
  }

  Widget _buildArchiveList(List<PhotoItem> photos) {
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
      itemCount: photos.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, i) {
        final p = photos[i];
        final tagTitle = p.nonEmptyTags.isEmpty ? '未打标照片' : p.nonEmptyTags.join(' / ');
        final selected = _selectedPhotoIds.contains(p.id);
        return SketchCard(
          borderColor: selected ? SketchColors.photo : SketchColors.stroke,
          accentStripeColor: selected ? SketchColors.photo : SketchColors.photo.withValues(alpha: 0.45),
          padding: const EdgeInsets.all(11),
          onTap: () {
            if (_multiSelectMode) {
              setState(() {
                if (selected) {
                  _selectedPhotoIds.remove(p.id);
                } else {
                  _selectedPhotoIds.add(p.id);
                }
              });
            } else {
              _showPhotoPreview(photos, i);
            }
          },
          onLongPress: () {
            setState(() {
              _multiSelectMode = true;
              _selectedPhotoIds.add(p.id);
            });
          },
          child: Row(
            children: [
              if (_multiSelectMode)
                Checkbox(
                  value: selected,
                  onChanged: (v) {
                    setState(() {
                      if (v == true) {
                        _selectedPhotoIds.add(p.id);
                      } else {
                        _selectedPhotoIds.remove(p.id);
                      }
                    });
                  },
                ),
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: SketchColors.photoSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: SketchColors.softLine, width: 1.1),
                ),
                clipBehavior: Clip.antiAlias,
                child: (p.localPath != null && File(p.localPath!).existsSync())
                    ? Image.file(File(p.localPath!), fit: BoxFit.cover)
                    : const Icon(Icons.image_outlined, color: SketchColors.photo),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tagTitle, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: SketchColors.ink)),
                    const SizedBox(height: 4),
                    Text(
                      p.buildFilename(i),
                      style: const TextStyle(fontSize: 11, color: SketchColors.muted, fontFamily: 'monospace'),
                    ),
                  ],
                ),
              ),
              if (!_multiSelectMode) ...[
                IconButton(
                  tooltip: '修改标签',
                  icon: const Icon(Icons.sell_outlined, size: 19, color: SketchColors.photo),
                  onPressed: () => _editPhotoTagsDialog(p),
                ),
                IconButton(
                  tooltip: '删除照片',
                  icon: const Icon(Icons.delete_outline, size: 19, color: SketchColors.muted),
                  onPressed: () => _confirmDeletePhoto(p),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildArchiveGrid(List<PhotoItem> photos) {
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
      ),
      itemCount: photos.length,
      itemBuilder: (context, i) {
        final p = photos[i];
        final selected = _selectedPhotoIds.contains(p.id);
        final tagTitle = p.nonEmptyTags.isEmpty ? '未打标' : p.nonEmptyTags.last;
        return GestureDetector(
          onTap: () {
            if (_multiSelectMode) {
              setState(() {
                if (selected) {
                  _selectedPhotoIds.remove(p.id);
                } else {
                  _selectedPhotoIds.add(p.id);
                }
              });
            } else {
              _showPhotoPreview(photos, i);
            }
          },
          onLongPress: () {
            setState(() {
              _multiSelectMode = true;
              _selectedPhotoIds.add(p.id);
            });
          },
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? SketchColors.photo : SketchColors.stroke,
                width: selected ? 2.5 : 1.3,
              ),
              boxShadow: const [
                BoxShadow(color: SketchColors.shadow, offset: Offset(2, 2), blurRadius: 0),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (p.localPath != null && File(p.localPath!).existsSync())
                  Image.file(File(p.localPath!), fit: BoxFit.cover)
                else
                  const ColoredBox(
                    color: SketchColors.photoSoft,
                    child: Center(child: Icon(Icons.image_outlined, color: SketchColors.photo)),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    color: SketchColors.darkCanvas.withValues(alpha: 0.72),
                    child: Text(
                      tagTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: SketchColors.surface, fontSize: 10, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                if (_multiSelectMode)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Icon(
                      selected ? Icons.check_circle : Icons.radio_button_unchecked,
                      color: selected ? SketchColors.photoSoft : Colors.white70,
                      size: 20,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildArchiveTree(List<PhotoItem> photos) {
    final grouped = <String, List<PhotoItem>>{};
    for (final p in photos) {
      final folder = p.nonEmptyTags.isEmpty ? '未分类' : p.nonEmptyTags.join(' / ');
      grouped.putIfAbsent(folder, () => []).add(p);
    }
    final folders = grouped.keys.toList()..sort();

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
      itemCount: folders.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, idx) {
        final folder = folders[idx];
        final items = grouped[folder]!;
        return SketchCard(
          accentStripeColor: SketchColors.photo,
          child: ExpansionTile(
            initiallyExpanded: folders.length <= 4,
            leading: const Icon(Icons.folder_outlined, size: 20, color: SketchColors.photo),
            title: Text(folder, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: SketchColors.ink)),
            subtitle: Text('${items.length} 张照片', style: const TextStyle(fontSize: 11, color: SketchColors.muted)),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  onPressed: _exporting ? null : () => _exportAndSharePhotos(items),
                  child: const Text('导出', style: TextStyle(fontSize: 12)),
                ),
                const Icon(Icons.expand_more, size: 18, color: SketchColors.muted),
              ],
            ),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (int i = 0; i < items.length; i++)
                      GestureDetector(
                        onTap: () => _showPhotoPreview(items, i),
                        child: Container(
                          width: 68,
                          height: 68,
                          decoration: BoxDecoration(
                            color: SketchColors.photoSoft,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: SketchColors.softLine, width: 1.1),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: (items[i].localPath != null && File(items[i].localPath!).existsSync())
                              ? Image.file(File(items[i].localPath!), fit: BoxFit.cover)
                              : const Icon(Icons.image_outlined, color: SketchColors.photo),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTagsBody() {
    final st = widget.appState;
    final tpl = st.currentTags;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _buildProjectContextBar(st.activeProject, trailingText: '独立标签'),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('标签模板', style: TextStyle(fontSize: 13, color: SketchColors.muted, fontWeight: FontWeight.w700)),
            Wrap(
              spacing: 6,
              children: [
                OutlinedButton.icon(
                  onPressed: _showCreateTemplateDialog,
                  icon: const Icon(Icons.add, size: 14, color: SketchColors.photo),
                  label: const Text('新建', style: TextStyle(fontSize: 12)),
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10)),
                ),
                OutlinedButton.icon(
                  onPressed: _importTemplate,
                  icon: const Icon(Icons.upload, size: 14, color: SketchColors.lan),
                  label: const Text('导入', style: TextStyle(fontSize: 12)),
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10)),
                ),
                OutlinedButton.icon(
                  onPressed: tpl == null ? null : _exportTemplate,
                  icon: const Icon(Icons.download, size: 14, color: SketchColors.notes),
                  label: const Text('导出', style: TextStyle(fontSize: 12)),
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10)),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (st.tagTemplates.isEmpty)
          SketchCard(
            accentStripeColor: SketchColors.photo,
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                const SketchIconBadge(
                  icon: Icons.sell_outlined,
                  color: SketchColors.photo,
                  fillColor: SketchColors.photoSoft,
                  size: 46,
                  iconSize: 22,
                ),
                const SizedBox(height: 10),
                const Text('暂无标签模板', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: SketchColors.ink)),
                const SizedBox(height: 6),
                const Text('可自由新建任意层级的标签模板，或导入已有 .json 模板', style: TextStyle(fontSize: 12, color: SketchColors.muted)),
                const SizedBox(height: 14),
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: SketchColors.photo),
                  onPressed: _showCreateTemplateDialog,
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('新建标签模板'),
                ),
              ],
            ),
          )
        else ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: st.tagTemplates.entries.map((entry) {
                final active = st.activeTemplateKey == entry.key;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: InputChip(
                    label: Text(
                      '${entry.value.name} (${entry.value.levelCount}级)',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: active ? Colors.white : SketchColors.ink,
                      ),
                    ),
                    selected: active,
                    selectedColor: SketchColors.photo,
                    backgroundColor: SketchColors.surface,
                    side: BorderSide(color: active ? SketchColors.photo : SketchColors.softLine, width: 1.2),
                    showCheckmark: false,
                    deleteIcon: Icon(Icons.close, size: 15, color: active ? Colors.white70 : SketchColors.muted),
                    onDeleted: () => _confirmDeleteTemplate(entry.key, entry.value.name),
                    onSelected: (_) => st.switchTagTemplate(entry.key),
                  ),
                );
              }).toList(),
            ),
          ),
          if (tpl != null && st.activeTemplateKey != null) ...[
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => _showRenameTemplateDialog(st.activeTemplateKey!, tpl.name),
                icon: const Icon(Icons.edit_outlined, size: 14),
                label: const Text('重命名当前模板', style: TextStyle(fontSize: 12)),
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '树状层级配置（共 ${tpl.levelCount} 级）',
                  style: const TextStyle(fontSize: 13, color: SketchColors.muted, fontWeight: FontWeight.w700),
                ),
                TextButton.icon(
                  onPressed: _showAddLevelDialog,
                  icon: const Icon(Icons.add, size: 15),
                  label: const Text('新增层级', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            Builder(
              builder: (_) {
                final activePath = <String>[];
                for (int i = 0; i < tpl.levelCount; i++) {
                  final v = i < st.selectedTags.length ? st.selectedTags[i].trim() : '';
                  if (v.isNotEmpty) activePath.add(v);
                }
                return SketchCard(
                  margin: const EdgeInsets.only(bottom: 10),
                  color: SketchColors.photoSoft,
                  borderColor: SketchColors.photo,
                  radius: 12,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  child: Row(
                    children: [
                      const Icon(Icons.account_tree_outlined, size: 15, color: SketchColors.photo),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          activePath.isEmpty ? '当前路径：未选中节点（点击下方标签切换分支，长按标签可重命名）' : '当前路径：${activePath.join(' › ')}',
                          style: const TextStyle(fontSize: 12, color: SketchColors.ink, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            for (int lvl = 0; lvl < tpl.levelCount; lvl++) ...[
              Builder(
                builder: (_) {
                  final levelItem = tpl.levelItems[lvl];
                  final items = tpl.getOptionsForLevel(lvl, st.selectedTags);
                  final selectedVal = lvl < st.selectedTags.length ? st.selectedTags[lvl] : '';
                  final missingParent = tpl.missingParentLevelName(lvl, st.selectedTags);
                  final ancestorPath = (!levelItem.shared && lvl > 0)
                      ? tpl.resolveAncestorPath(lvl, st.selectedTags)
                      : null;
                  final subtitle = levelItem.shared
                      ? '（跨分支通用）'
                      : (ancestorPath != null && ancestorPath.isNotEmpty)
                          ? '（所属：${ancestorPath.join(' / ')}）'
                          : '';

                  return SketchCard(
                    margin: const EdgeInsets.only(bottom: 12),
                    accentStripeColor: SketchColors.photo,
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${lvl + 1}级 · ${levelItem.name}$subtitle',
                                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: SketchColors.ink),
                              ),
                            ),
                            IconButton(
                              tooltip: '重命名层级',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.edit_outlined, size: 17, color: SketchColors.muted),
                              onPressed: () => _showRenameLevelDialog(lvl),
                            ),
                            if (tpl.levelCount > 1)
                              IconButton(
                                tooltip: '删除层级',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.delete_outline, size: 17, color: SketchColors.danger),
                                onPressed: () => _confirmDeleteLevel(lvl),
                              ),
                            TextButton(
                              onPressed: () => _showAddTagDialog(lvl),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                foregroundColor: SketchColors.photo,
                              ),
                              child: const Text('+ 标签', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                            ),
                          ],
                        ),
                        if (lvl > 0)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Row(
                              children: [
                                SizedBox(
                                  height: 24,
                                  child: Transform.scale(
                                    scale: 0.72,
                                    alignment: Alignment.centerLeft,
                                    child: Switch(
                                      value: levelItem.shared,
                                      onChanged: (v) => _confirmToggleLevelShared(lvl, v),
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    levelItem.shared ? '跨分支通用（所有上级共用）' : '树状归属（仅属于当前上级分支）',
                                    style: const TextStyle(fontSize: 11, color: SketchColors.muted),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (items.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              missingParent != null
                                  ? '请先在上一级添加并选中「$missingParent」后再添加子标签'
                                  : '当前分支暂无标签，点击右上角「+ 标签」添加',
                              style: const TextStyle(fontSize: 12, color: SketchColors.muted),
                            ),
                          )
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: items.map((t) {
                              final selected = selectedVal == t;
                              return GestureDetector(
                                onLongPress: () => _showRenameTagDialog(lvl, t),
                                child: InputChip(
                                  label: Text(
                                    t,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: selected ? Colors.white : SketchColors.ink,
                                    ),
                                  ),
                                  selected: selected,
                                  showCheckmark: false,
                                  selectedColor: SketchColors.photo,
                                  backgroundColor: SketchColors.paper,
                                  side: BorderSide(
                                    color: selected ? SketchColors.photo : SketchColors.softLine,
                                    width: 1.1,
                                  ),
                                  deleteIcon: Icon(
                                    Icons.close,
                                    size: 15,
                                    color: selected ? Colors.white70 : SketchColors.muted,
                                  ),
                                  onSelected: (_) => st.selectTag(lvl, t),
                                  onDeleted: () => _confirmDeleteTag(lvl, t),
                                ),
                              );
                            }).toList(),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ],
            if (tpl.tree.isNotEmpty) _buildTreePreviewCard(tpl, st),
          ],
        ],
      ],
    );
  }

  Widget _buildTreePreviewCard(TagTemplate tpl, AppState st) {
    final treeLevelNames = tpl.levelItems.where((e) => !e.shared).map((e) => e.name).toList();
    final selectedTreePath = <String>[];
    for (int i = 0; i < tpl.levelCount; i++) {
      if (!tpl.levelItems[i].shared) {
        selectedTreePath.add(i < st.selectedTags.length ? st.selectedTags[i] : '');
      }
    }

    final rows = <Widget>[];
    void walk(List<TagNode> nodes, List<String> prefixPath) {
      final depth = prefixPath.length;
      for (int i = 0; i < nodes.length; i++) {
        final node = nodes[i];
        final isLast = i == nodes.length - 1;
        final fullPath = [...prefixPath, node.name];
        bool isOnSelectedBranch = fullPath.length <= selectedTreePath.length;
        if (isOnSelectedBranch) {
          for (int k = 0; k < fullPath.length; k++) {
            if (selectedTreePath[k] != fullPath[k]) {
              isOnSelectedBranch = false;
              break;
            }
          }
        }
        final levelTag = depth < treeLevelNames.length ? treeLevelNames[depth] : '${depth + 1}级';

        rows.add(
          InkWell(
            onTap: () => st.selectTreePath(fullPath),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: EdgeInsets.fromLTRB(depth * 18.0 + 4, 6, 6, 6),
              child: Row(
                children: [
                  Text(
                    depth == 0 ? '● ' : (isLast ? '└─ ' : '├─ '),
                    style: TextStyle(
                      fontSize: 12,
                      fontFamily: 'monospace',
                      color: isOnSelectedBranch ? SketchColors.photo : SketchColors.muted,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: isOnSelectedBranch ? SketchColors.photo : SketchColors.paper,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: isOnSelectedBranch ? SketchColors.photo : SketchColors.softLine,
                      ),
                    ),
                    child: Text(
                      node.name,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: isOnSelectedBranch ? FontWeight.w700 : FontWeight.w500,
                        color: isOnSelectedBranch ? Colors.white : SketchColors.ink,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(levelTag, style: const TextStyle(fontSize: 11, color: SketchColors.muted)),
                ],
              ),
            ),
          ),
        );

        if (node.children.isNotEmpty) {
          walk(node.children, fullPath);
        }
      }
    }

    walk(tpl.tree, const []);

    return SketchCard(
      margin: const EdgeInsets.only(top: 4, bottom: 16),
      accentStripeColor: SketchColors.lan,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.account_tree_outlined, size: 15, color: SketchColors.lan),
              SizedBox(width: 6),
              Text('树状结构总览（点击节点定位分支）', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: SketchColors.muted)),
            ],
          ),
          const SizedBox(height: 8),
          ...rows,
        ],
      ),
    );
  }

  Widget _buildExportBody() {
    final st = widget.appState;
    final photos = st.currentProjectPhotos;
    final levelNames = st.currentTags?.levelNames ?? const ['标签'];
    final flatPreview = '${levelNames.join('_')}_日期_序号.jpg';
    final nestedPreview = '按 ${levelNames.join('/')} 建目录，文件沿用扁平命名';

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _buildProjectContextBar(st.activeProject, trailingText: '共 ${photos.length} 张'),
        const SizedBox(height: 12),
        SketchCard(
          accentStripeColor: SketchColors.photo,
          child: Column(
            children: [
              RadioListTile<bool>(
                value: true,
                groupValue: _nestedExport,
                activeColor: SketchColors.photo,
                title: const Text('层级目录压缩包 (.zip)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                subtitle: Text(nestedPreview, style: const TextStyle(fontSize: 12, color: SketchColors.muted)),
                onChanged: (v) => setState(() => _nestedExport = v ?? true),
              ),
              const Divider(height: 1),
              RadioListTile<bool>(
                value: false,
                groupValue: _nestedExport,
                activeColor: SketchColors.photo,
                title: const Text('扁平标签命名', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                subtitle: Text(flatPreview, style: const TextStyle(fontSize: 12, color: SketchColors.muted)),
                onChanged: (v) => setState(() => _nestedExport = v ?? false),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (_exportStatus != null) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: SketchLoadingBanner(
              label: _exportStatus!,
              progress: _exportProgress,
              accentColor: SketchColors.photo,
              fillColor: SketchColors.photoSoft,
            ),
          ),
        ],
        FilledButton(
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 46),
            backgroundColor: SketchColors.photo,
          ),
          onPressed: (_exporting || photos.isEmpty) ? null : () => _exportAndSharePhotos(photos),
          child: Text(_exporting ? '正在打包...' : '导出 ${photos.length} 张归档照片 (.zip)'),
        ),
        const SizedBox(height: 10),
        FilledButton.tonalIcon(
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 46),
            backgroundColor: SketchColors.lanSoft,
            foregroundColor: SketchColors.lan,
          ),
          onPressed: (_exporting || photos.isEmpty) ? null : () => _exportAndSendViaLan(photos),
          icon: const Icon(Icons.wifi_tethering_rounded, size: 18),
          label: const Text('打包并通过局域网发送至电脑'),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
          onPressed: (_exporting || photos.isEmpty) ? null : () => _exportAndSaveToFileManager(photos),
          icon: const Icon(Icons.folder_copy_outlined, size: 18, color: SketchColors.files),
          label: const Text('打包并存入文件管理'),
        ),
      ],
    );
  }
}

class _CropFrameOverlayPainter extends CustomPainter {
  final Rect cropRect;

  const _CropFrameOverlayPainter({required this.cropRect});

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
  bool shouldRepaint(covariant _CropFrameOverlayPainter oldDelegate) => oldDelegate.cropRect != cropRect;
}

class _GridPainter extends CustomPainter {
  final Rect rect;

  const _GridPainter({required this.rect});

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
  bool shouldRepaint(covariant _GridPainter oldDelegate) => oldDelegate.rect != rect;
}
