import 'dart:async';
import 'dart:isolate';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/qr_decode_service.dart';
import '../theme/sketch_theme.dart';
import '../widgets/sketch_widgets.dart';

/// Offline QR scanner backed by `camera` + pure-Dart `zxing2` (no GMS needed).
/// Pops with the decoded QR text string when recognized.
class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key});

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> with WidgetsBindingObserver {
  CameraController? _controller;
  bool _initializing = true;
  bool _torchOn = false;
  bool _decoding = false;
  bool _found = false;
  String? _error;
  DateTime _lastAttempt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initScanner();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _disposeController();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      _disposeController();
    } else if (state == AppLifecycleState.resumed && !_found) {
      _initScanner();
    }
  }

  Future<void> _disposeController() async {
    final ctrl = _controller;
    _controller = null;
    if (ctrl != null) {
      try {
        if (ctrl.value.isStreamingImages) {
          await ctrl.stopImageStream();
        }
      } catch (_) {}
      try {
        if (_torchOn) {
          await ctrl.setFlashMode(FlashMode.off);
        }
      } catch (_) {}
      try {
        await ctrl.dispose();
      } catch (_) {}
    }
  }

  Future<void> _initScanner() async {
    if (mounted) {
      setState(() {
        _initializing = true;
        _error = null;
      });
    }
    try {
      final cameras = await availableCameras();
      if (!mounted) return;
      if (cameras.isEmpty) {
        setState(() {
          _initializing = false;
          _error = '未检测到可用摄像头';
        });
        return;
      }
      final backIdx = cameras.indexWhere((c) => c.lensDirection == CameraLensDirection.back);
      final chosen = backIdx >= 0 ? cameras[backIdx] : cameras.first;
      final ctrl = CameraController(
        chosen,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await ctrl.initialize();
      if (!mounted) {
        await ctrl.dispose();
        return;
      }
      _controller = ctrl;
      setState(() => _initializing = false);
      await ctrl.startImageStream(_onCameraFrame);
    } on CameraException catch (e) {
      if (!mounted) return;
      String msg = '启动扫码相机失败：${e.description ?? e.code}';
      if (e.code == 'CameraAccessDenied' ||
          e.code == 'CameraAccessDeniedWithoutPrompt' ||
          e.code == 'cameraPermission') {
        msg = '未获得相机权限，请在系统设置中允许访问相机后重试';
      }
      setState(() {
        _initializing = false;
        _error = msg;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _error = '启动扫码异常：$e';
      });
    }
  }

  void _onCameraFrame(CameraImage image) {
    if (_found || _decoding || image.planes.isEmpty) return;
    final now = DateTime.now();
    if (now.difference(_lastAttempt).inMilliseconds < 240) return;
    _lastAttempt = now;
    _decoding = true;

    final plane = image.planes.first;
    final yBytes = Uint8List.fromList(plane.bytes);
    final width = image.width;
    final height = image.height;
    final bytesPerRow = plane.bytesPerRow;

    unawaited(
      Isolate.run(
        () => QrDecodeService.decodeQrFromYuvPlane(
          yBytes: yBytes,
          width: width,
          height: height,
          bytesPerRow: bytesPerRow,
        ),
      ).then((decoded) async {
        if (decoded != null && decoded.isNotEmpty && !_found && mounted) {
          _found = true;
          HapticFeedback.mediumImpact();
          await _disposeController();
          if (mounted) {
            Navigator.of(context).pop(decoded);
          }
        }
      }).catchError((_) {}).whenComplete(() {
        _decoding = false;
      }),
    );
  }

  Future<void> _toggleTorch() async {
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    final next = !_torchOn;
    try {
      await ctrl.setFlashMode(next ? FlashMode.torch : FlashMode.off);
      if (mounted) setState(() => _torchOn = next);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _controller;
    return Scaffold(
      backgroundColor: SketchColors.darkCanvas,
      appBar: AppBar(
        backgroundColor: SketchColors.darkCanvas,
        foregroundColor: SketchColors.surface,
        title: const Text('扫码连接终端', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        actions: [
          if (ctrl != null && ctrl.value.isInitialized)
            IconButton(
              tooltip: _torchOn ? '关闭补光' : '开启补光',
              icon: Icon(_torchOn ? Icons.flashlight_on : Icons.flashlight_off),
              onPressed: _toggleTorch,
            ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (ctrl != null && ctrl.value.isInitialized)
            FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                width: ctrl.value.previewSize?.height ?? 720,
                height: ctrl.value.previewSize?.width ?? 1280,
                child: CameraPreview(ctrl),
              ),
            )
          else if (_initializing)
            const Center(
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
                  Text('正在启动扫码镜头...', style: TextStyle(color: Color(0xFFD6CEC2), fontSize: 13)),
                ],
              ),
            )
          else
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.qr_code_scanner, size: 48, color: Color(0xFFB5AA9A)),
                    const SizedBox(height: 12),
                    Text(
                      _error ?? '相机不可用',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Color(0xFFD6CEC2), fontSize: 13, height: 1.5),
                    ),
                    const SizedBox(height: 14),
                    OutlinedButton.icon(
                      onPressed: _initScanner,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: SketchColors.surface,
                        backgroundColor: SketchColors.darkPanel,
                        side: const BorderSide(color: Color(0xFF6B6257)),
                      ),
                      icon: const Icon(Icons.refresh, size: 16),
                      label: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),

          if (ctrl != null && ctrl.value.isInitialized)
            IgnorePointer(
              child: Center(
                child: Container(
                  width: 240,
                  height: 240,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: SketchColors.notes, width: 2.4),
                  ),
                ),
              ),
            ),

          Positioned(
            left: 20,
            right: 20,
            bottom: 36,
            child: IgnorePointer(
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: const Text(
                    '对准 Windows 终端页面的二维码即可自动识别配对',
                    style: TextStyle(color: SketchColors.surface, fontSize: 12),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
