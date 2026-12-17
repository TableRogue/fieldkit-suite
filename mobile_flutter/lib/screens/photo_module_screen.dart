import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:share_plus/share_plus.dart';

import '../services/export_service.dart';
import '../state/app_state.dart';

class PhotoModuleScreen extends StatefulWidget {
  final AppState appState;
  final int initialTab; // 0: 拍摄, 1: 归档, 2: 标签, 3: 导出

  const PhotoModuleScreen({super.key, required this.appState, this.initialTab = 0});

  @override
  State<PhotoModuleScreen> createState() => _PhotoModuleScreenState();
}

class _PhotoModuleScreenState extends State<PhotoModuleScreen> {
  late int _subTab = widget.initialTab;
  final ImagePicker _picker = ImagePicker();
  final ExportService _exportService = ExportService();
  bool _nestedExport = true;
  bool _exporting = false;

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _capturePhoto() async {
    try {
      final XFile? file = await _picker.pickImage(source: ImageSource.camera, imageQuality: 90);
      if (file != null) {
        widget.appState.addPhoto(localPath: file.path);
        _toast('已拍摄并打标保存');
      }
    } catch (_) {
      // Fallback for simulators without hardware camera
      widget.appState.addPhoto();
      _toast('模拟器环境：已生成示例打标记录');
    }
  }

  Future<void> _showAddTagDialog(int level) async {
    final ctrl = TextEditingController();
    final levelName = widget.appState.currentTags.levels[level];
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

  Future<void> _exportTemplate() async {
    final tpl = widget.appState.currentTags;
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
      onTap: () => setState(() => _subTab = idx),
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

  Widget _buildCameraBody() {
    final st = widget.appState;
    final rows = [
      (0, st.currentTags.levels[0], st.currentTags.l1),
      (1, st.currentTags.levels[1], st.currentTags.getL2Options(st.selectedTags[0])),
      (2, st.currentTags.levels[2], st.currentTags.l3),
      (3, st.currentTags.levels[3], st.currentTags.l4),
    ];

    return Column(
      children: [
        // Adaptive Viewfinder
        Expanded(
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 4, 12, 10),
            decoration: BoxDecoration(
              color: const Color(0xFF141418),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.white12),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (st.photos.isNotEmpty && st.photos.first.localPath != null && File(st.photos.first.localPath!).existsSync())
                  Image.file(File(st.photos.first.localPath!), fit: BoxFit.cover)
                else
                  const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.camera_alt_outlined, color: Colors.white24, size: 44),
                        SizedBox(height: 8),
                        Text('点击下方快门调用系统相机拍摄并自动打标', style: TextStyle(color: Colors.white38, fontSize: 12)),
                      ],
                    ),
                  ),
                Positioned(
                  top: 10,
                  right: 10,
                  child: Row(
                    children: [
                      _glassIconBtn(
                        icon: Icons.grid_3x3,
                        active: st.gridEnabled,
                        onTap: () => setState(() => st.gridEnabled = !st.gridEnabled),
                      ),
                      const SizedBox(width: 8),
                      _glassIconBtn(
                        icon: Icons.branding_watermark_outlined,
                        active: st.watermarkEnabled,
                        onTap: () => setState(() => st.watermarkEnabled = !st.watermarkEnabled),
                      ),
                    ],
                  ),
                ),
                if (st.watermarkEnabled)
                  Positioned(
                    left: 10,
                    bottom: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(st.selectedTags.join(' · '), style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w500)),
                          Text(st.activeProject, style: const TextStyle(color: Colors.white70, fontSize: 10)),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),

        // Stacked 4-Row Horizontal Scroll Tag Selector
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
              for (final (lvl, name, opts) in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 32,
                        child: Text(name, style: const TextStyle(color: Color(0xFF71717A), fontSize: 11)),
                      ),
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final opt in opts)
                                GestureDetector(
                                  onTap: () => st.selectTag(lvl, opt),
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
                                  width: 24,
                                  height: 24,
                                  decoration: BoxDecoration(
                                    color: Colors.white10,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: const Icon(Icons.add, size: 14, color: Colors.white70),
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
                onTap: () => setState(() => _subTab = 1),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: Colors.white10,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white24),
                  ),
                  alignment: Alignment.center,
                  child: Text('${st.photos.length}', style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
                ),
              ),
              GestureDetector(
                onTap: _capturePhoto,
                child: Container(
                  width: 64,
                  height: 64,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2.5),
                  ),
                  child: const DecoratedBox(
                    decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white),
                  ),
                ),
              ),
              IconButton(
                onPressed: () => setState(() => _subTab = 3),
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
        return Container(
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
                    Text(p.tags.join(' / '), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text(p.buildFilename(i), style: const TextStyle(fontSize: 11, color: Color(0xFF71717A), fontFamily: 'monospace')),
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
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('标签模板', style: TextStyle(fontSize: 13, color: Color(0xFF71717A), fontWeight: FontWeight.w500)),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _importTemplate,
                  icon: const Icon(Icons.upload, size: 14),
                  label: const Text('导入', style: TextStyle(fontSize: 12)),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _exportTemplate,
                  icon: const Icon(Icons.download, size: 14),
                  label: const Text('导出', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: st.tagTemplates.entries.map((entry) {
              final active = st.activeTemplateKey == entry.key;
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(entry.value.name, style: TextStyle(fontSize: 12, color: active ? Colors.white : const Color(0xFF52525B))),
                  selected: active,
                  selectedColor: const Color(0xFF18181B),
                  backgroundColor: Colors.white,
                  showCheckmark: false,
                  onSelected: (_) => st.switchTagTemplate(entry.key),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 14),
        for (int lvl = 0; lvl < 4; lvl++)
          Container(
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
                    Text('${lvl + 1}级 · ${st.currentTags.levels[lvl]}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    TextButton(onPressed: () => _showAddTagDialog(lvl), child: const Text('+ 新增', style: TextStyle(fontSize: 12))),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: (lvl == 0
                          ? st.currentTags.l1
                          : lvl == 1
                              ? st.currentTags.getL2Options(st.selectedTags[0])
                              : lvl == 2
                                  ? st.currentTags.l3
                                  : st.currentTags.l4)
                      .map((t) => Chip(label: Text(t, style: const TextStyle(fontSize: 12)), backgroundColor: const Color(0xFFF4F4F5)))
                      .toList(),
                ),
              ],
            ),
          ),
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
