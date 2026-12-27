import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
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

class PhotoArchiveTab extends StatefulWidget {
  final AppState appState;

  const PhotoArchiveTab({super.key, required this.appState});

  @override
  State<PhotoArchiveTab> createState() => _PhotoArchiveTabState();
}

class _PhotoArchiveTabState extends State<PhotoArchiveTab> {
  final ExportService _exportService = ExportService();
  final LanService _lanService = LanService();
  final TextEditingController _archiveSearchCtrl = TextEditingController();

  String _archiveSearch = '';
  String _archiveViewMode = 'list'; // 'list' | 'grid' | 'tree'
  bool _multiSelectMode = false;
  final Set<String> _selectedPhotoIds = {};
  bool _importingGallery = false;
  String? _importGalleryStatus;
  bool _exporting = false;
  String? _exportStatus;
  bool _sendingSinglePhoto = false;

  @override
  void dispose() {
    _archiveSearchCtrl.dispose();
    super.dispose();
  }

  DateTime? _parsePhotoDateTime(PhotoItem item) {
    if (item.dateCompact.length != 8) return null;
    final y = int.tryParse(item.dateCompact.substring(0, 4));
    final m = int.tryParse(item.dateCompact.substring(4, 6));
    final d = int.tryParse(item.dateCompact.substring(6, 8));
    if (y == null || m == null || d == null) return null;
    int hh = 0;
    int mm = 0;
    final parts = item.timestamp.split(':');
    if (parts.length >= 2) {
      hh = int.tryParse(parts[0]) ?? 0;
      mm = int.tryParse(parts[1]) ?? 0;
    }
    return DateTime(y, m, d, hh, mm);
  }

  Future<void> _importGalleryPhotos() async {
    if (_importingGallery) return;
    final pickedList = await FilePicker.pickFiles(type: FileType.image);
    if (pickedList.isEmpty || !mounted) return;

    setState(() {
      _importingGallery = true;
      _importGalleryStatus = '正在导入 ${pickedList.length} 张相册照片...';
    });

    int imported = 0;
    final snapshotTags = List<String>.from(widget.appState.selectedTags);
    final snapshotProject = widget.appState.activeProject;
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
        final dst = await FileStorageService.copyToPhotosStorage(src, preferredName: picked.name);
        String? origPath;
        if (shouldWatermark) {
          try {
            final origFile = await FileStorageService.copyToPhotoOriginalsStorage(src, preferredName: picked.name);
            origPath = origFile.path;
          } catch (_) {
            origPath = null;
          }
        }
        widget.appState.addPhoto(
          localPath: dst.path,
          originalPath: origPath,
          tagsOverride: snapshotTags,
        );
        if (shouldWatermark) {
          unawaited(
            enqueuePhotoRenderJob(
              appState: widget.appState,
              sourcePath: origPath ?? dst.path,
              destPath: dst.path,
              applyWatermark: true,
              tagsOverride: snapshotTags,
              projectOverride: snapshotProject,
              onCompleted: () {
                if (mounted) setState(() {});
              },
            ),
          );
        }
        imported++;
      }
      if (imported > 0 && mounted) {
        showPhotoToast(context, '已从相册导入 $imported 张照片并归档');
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
    if (ok == true && mounted) {
      widget.appState.deletePhoto(item.id);
      _selectedPhotoIds.remove(item.id);
      showPhotoToast(context, '已删除照片');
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
    if (ok == true && mounted) {
      widget.appState.deletePhotos(_selectedPhotoIds);
      setState(() {
        _selectedPhotoIds.clear();
        _multiSelectMode = false;
      });
      showPhotoToast(context, '已删除 $count 张照片');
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
                  for (int i = 0; i < levelCount; i++)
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
                          if (tpl != null && i < tpl.levelCount)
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
                      ),
                    ),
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
    if (ok != true || !mounted) return;

    widget.appState.updatePhotoTags(item.id, updatedTags);

    final origPath = item.originalPath;
    final destPath = item.localPath;
    if (origPath != null && destPath != null && await File(origPath).exists()) {
      await enqueuePhotoRenderJob(
        appState: widget.appState,
        sourcePath: origPath,
        destPath: destPath,
        applyWatermark: true,
        tagsOverride: updatedTags,
        projectOverride: item.project,
        watermarkTime: _parsePhotoDateTime(item),
        onCompleted: () {
          if (mounted) setState(() {});
        },
      );
      if (mounted) showPhotoToast(context, '已更新照片标签并刷新水印');
    } else if (mounted) {
      showPhotoToast(context, '已更新照片标签');
    }
  }

