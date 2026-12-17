import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:camera/camera.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart' show Share;

import '../models/models.dart';
import '../services/export_service.dart';
import '../state/app_state.dart';

void _saveAndCropPhoto(String rawPath, String destPath, double? targetAspectRatio) {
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

class PhotoModuleScreen extends StatefulWidget {
  final AppState appState;
  final int initialTab; // 0: 拍摄, 1: 归档, 2: 标签, 3: 导出

  const PhotoModuleScreen({super.key, required this.appState, this.initialTab = 0});

  @override
  State<PhotoModuleScreen> createState() => _PhotoModuleScreenState();
}

class _PhotoModuleScreenState extends State<PhotoModuleScreen> with WidgetsBindingObserver {
  static const List<(String, String)> _ratioOptions = [
    ('4:3', '4:3'),
    ('16:9', '16:9'),
    ('1:1', '1:1'),
    ('full', '全屏'),
  ];

  late int _subTab = widget.initialTab;
  final ExportService _exportService = ExportService();
  bool _nestedExport = true;
  bool _exporting = false;
  bool _showRatioMenu = false;

  // In-app live camera state
  List<CameraDescription> _cameras = [];
  CameraController? _cameraController;
  int _selectedCameraIndex = 0;
  int _cameraSessionId = 0;
  bool _cameraInitializing = false;
  String? _cameraError;
  bool _capturing = false;
  bool _showShutterFlash = false;
  FlashMode _flashMode = FlashMode.auto;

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
    if (_subTab == 0) {
      _initCamera();
    }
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
    });
    if (leavingCamera) {
      _disposeCamera();
    } else if (enteringCamera) {
      _initCamera(cameraIndex: _selectedCameraIndex);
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

  String _ratioLabel(String key) {
    for (final (k, label) in _ratioOptions) {
      if (k == key) return label;
    }
    return '4:3';
  }

  Future<void> _disposeCamera({bool notify = true}) async {
    _cameraSessionId++;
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

      if (_cameras[idx].lensDirection == CameraLensDirection.front && _flashMode == FlashMode.torch) {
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
        msg = '未获得相机权限，请在系统设置中允许相机访问后点击重试';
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
    final nextMode = switch (_flashMode) {
      FlashMode.auto => FlashMode.torch,
      FlashMode.torch => FlashMode.off,
      _ => FlashMode.auto,
    };
    try {
      await ctrl.setFlashMode(nextMode);
      if (mounted) setState(() => _flashMode = nextMode);
      final label = switch (nextMode) {
        FlashMode.auto => '闪光灯：自动',
        FlashMode.torch => '补光灯：常亮开启',
        _ => '闪光灯：关闭',
      };
      _toast(label);
    } catch (_) {
      _toast('当前镜头不支持切换闪光灯');
    }
  }

  Future<void> _switchCamera() async {
    if (_cameras.length < 2 || _cameraInitializing) return;
    final nextIndex = (_selectedCameraIndex + 1) % _cameras.length;
    await _initCamera(cameraIndex: nextIndex);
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
        SnackBar(content: Text(msg), duration: const Duration(milliseconds: 1400)),
      );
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
      final docDir = await getApplicationDocumentsDirectory();
      final photosDir = Directory('${docDir.path}/fieldkit_photos');
      if (!await photosDir.exists()) {
        await photosDir.create(recursive: true);
      }
      final destPath = '${photosDir.path}/photo_${DateTime.now().millisecondsSinceEpoch}.jpg';

      await Isolate.run(() => _saveAndCropPhoto(rawFile.path, destPath, targetRatio));

      try {
        await File(rawFile.path).delete();
      } catch (_) {}

      widget.appState.addPhoto(localPath: destPath);
      final activeTags = widget.appState.selectedTags.where((t) => t.trim().isNotEmpty).toList();
      _toast(activeTags.isEmpty ? '已拍摄并归档' : '已拍摄归档 · ${activeTags.join(' / ')}');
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

  Future<void> _showAddTagDialog(int level) async {
    final tpl = widget.appState.currentTags;
    if (tpl == null) {
      _toast('请先新建或导入标签模板');
      return;
    }
    if (level == 1 && widget.appState.selectedTags[0].isEmpty) {
      _toast('请先添加并选择「${tpl.levels[0]}」');
      return;
    }

    final ctrl = TextEditingController();
    final levelName = tpl.levels[level];
    final val = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('新增「$levelName」', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: TextField(controller: ctrl, autofocus: true, decoration: const InputDecoration(hintText: '输入标签名')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('添加')),
        ],
      ),
    );
    if (val != null && val.trim().isNotEmpty) {
      widget.appState.addTagValue(level, val);
    }
  }

  Future<void> _confirmDeleteTag(int level, String tag) async {
    final tpl = widget.appState.currentTags;
    if (tpl == null) return;
    final levelName = tpl.levels[level];
    final extra = level == 0 ? '（该分类下关联的「${tpl.levels[1]}」也会一并移除）' : '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除「$levelName」标签', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: Text('确认删除标签「$tag」？$extra'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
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

  Future<void> _showCreateTemplateDialog() async {
    final nameCtrl = TextEditingController();
    final l1Ctrl = TextEditingController(text: '区域');
    final l2Ctrl = TextEditingController(text: '点位');
    final l3Ctrl = TextEditingController(text: '设备');
    final l4Ctrl = TextEditingController(text: '状态');

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建标签模板', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                autofocus: true,
                decoration: const InputDecoration(labelText: '模板名称', hintText: '例如：弱电施工 / 机房巡检'),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: TextField(controller: l1Ctrl, decoration: const InputDecoration(labelText: '1级名称'))),
                  const SizedBox(width: 8),
                  Expanded(child: TextField(controller: l2Ctrl, decoration: const InputDecoration(labelText: '2级名称'))),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(child: TextField(controller: l3Ctrl, decoration: const InputDecoration(labelText: '3级名称'))),
                  const SizedBox(width: 8),
                  Expanded(child: TextField(controller: l4Ctrl, decoration: const InputDecoration(labelText: '4级名称'))),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('创建')),
        ],
      ),
    );

    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      widget.appState.createTagTemplate(
        name: nameCtrl.text.trim(),
        levels: [l1Ctrl.text, l2Ctrl.text, l3Ctrl.text, l4Ctrl.text],
      );
      _toast('已创建模板「${nameCtrl.text.trim()}」');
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
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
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
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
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
                await Share.shareXFiles([XFile(f.path)], text: '${tpl.name} 标签模板');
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
                widget.appState.addManagedFile(
                  name: '${tpl.name}_标签模板.json',
                  project: '全局',
                  isGlobal: true,
                  size: '${(await f.length() / 1024).toStringAsFixed(1)} KB',
                  note: '导出自标签模板',
                  localPath: f.path,
                );
                if (mounted) Navigator.pop(ctx);
                _toast('已存入全局文件管理');
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _importTemplate() async {
    final ctrl = TextEditingController();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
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
                final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
                if (res != null && res.files.single.path != null) {
                  try {
                    final raw = await File(res.files.single.path!).readAsString();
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
    );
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
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      widget.appState.deletePhoto(item.id);
      _toast('已删除照片');
    }
  }

  void _showPhotoPreview(PhotoItem item, int index) {
    final tagLabel = item.nonEmptyTags.isEmpty ? '未打标' : item.nonEmptyTags.join(' · ');
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF141418),
        insetPadding: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ClipRRect(
              borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: (item.localPath != null && File(item.localPath!).existsSync())
                    ? InteractiveViewer(child: Image.file(File(item.localPath!), fit: BoxFit.contain))
                    : const SizedBox(
                        height: 220,
                        child: Center(child: Icon(Icons.image_not_supported_outlined, color: Colors.white38, size: 48)),
                      ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tagLabel, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Text(item.buildFilename(index), style: const TextStyle(color: Colors.white60, fontSize: 11, fontFamily: 'monospace')),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _confirmDeletePhoto(item);
                        },
                        child: const Text('删除', style: TextStyle(color: Colors.redAccent)),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('关闭', style: TextStyle(color: Colors.white)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.appState,
      builder: (context, _) {
        final isDark = _subTab == 0;
        return Scaffold(
          backgroundColor: isDark ? const Color(0xFF0A0A0C) : const Color(0xFFF7F8FA),
          appBar: AppBar(
            backgroundColor: isDark ? const Color(0xFF0A0A0C) : const Color(0xFFF7F8FA),
            foregroundColor: isDark ? Colors.white : const Color(0xFF18181B),
            title: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _subTabBtn(0, '拍摄', isDark),
                  _subTabBtn(1, '归档 ${widget.appState.photos.length}', isDark),
                  _subTabBtn(2, '标签', isDark),
                  _subTabBtn(3, '导出', isDark),
                ],
              ),
            ),
            centerTitle: true,
          ),
          body: switch (_subTab) {
            0 => _buildCameraBody(),
            1 => _buildArchiveBody(),
            2 => _buildTagsBody(),
            _ => _buildExportBody(),
          },
        );
      },
    );
  }

  Widget _subTabBtn(int idx, String label, bool isDark) {
    final active = _subTab == idx;
    return GestureDetector(
      onTap: () => _selectSubTab(idx),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 2),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: active ? (isDark ? Colors.white : const Color(0xFF18181B)) : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: active
                ? (isDark ? const Color(0xFF18181B) : Colors.white)
                : (isDark ? const Color(0xFFA1A1AA) : const Color(0xFF71717A)),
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
            SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white70),
            ),
            SizedBox(height: 12),
            Text('正在启动摄像头...', style: TextStyle(color: Colors.white54, fontSize: 12)),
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
            const Icon(Icons.videocam_off_outlined, color: Colors.white38, size: 40),
            const SizedBox(height: 10),
            Text(
              _cameraError ?? '相机未启动',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: () => _initCamera(cameraIndex: _selectedCameraIndex),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: const BorderSide(color: Colors.white30),
              ),
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('重试启动相机', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFramedCameraSurface(AppState st) {
    final activeTagText = st.selectedTags.where((t) => t.trim().isNotEmpty).join(' · ');

    return LayoutBuilder(
      builder: (context, constraints) => Stack(
        fit: StackFit.expand,
        children: [
          _buildLiveViewfinderContent(constraints),

          // 3x3 Rule-of-Thirds Grid Overlay
          if (st.gridEnabled)
            const IgnorePointer(
              child: CustomPaint(painter: _GridPainter()),
            ),

          // Tap-to-Focus Indicator
          if (_focusUiPos != null)
            Positioned(
              left: (_focusUiPos!.dx - 26).clamp(8.0, (constraints.maxWidth - 60).clamp(8.0, double.infinity)),
              top: (_focusUiPos!.dy - 26).clamp(8.0, (constraints.maxHeight - 60).clamp(8.0, double.infinity)),
              child: IgnorePointer(
                child: Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFFACC15), width: 1.6),
                  ),
                ),
              ),
            ),

          // Live Watermark Overlay
          if (st.watermarkEnabled)
            Positioned(
              left: 10,
              bottom: 10,
              right: 10,
              child: IgnorePointer(
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (activeTagText.isNotEmpty)
                          Text(
                            activeTagText,
                            style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w500),
                          ),
                        Text(st.activeProject, style: const TextStyle(color: Colors.white70, fontSize: 10)),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // Subtle Shutter Flash Feedback
          IgnorePointer(
            child: AnimatedOpacity(
              opacity: _showShutterFlash ? 0.55 : 0.0,
              duration: const Duration(milliseconds: 100),
              child: Container(color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCameraBody() {
    final st = widget.appState;
    final tpl = st.currentTags;
    final isLandscape = MediaQuery.of(context).orientation == Orientation.landscape;
    final targetRatio = _resolveTargetAspectRatio(isLandscape);

    final latestPhotoPath =
        (st.photos.isNotEmpty && st.photos.first.localPath != null && File(st.photos.first.localPath!).existsSync())
            ? st.photos.first.localPath!
            : null;

    final flashIcon = switch (_flashMode) {
      FlashMode.torch => Icons.flashlight_on,
      FlashMode.off => Icons.flash_off,
      _ => Icons.flash_auto,
    };

    return Column(
      children: [
        // Adaptive Live In-App Viewfinder with Aspect Ratio Framing
        Expanded(
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 4, 12, 10),
            decoration: BoxDecoration(
              color: const Color(0xFF0E0E12),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.white12),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (targetRatio == null)
                  _buildFramedCameraSurface(st)
                else
                  Center(
                    child: AspectRatio(
                      aspectRatio: targetRatio,
                      child: Container(
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.white12),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: _buildFramedCameraSurface(st),
                      ),
                    ),
                  ),

                // Top-Left Aspect Ratio Selector + Zoom Badge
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
                            height: 30,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.aspect_ratio, size: 14, color: Colors.white),
                                const SizedBox(width: 4),
                                Text(
                                  _ratioLabel(st.cameraAspectRatio),
                                  style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                        )
                      else
                        Container(
                          height: 30,
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          decoration: BoxDecoration(
                            color: Colors.black87,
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
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: st.cameraAspectRatio == key ? Colors.white : Colors.transparent,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      label,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: st.cameraAspectRatio == key ? const Color(0xFF18181B) : Colors.white70,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      if (!_showRatioMenu && (_currentZoom - 1.0).abs() > 0.05) ...[
                        const SizedBox(width: 6),
                        IgnorePointer(
                          child: Container(
                            height: 30,
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: Colors.white12),
                            ),
                            child: Text(
                              '${_currentZoom.toStringAsFixed(1)}x',
                              style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w500),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),

                // Top-Right Viewfinder Controls (Flash, Switch Camera, Grid, Watermark)
                if (!_showRatioMenu)
                  Positioned(
                    top: 10,
                    right: 10,
                    child: Row(
                      children: [
                        _glassIconBtn(
                          icon: flashIcon,
                          active: _flashMode == FlashMode.torch,
                          onTap: _cycleFlashMode,
                        ),
                        if (_cameras.length > 1) ...[
                          const SizedBox(width: 8),
                          _glassIconBtn(
                            icon: Icons.cameraswitch_outlined,
                            active: false,
                            onTap: _switchCamera,
                          ),
                        ],
                        const SizedBox(width: 8),
                        _glassIconBtn(
                          icon: Icons.grid_3x3,
                          active: st.gridEnabled,
                          onTap: st.toggleGrid,
                        ),
                        const SizedBox(width: 8),
                        _glassIconBtn(
                          icon: Icons.branding_watermark_outlined,
                          active: st.watermarkEnabled,
                          onTap: st.toggleWatermark,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),

        // Stacked 4-Row Horizontal Scroll Tag Selector
        if (tpl == null)
          GestureDetector(
            onTap: () => _selectSubTab(2),
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 12),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              decoration: BoxDecoration(
                color: const Color(0xFF141418),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: Colors.white10),
              ),
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.sell_outlined, size: 15, color: Colors.white54),
                  SizedBox(width: 8),
                  Text('暂无标签模板，点击前往「标签」新建或导入', style: TextStyle(color: Colors.white60, fontSize: 12)),
                ],
              ),
            ),
          )
        else
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 12),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF141418),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.white10),
            ),
            child: Column(
              children: [
                for (final (lvl, name, opts) in [
                  (0, tpl.levels[0], tpl.l1),
                  (1, tpl.levels[1], tpl.getL2Options(st.selectedTags[0])),
                  (2, tpl.levels[2], tpl.l3),
                  (3, tpl.levels[3], tpl.l4),
                ])
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 34,
                          child: Text(
                            name,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Color(0xFF71717A), fontSize: 11),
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
                                    onLongPress: () => _confirmDeleteTag(lvl, opt),
                                    child: Container(
                                      margin: const EdgeInsets.only(right: 6),
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                      decoration: BoxDecoration(
                                        color: st.selectedTags[lvl] == opt ? Colors.white.withOpacity(0.16) : Colors.transparent,
                                        borderRadius: BorderRadius.circular(8),
                                        border: st.selectedTags[lvl] == opt ? Border.all(color: Colors.white24) : null,
                                      ),
                                      child: Text(
                                        opt,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: st.selectedTags[lvl] == opt ? Colors.white : const Color(0xFFA1A1AA),
                                          fontWeight: st.selectedTags[lvl] == opt ? FontWeight.w600 : FontWeight.normal,
                                        ),
                                      ),
                                    ),
                                  ),
                                GestureDetector(
                                  onTap: () => _showAddTagDialog(lvl),
                                  child: Container(
                                    height: 24,
                                    padding: EdgeInsets.symmetric(horizontal: opts.isEmpty ? 8 : 5),
                                    decoration: BoxDecoration(
                                      color: Colors.white10,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.add, size: 14, color: Colors.white70),
                                        if (opts.isEmpty) ...[
                                          const SizedBox(width: 3),
                                          Text(
                                            lvl == 1 && st.selectedTags[0].isEmpty ? '先选${tpl.levels[0]}' : '添加',
                                            style: const TextStyle(fontSize: 10, color: Colors.white54),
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
                  ),
              ],
            ),
          ),

        // Shutter Bar
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 14, 28, 18),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              InkWell(
                onTap: () => _selectSubTab(1),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: Colors.white10,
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
                          '${st.photos.length}',
                          style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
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
                    width: 64,
                    height: 64,
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2.5),
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _capturing ? Colors.white70 : Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                onPressed: () => _selectSubTab(3),
                style: IconButton.styleFrom(backgroundColor: Colors.white10, foregroundColor: Colors.white),
                icon: const Icon(Icons.download_outlined),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _glassIconBtn({required IconData icon, required bool active, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: active ? Colors.white : Colors.black54,
          shape: BoxShape.circle,
          border: Border.all(color: active ? Colors.white : Colors.white24),
        ),
        child: Icon(icon, size: 15, color: active ? const Color(0xFF18181B) : Colors.white),
      ),
    );
  }

  Widget _buildArchiveBody() {
    final photos = widget.appState.photos;
    if (photos.isEmpty) {
      return const Center(child: Text('暂无已拍摄的归档照片', style: TextStyle(color: Color(0xFFA1A1AA))));
    }
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: photos.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, i) {
        final p = photos[i];
        final tagTitle = p.nonEmptyTags.isEmpty ? '未打标照片' : p.nonEmptyTags.join(' / ');
        return InkWell(
          onTap: () => _showPhotoPreview(p, i),
          borderRadius: BorderRadius.circular(14),
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFE4E4E7)),
            ),
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(color: const Color(0xFFF4F4F5), borderRadius: BorderRadius.circular(10)),
                  clipBehavior: Clip.antiAlias,
                  child: (p.localPath != null && File(p.localPath!).existsSync())
                      ? Image.file(File(p.localPath!), fit: BoxFit.cover)
                      : const Icon(Icons.image_outlined, color: Color(0xFFA1A1AA)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(tagTitle, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Text(p.buildFilename(i), style: const TextStyle(fontSize: 11, color: Color(0xFF71717A), fontFamily: 'monospace')),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '删除照片',
                  icon: const Icon(Icons.delete_outline, size: 19, color: Color(0xFFA1A1AA)),
                  onPressed: () => _confirmDeletePhoto(p),
                ),
              ],
            ),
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
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('标签模板', style: TextStyle(fontSize: 13, color: Color(0xFF71717A), fontWeight: FontWeight.w500)),
            Wrap(
              spacing: 6,
              children: [
                OutlinedButton.icon(
                  onPressed: _showCreateTemplateDialog,
                  icon: const Icon(Icons.add, size: 14),
                  label: const Text('新建', style: TextStyle(fontSize: 12)),
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10)),
                ),
                OutlinedButton.icon(
                  onPressed: _importTemplate,
                  icon: const Icon(Icons.upload, size: 14),
                  label: const Text('导入', style: TextStyle(fontSize: 12)),
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10)),
                ),
                OutlinedButton.icon(
                  onPressed: tpl == null ? null : _exportTemplate,
                  icon: const Icon(Icons.download, size: 14),
                  label: const Text('导出', style: TextStyle(fontSize: 12)),
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10)),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (st.tagTemplates.isEmpty)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFE4E4E7)),
            ),
            child: Column(
              children: [
                const Text('暂无标签模板', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                const Text('可新建自定义四级标签模板，或导入已有 .json 模板', style: TextStyle(fontSize: 12, color: Color(0xFF71717A))),
                const SizedBox(height: 14),
                FilledButton.icon(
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
                    label: Text(entry.value.name, style: TextStyle(fontSize: 12, color: active ? Colors.white : const Color(0xFF52525B))),
                    selected: active,
                    selectedColor: const Color(0xFF18181B),
                    backgroundColor: Colors.white,
                    showCheckmark: false,
                    deleteIcon: Icon(Icons.close, size: 15, color: active ? Colors.white70 : const Color(0xFF71717A)),
                    onDeleted: () => _confirmDeleteTemplate(entry.key, entry.value.name),
                    onSelected: (_) => st.switchTagTemplate(entry.key),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 14),
          if (tpl != null)
            for (int lvl = 0; lvl < 4; lvl++) ...[
              Builder(
                builder: (_) {
                  final items = switch (lvl) {
                    0 => tpl.l1,
                    1 => tpl.getL2Options(st.selectedTags[0]),
                    2 => tpl.l3,
                    _ => tpl.l4,
                  };
                  final subtitle = (lvl == 1 && st.selectedTags[0].isNotEmpty) ? '（所属：${st.selectedTags[0]}）' : '';
                  return Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFFE4E4E7)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: Text(
                                '${lvl + 1}级 · ${tpl.levels[lvl]}$subtitle',
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                              ),
                            ),
                            TextButton(
                              onPressed: () => _showAddTagDialog(lvl),
                              child: const Text('+ 新增', style: TextStyle(fontSize: 12)),
                            ),
                          ],
                        ),
                        if (items.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              lvl == 1 && st.selectedTags[0].isEmpty
                                  ? '请先在1级添加并点击选中「${tpl.levels[0]}」后再维护2级标签'
                                  : '暂无标签，点击右上角「+ 新增」添加',
                              style: const TextStyle(fontSize: 12, color: Color(0xFFA1A1AA)),
                            ),
                          )
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: items.map((t) {
                              final selected = st.selectedTags[lvl] == t;
                              return InputChip(
                                label: Text(
                                  t,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: selected ? Colors.white : const Color(0xFF27272A),
                                  ),
                                ),
                                selected: selected,
                                showCheckmark: false,
                                selectedColor: const Color(0xFF18181B),
                                backgroundColor: const Color(0xFFF4F4F5),
                                deleteIcon: Icon(
                                  Icons.close,
                                  size: 15,
                                  color: selected ? Colors.white70 : const Color(0xFF71717A),
                                ),
                                onSelected: (_) => st.selectTag(lvl, t),
                                onDeleted: () => _confirmDeleteTag(lvl, t),
                              );
                            }).toList(),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ],
        ],
      ],
    );
  }

  Widget _buildExportBody() {
    final photos = widget.appState.photos;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE4E4E7)),
            ),
            child: Column(
              children: [
                RadioListTile<bool>(
                  value: false,
                  groupValue: _nestedExport,
                  title: const Text('扁平标签命名', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: const Text('区域_点位_设备_状态_日期_序号.jpg', style: TextStyle(fontSize: 11)),
                  onChanged: (v) => setState(() => _nestedExport = v ?? false),
                ),
                const Divider(height: 1),
                RadioListTile<bool>(
                  value: true,
                  groupValue: _nestedExport,
                  title: const Text('层级目录压缩包 (.zip)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: const Text('按 区域/点位/设备/状态 自动建立嵌套目录', style: TextStyle(fontSize: 11)),
                  onChanged: (v) => setState(() => _nestedExport = v ?? true),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: (_exporting || photos.isEmpty)
                ? null
                : () async {
                    setState(() => _exporting = true);
                    try {
                      final zipFile = await _exportService.buildPhotoArchiveZip(
                        projectName: widget.appState.activeProject,
                        photos: photos,
                        nestedFolders: _nestedExport,
                      );
                      await Share.shareXFiles([XFile(zipFile.path)], text: '工勘照片归档包');
                    } finally {
                      if (mounted) setState(() => _exporting = false);
                    }
                  },
            child: Text(_exporting ? '正在打包...' : '导出 ${photos.length} 张归档照片 (.zip)'),
          ),
        ],
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  const _GridPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withOpacity(0.28)
      ..strokeWidth = 0.8;

    final dx = size.width / 3;
    final dy = size.height / 3;

    canvas.drawLine(Offset(dx, 0), Offset(dx, size.height), paint);
    canvas.drawLine(Offset(dx * 2, 0), Offset(dx * 2, size.height), paint);
    canvas.drawLine(Offset(0, dy), Offset(size.width, dy), paint);
    canvas.drawLine(Offset(0, dy * 2), Offset(size.width, dy * 2), paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
