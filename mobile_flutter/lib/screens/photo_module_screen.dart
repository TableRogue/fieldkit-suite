import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams;

import '../models/models.dart';
import '../services/export_service.dart';
import '../services/photo_crop_service.dart';
import '../state/app_state.dart';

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
  FlashMode _flashMode = FlashMode.off;
  Directory? _photosDir;
  final Set<Future<void>> _pendingCrops = {};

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
    final docDir = await getApplicationDocumentsDirectory();
    final dir = Directory('${docDir.path}/fieldkit_photos');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _photosDir = dir;
    return dir;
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

      try {
        await controller.setJpegImageQuality(85);
      } catch (_) {}

      try {
        if (await controller.isZeroShutterLagSupported()) {
          await controller.setZeroShutterLagEnabled(true);
        }
      } catch (_) {}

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

  Future<void> _toggleTorch() async {
    final ctrl = _cameraController;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    if (_cameras.isNotEmpty &&
        _cameras[_selectedCameraIndex].lensDirection == CameraLensDirection.front) {
      _toast('前置镜头不支持补光灯');
      return;
    }
    final nextMode = _flashMode == FlashMode.torch ? FlashMode.off : FlashMode.torch;
    try {
      await ctrl.setFlashMode(nextMode);
      if (mounted) setState(() => _flashMode = nextMode);
      _toast(nextMode == FlashMode.torch ? '补光灯：常亮已开启' : '补光灯：已关闭');
    } catch (_) {
      _toast('当前镜头不支持补光灯');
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
      final photosDir = await _ensurePhotosDir();
      final destPath = '${photosDir.path}/photo_${DateTime.now().millisecondsSinceEpoch}.jpg';

      await moveCapturedFileFast(
        rawPath: rawFile.path,
        destPath: destPath,
      );

      widget.appState.addPhoto(localPath: destPath);
      final activeTags = widget.appState.selectedTags.where((t) => t.trim().isNotEmpty).toList();
      _toast(activeTags.isEmpty ? '已拍摄并归档' : '已拍摄归档 · ${activeTags.join(' / ')}');

      if (targetRatio != null) {
        late final Future<void> cropFuture;
        cropFuture = cropPhotoInPlaceInIsolate(
          filePath: destPath,
          targetAspectRatio: targetRatio,
        ).then((updated) async {
          if (updated) {
            await FileImage(File(destPath)).evict();
            if (mounted) setState(() {});
          }
        }).catchError((_) {}).whenComplete(() {
          _pendingCrops.remove(cropFuture);
        });
        _pendingCrops.add(cropFuture);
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
    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      widget.appState.addTemplateLevel(nameCtrl.text.trim(), shared: shared);
      _toast('已新增层级「${nameCtrl.text.trim()}」');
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
        content: TextField(controller: ctrl, autofocus: true, decoration: const InputDecoration(hintText: '输入新的层级名称')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('保存')),
        ],
      ),
    );
    if (res != null && res.trim().isNotEmpty && res.trim() != oldName) {
      widget.appState.renameTemplateLevel(levelIndex, res.trim());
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
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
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
                          style: const TextStyle(fontSize: 12, color: Color(0xFF71717A), fontWeight: FontWeight.w500)),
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
                            child: Text('${i + 1}级', style: const TextStyle(fontSize: 12, color: Color(0xFF71717A))),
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
                              icon: const Icon(Icons.remove_circle_outline, size: 18, color: Colors.redAccent),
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

    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      widget.appState.createTagTemplate(
        name: nameCtrl.text.trim(),
        levelNames: names.isNotEmpty ? names : ['区域'],
      );
      _toast('已创建模板「${nameCtrl.text.trim()}」');
    }
    nameCtrl.dispose();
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
                widget.appState.addManagedFile(
                  name: '${tpl.name}_标签模板.json',
                  project: '全局',
                  isGlobal: true,
                  size: '${(await f.length() / 1024).toStringAsFixed(1)} KB',
                  note: '导出自「${widget.appState.activeProject}」标签模板',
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

  Widget _buildCameraBody() {
    final st = widget.appState;
    final tpl = st.currentTags;
    final isLandscape = MediaQuery.of(context).orientation == Orientation.landscape;
    final targetRatio = _resolveTargetAspectRatio(isLandscape);
    final activeTagText = st.selectedTags.where((t) => t.trim().isNotEmpty).join(' · ');

    final projectPhotos = st.currentProjectPhotos;
    final latestPhotoPath =
        (projectPhotos.isNotEmpty && projectPhotos.first.localPath != null && File(projectPhotos.first.localPath!).existsSync())
            ? projectPhotos.first.localPath!
            : null;

    final isTorchOn = _flashMode == FlashMode.torch;
    final flashIcon = isTorchOn ? Icons.flashlight_on : Icons.flashlight_off;

    return Column(
      children: [
        // Full-Bleed Live In-App Viewfinder (no harsh black bars for any aspect ratio)
        Expanded(
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 4, 12, 10),
            decoration: BoxDecoration(
              color: const Color(0xFF141418),
              borderRadius: BorderRadius.circular(18),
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
                    // 1. Always full-bleed live camera feed
                    _buildLiveViewfinderContent(constraints),

                    // 2. Translucent "view outside the frame" crop guide (when not in full mode)
                    if (showCropGuide)
                      IgnorePointer(
                        child: CustomPaint(
                          painter: _CropFrameOverlayPainter(cropRect: cropRect),
                        ),
                      ),

                    // 3. 3x3 Rule-of-Thirds Grid inside active capture frame
                    if (st.gridEnabled)
                      IgnorePointer(
                        child: CustomPaint(painter: _GridPainter(rect: cropRect)),
                      ),

                    // 4. Tap-to-Focus Indicator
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
                              border: Border.all(color: const Color(0xFFFACC15), width: 1.6),
                            ),
                          ),
                        ),
                      ),

                    // 5. Top-Left Aspect Ratio Selector + Zoom Badge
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

                    // 6. Top-Right Viewfinder Controls (Flash, Switch Camera, Grid, Watermark)
                    if (!_showRatioMenu)
                      Positioned(
                        top: 10,
                        right: 10,
                        child: Row(
                          children: [
                            _glassIconBtn(
                              icon: flashIcon,
                              active: isTorchOn,
                              onTap: _toggleTorch,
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

                    // 7. Live Watermark Overlay inside active frame
                    if (st.watermarkEnabled)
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

                    // 8. Subtle Shutter Flash Feedback
                    IgnorePointer(
                      child: AnimatedOpacity(
                        opacity: _showShutterFlash ? 0.55 : 0.0,
                        duration: const Duration(milliseconds: 100),
                        child: Container(color: Colors.white),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),

        // Dynamic N-Row Horizontal Scroll Tag Selector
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
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF141418),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.white10),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 164),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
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
                                  width: 40,
                                  child: Text(
                                    levelItem.name,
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
                                                color: selectedVal == opt ? Colors.white.withOpacity(0.16) : Colors.transparent,
                                                borderRadius: BorderRadius.circular(8),
                                                border: selectedVal == opt ? Border.all(color: Colors.white24) : null,
                                              ),
                                              child: Text(
                                                opt,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: selectedVal == opt ? Colors.white : const Color(0xFFA1A1AA),
                                                  fontWeight: selectedVal == opt ? FontWeight.w600 : FontWeight.normal,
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
                                                    missingParent != null ? '先选$missingParent' : '添加',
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
                          );
                        },
                      ),
                  ],
                ),
              ),
            ),
          ),

        // Shutter Bar
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 12, 28, 16),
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
                          '${projectPhotos.length}',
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

  Widget _buildProjectContextBar(String projectName, {String? trailingText}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE4E4E7)),
      ),
      child: Row(
        children: [
          const Icon(Icons.folder_outlined, size: 15, color: Color(0xFF52525B)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '当前项目：$projectName',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: Color(0xFF27272A)),
            ),
          ),
          if (trailingText != null) ...[
            const SizedBox(width: 8),
            Text(
              trailingText,
              style: const TextStyle(fontSize: 11, color: Color(0xFF71717A)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildArchiveBody() {
    final st = widget.appState;
    final photos = st.currentProjectPhotos;
    if (photos.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '当前项目「${st.activeProject}」暂无已拍摄的归档照片',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Color(0xFFA1A1AA)),
          ),
        ),
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: _buildProjectContextBar(st.activeProject, trailingText: '共 ${photos.length} 张'),
        ),
        Expanded(
          child: ListView.separated(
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
          ),
        ),
      ],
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
                const Text('可自由新建任意层级的标签模板，或导入已有 .json 模板', style: TextStyle(fontSize: 12, color: Color(0xFF71717A))),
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
                    label: Text(
                      '${entry.value.name} (${entry.value.levelCount}级)',
                      style: TextStyle(fontSize: 12, color: active ? Colors.white : const Color(0xFF52525B)),
                    ),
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
          if (tpl != null) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '树状层级配置（共 ${tpl.levelCount} 级）',
                  style: const TextStyle(fontSize: 13, color: Color(0xFF71717A), fontWeight: FontWeight.w500),
                ),
                TextButton.icon(
                  onPressed: _showAddLevelDialog,
                  icon: const Icon(Icons.add, size: 15),
                  label: const Text('新增层级', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            // Active tree branch path breadcrumb
            Builder(
              builder: (_) {
                final activePath = <String>[];
                for (int i = 0; i < tpl.levelCount; i++) {
                  final v = i < st.selectedTags.length ? st.selectedTags[i].trim() : '';
                  if (v.isNotEmpty) activePath.add(v);
                }
                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF4F4F5),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.account_tree_outlined, size: 14, color: Color(0xFF52525B)),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          activePath.isEmpty ? '当前路径：未选中节点（点击下方标签切换分支）' : '当前路径：${activePath.join(' › ')}',
                          style: const TextStyle(fontSize: 12, color: Color(0xFF27272A), fontWeight: FontWeight.w500),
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
                          children: [
                            Expanded(
                              child: Text(
                                '${lvl + 1}级 · ${levelItem.name}$subtitle',
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                              ),
                            ),
                            IconButton(
                              tooltip: '重命名层级',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.edit_outlined, size: 16, color: Color(0xFF71717A)),
                              onPressed: () => _showRenameLevelDialog(lvl),
                            ),
                            if (tpl.levelCount > 1)
                              IconButton(
                                tooltip: '删除层级',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                                onPressed: () => _confirmDeleteLevel(lvl),
                              ),
                            TextButton(
                              onPressed: () => _showAddTagDialog(lvl),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: const Text('+ 标签', style: TextStyle(fontSize: 12)),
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
                                      onChanged: (v) => st.toggleTemplateLevelShared(lvl, v),
                                    ),
                                  ),
                                ),
                                Text(
                                  levelItem.shared ? '跨分支通用（所有上级共用）' : '树状归属（仅属于当前上级分支）',
                                  style: const TextStyle(fontSize: 11, color: Color(0xFF71717A)),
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
                              style: const TextStyle(fontSize: 12, color: Color(0xFFA1A1AA)),
                            ),
                          )
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: items.map((t) {
                              final selected = selectedVal == t;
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
              padding: EdgeInsets.fromLTRB(depth * 18.0 + 4, 5, 6, 5),
              child: Row(
                children: [
                  Text(
                    depth == 0 ? '● ' : (isLast ? '└─ ' : '├─ '),
                    style: TextStyle(
                      fontSize: 12,
                      fontFamily: 'monospace',
                      color: isOnSelectedBranch ? const Color(0xFF18181B) : const Color(0xFFA1A1AA),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: isOnSelectedBranch ? const Color(0xFF18181B) : const Color(0xFFF4F4F5),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      node.name,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: isOnSelectedBranch ? FontWeight.w600 : FontWeight.normal,
                        color: isOnSelectedBranch ? Colors.white : const Color(0xFF27272A),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(levelTag, style: const TextStyle(fontSize: 10, color: Color(0xFFA1A1AA))),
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

    return Container(
      margin: const EdgeInsets.only(top: 4, bottom: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE4E4E7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.account_tree_outlined, size: 15, color: Color(0xFF52525B)),
              SizedBox(width: 6),
              Text('树状结构总览（点击节点定位分支）', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF52525B))),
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

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildProjectContextBar(st.activeProject, trailingText: '共 ${photos.length} 张'),
          const SizedBox(height: 12),
          Material(
            color: Colors.white,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: Color(0xFFE4E4E7)),
            ),
            child: Column(
              children: [
                RadioListTile<bool>(
                  value: true,
                  groupValue: _nestedExport,
                  title: const Text('层级目录压缩包 (.zip)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: Text(nestedPreview, style: const TextStyle(fontSize: 11)),
                  onChanged: (v) => setState(() => _nestedExport = v ?? true),
                ),
                const Divider(height: 1),
                RadioListTile<bool>(
                  value: false,
                  groupValue: _nestedExport,
                  title: const Text('扁平标签命名', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  subtitle: Text(flatPreview, style: const TextStyle(fontSize: 11)),
                  onChanged: (v) => setState(() => _nestedExport = v ?? false),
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
                      if (_pendingCrops.isNotEmpty) {
                        await Future.wait(List<Future<void>>.from(_pendingCrops));
                      }
                      final zipFile = await _exportService.buildPhotoArchiveZip(
                        projectName: st.activeProject,
                        photos: photos,
                        nestedFolders: _nestedExport,
                      );
                      await SharePlus.instance.share(
                        ShareParams(files: [XFile(zipFile.path)], text: '${st.activeProject} 照片归档包'),
                      );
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

class _CropFrameOverlayPainter extends CustomPainter {
  final Rect cropRect;

  const _CropFrameOverlayPainter({required this.cropRect});

  @override
  void paint(Canvas canvas, Size size) {
    final fullPath = Path()..addRect(Offset.zero & size);
    final holePath = Path()..addRect(cropRect);
    final veilPath = Path.combine(PathOperation.difference, fullPath, holePath);

    // Subtle translucent dim outside crop frame (keeps live preview visible, no solid black bars)
    final veilPaint = Paint()..color = Colors.black.withOpacity(0.42);
    canvas.drawPath(veilPath, veilPaint);

    // Thin frame hairline
    final borderPaint = Paint()
      ..color = Colors.white.withOpacity(0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawRect(cropRect, borderPaint);

    // Crisp corner brackets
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

    // Top-left
    canvas.drawLine(Offset(l, t + len), Offset(l, t), cornerPaint);
    canvas.drawLine(Offset(l, t), Offset(l + len, t), cornerPaint);
    // Top-right
    canvas.drawLine(Offset(r - len, t), Offset(r, t), cornerPaint);
    canvas.drawLine(Offset(r, t), Offset(r, t + len), cornerPaint);
    // Bottom-left
    canvas.drawLine(Offset(l, b - len), Offset(l, b), cornerPaint);
    canvas.drawLine(Offset(l, b), Offset(l + len, b), cornerPaint);
    // Bottom-right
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
      ..color = Colors.white.withOpacity(0.30)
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