  Future<void> _sendSinglePhotoOverLan(PhotoItem item, int index, {VoidCallback? onStateChanged}) async {
    if (_sendingSinglePhoto) return;
    if (item.localPath == null || !await File(item.localPath!).exists()) {
      if (mounted) showPhotoToast(context, '本地图片文件不存在');
      return;
    }
    final dev = widget.appState.activeLanDevice;
    if (dev == null) {
      if (!mounted) return;
      showPhotoToast(context, '请先在「局域网传输」中连接 Windows 终端');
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
        senderId: widget.appState.deviceId,
        project: item.project,
        fileNameOverride: item.buildFilename(index),
      );
      if (mounted) showPhotoToast(context, '已发送照片至 ${dev.name}');
    } on LanAuthException {
      if (mounted) showPhotoToast(context, '需要配对码验证，请前往「局域网传输」输入 PIN');
    } catch (_) {
      if (mounted) showPhotoToast(context, '发送失败：请检查与 Windows 端的连接');
    } finally {
      if (mounted) {
        setState(() => _sendingSinglePhoto = false);
        onStateChanged?.call();
      }
    }
  }

  Future<void> _exportAndSharePhotos(List<PhotoItem> photos) async {
    setState(() {
      _exporting = true;
      _exportStatus = '正在等待照片处理完成...';
    });
    try {
      await PhotoProcessingQueue.instance.waitAll();
      if (mounted) setState(() => _exportStatus = '正在后台流式打包 ${photos.length} 张照片...');
      final ordered = photos.reversed.toList();
      final zipFile = await _exportService.buildPhotoArchiveZip(
        projectName: widget.appState.activeProject,
        photos: ordered,
        nestedFolders: true,
      );
      if (!mounted) return;
      await SharePlus.instance.share(
        ShareParams(files: [XFile(zipFile.path)], text: '${widget.appState.activeProject} 照片归档包'),
      );
    } catch (e) {
      if (mounted) showPhotoToast(context, '打包失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
          _exportStatus = null;
        });
      }
    }
  }

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedPhotoIds.contains(id)) {
        _selectedPhotoIds.remove(id);
      } else {
        _selectedPhotoIds.add(id);
      }
    });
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
          final hasLocalPath = item.localPath != null && item.localPath!.isNotEmpty;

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
                      final path = p.localPath;
                      return (path != null && path.isNotEmpty)
                          ? InteractiveViewer(
                              child: Image.file(
                                File(path),
                                fit: BoxFit.contain,
                                errorBuilder: (_, __, ___) => const Center(
                                  child: Icon(Icons.image_not_supported_outlined, color: Colors.white38, size: 48),
                                ),
                              ),
                            )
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
                          if (hasLocalPath)
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: SketchColors.surface,
                                backgroundColor: Colors.transparent,
                                side: const BorderSide(color: Colors.white30),
                              ),
                              icon: const Icon(Icons.share_outlined, size: 15),
                              label: const Text('分享', style: TextStyle(fontSize: 12)),
                              onPressed: () async {
                                if (!await File(item.localPath!).exists()) {
                                  if (mounted) showPhotoToast(context, '本地图片文件不存在');
                                  return;
                                }
                                await SharePlus.instance.share(
                                  ShareParams(files: [XFile(item.localPath!)], text: item.buildFilename(safeIdx)),
                                );
                              },
                            ),
                          if (hasLocalPath)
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

  Widget _thumb(String? path, {required int cacheWidth, double iconSize = 24}) {
    if (path == null || path.isEmpty) {
      return Center(child: Icon(Icons.image_outlined, color: SketchColors.photo, size: iconSize));
    }
    return Image.file(
      File(path),
      fit: BoxFit.cover,
      cacheWidth: cacheWidth,
      errorBuilder: (_, __, ___) => Center(
        child: Icon(Icons.image_outlined, color: SketchColors.photo, size: iconSize),
      ),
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
          onTap: () => _multiSelectMode ? _toggleSelection(p.id) : _showPhotoPreview(photos, i),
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
                  onChanged: (_) => _toggleSelection(p.id),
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
                child: _thumb(p.localPath, cacheWidth: 180),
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
          onTap: () => _multiSelectMode ? _toggleSelection(p.id) : _showPhotoPreview(photos, i),
          onLongPress: () {
            setState(() {
              _multiSelectMode = true;
              _selectedPhotoIds.add(p.id);
            });
          },
          child: Container(
            decoration: BoxDecoration(
              color: SketchColors.photoSoft,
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
                _thumb(p.localPath, cacheWidth: 360),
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
                      Builder(
                        builder: (_) {
                          final item = items[i];
                          final selected = _selectedPhotoIds.contains(item.id);
                          return GestureDetector(
                            key: ValueKey('tree_thumb_${item.id}'),
                            onTap: () => _multiSelectMode ? _toggleSelection(item.id) : _showPhotoPreview(items, i),
                            onLongPress: () {
                              setState(() {
                                _multiSelectMode = true;
                                _selectedPhotoIds.add(item.id);
                              });
                            },
                            child: Container(
                              width: 68,
                              height: 68,
                              decoration: BoxDecoration(
                                color: SketchColors.photoSoft,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: selected ? SketchColors.photo : SketchColors.softLine,
                                  width: selected ? 2.4 : 1.1,
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  _thumb(item.localPath, cacheWidth: 180),
                                  if (_multiSelectMode)
                                    Positioned(
                                      top: 3,
                                      right: 3,
                                      child: Icon(
                                        selected ? Icons.check_circle : Icons.radio_button_unchecked,
                                        color: selected ? SketchColors.photo : Colors.white70,
                                        size: 18,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          );
                        },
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

  @override
  Widget build(BuildContext context) {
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
          child: PhotoProjectContextBar(appState: st, trailingText: '共 ${allPhotos.length} 张'),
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
                Text(
                  '已选 ${_selectedPhotoIds.length} 张',
                  style: const TextStyle(color: SketchColors.surface, fontSize: 12, fontWeight: FontWeight.w600),
                ),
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
}
