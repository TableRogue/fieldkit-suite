import 'dart:io';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams, XFile;

import '../../models/models.dart';
import '../../services/export_service.dart';
import '../../services/file_storage_service.dart';
import '../../services/lan_service.dart';
import '../../services/photo_crop_service.dart';
import '../../state/app_state.dart';
import '../../theme/sketch_theme.dart';
import '../../widgets/sketch_widgets.dart';
import '../lan_screen.dart';
import 'photo_shared.dart';

class PhotoExportTab extends StatefulWidget {
  final AppState appState;

  const PhotoExportTab({super.key, required this.appState});

  @override
  State<PhotoExportTab> createState() => _PhotoExportTabState();
}

class _PhotoExportTabState extends State<PhotoExportTab> {
  final ExportService _exportService = ExportService();
  final LanService _lanService = LanService();
  bool _nestedExport = true;
  bool _exporting = false;
  double? _exportProgress;
  String? _exportStatus;

  Future<File?> _buildArchiveZipSafe(List<PhotoItem> photos) async {
    setState(() {
      _exporting = true;
      _exportProgress = null;
      _exportStatus = '正在等待照片处理完成...';
    });
    try {
      await PhotoProcessingQueue.instance.waitAll();
      if (mounted) {
        setState(() => _exportStatus = '正在后台流式打包 ${photos.length} 张照片...');
      }
      final ordered = photos.reversed.toList();
      return await _exportService.buildPhotoArchiveZip(
        projectName: widget.appState.activeProject,
        photos: ordered,
        nestedFolders: _nestedExport,
      );
    } catch (e) {
      if (mounted) showPhotoToast(context, '打包失败：$e');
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
    if (zipFile == null || !mounted) return;
    await SharePlus.instance.share(
      ShareParams(files: [XFile(zipFile.path)], text: '${widget.appState.activeProject} 照片归档包'),
    );
  }

  Future<void> _exportAndSendViaLan(List<PhotoItem> photos) async {
    final dev = widget.appState.activeLanDevice;
    if (dev == null) {
      showPhotoToast(context, '请先在「局域网传输」中连接 Windows 终端');
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => LanScreen(appState: widget.appState, initialTab: 1)),
      );
      return;
    }
    final zipFile = await _buildArchiveZipSafe(photos);
    if (zipFile == null || !mounted) return;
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
        senderId: widget.appState.deviceId,
        project: widget.appState.activeProject,
        onProgress: (sent, total) {
          if (!mounted || total <= 0) return;
          setState(() {
            _exportProgress = (sent / total).clamp(0.0, 1.0);
          });
        },
      );
      if (mounted) showPhotoToast(context, '已发送归档包至 ${dev.name}');
    } on LanAuthException {
      if (mounted) {
        showPhotoToast(context, '需要配对码验证，请前往「局域网传输」输入 PIN');
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => LanScreen(appState: widget.appState)),
        );
      }
    } catch (_) {
      if (mounted) showPhotoToast(context, '局域网发送失败：请检查与 ${dev.name} 的连接');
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
    if (zipFile == null || !mounted) return;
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
    if (mounted) showPhotoToast(context, '归档包已存入文件管理');
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.appState;
    final photos = st.currentProjectPhotos;
    final levelNames = st.currentTags?.levelNames ?? const ['标签'];
    final flatPreview = '${levelNames.join('_')}_日期_序号.jpg';
    final nestedPreview = '按 ${levelNames.join('/')} 建目录，文件沿用扁平命名';

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        PhotoProjectContextBar(appState: st, trailingText: '共 ${photos.length} 张'),
        const SizedBox(height: 12),
        SketchCard(
          accentStripeColor: SketchColors.photo,
          child: RadioGroup<bool>(
            groupValue: _nestedExport,
            onChanged: (v) {
              if (v != null) setState(() => _nestedExport = v);
            },
            child: Column(
              children: [
                RadioListTile<bool>(
                  value: true,
                  activeColor: SketchColors.photo,
                  title: const Text('层级目录压缩包 (.zip)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                  subtitle: Text(nestedPreview, style: const TextStyle(fontSize: 12, color: SketchColors.muted)),
                ),
                const Divider(height: 1),
                RadioListTile<bool>(
                  value: false,
                  activeColor: SketchColors.photo,
                  title: const Text('扁平标签命名', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                  subtitle: Text(flatPreview, style: const TextStyle(fontSize: 12, color: SketchColors.muted)),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        if (_exportStatus != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: SketchLoadingBanner(
              label: _exportStatus!,
              progress: _exportProgress,
              accentColor: SketchColors.photo,
              fillColor: SketchColors.photoSoft,
            ),
          ),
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
