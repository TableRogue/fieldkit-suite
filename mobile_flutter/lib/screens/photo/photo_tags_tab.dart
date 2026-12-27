import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams, XFile;

import '../../models/models.dart';
import '../../services/export_service.dart';
import '../../services/file_storage_service.dart';
import '../../state/app_state.dart';
import '../../theme/sketch_theme.dart';
import '../../widgets/sketch_widgets.dart';
import 'photo_shared.dart';

class PhotoTagsTab extends StatefulWidget {
  final AppState appState;

  const PhotoTagsTab({super.key, required this.appState});

  @override
  State<PhotoTagsTab> createState() => _PhotoTagsTabState();
}

class _PhotoTagsTabState extends State<PhotoTagsTab> {
  final ExportService _exportService = ExportService();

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
    if (ok == true && nameText.isNotEmpty && mounted) {
      widget.appState.addTemplateLevel(nameText, shared: shared);
      showPhotoToast(context, '已新增层级「$nameText」');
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
    if (res != null && res.trim().isNotEmpty && res.trim() != oldName && mounted) {
      widget.appState.renameTagTemplate(key, res.trim());
      showPhotoToast(context, '模板已重命名为「${res.trim()}」');
    }
  }

  Future<void> _confirmDeleteLevel(int levelIndex) async {
    final tpl = widget.appState.currentTags;
    if (tpl == null || levelIndex < 0 || levelIndex >= tpl.levelCount) return;
    if (tpl.levelCount <= 1) {
      showPhotoToast(context, '模板至少保留 1 个标签层级');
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
    if (ok == true && mounted) {
      widget.appState.deleteTemplateLevel(levelIndex);
      showPhotoToast(context, '已删除层级「$name」');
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
                      Text(
                        '标签层级（共 ${levelCtrls.length} 级）',
                        style: const TextStyle(fontSize: 12, color: SketchColors.muted, fontWeight: FontWeight.w500),
                      ),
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
                            child: Text('${i + 1}级', style: const TextStyle(fontSize: 12, color: SketchColors.muted)),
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

    if (ok == true && tplName.isNotEmpty && mounted) {
      widget.appState.createTagTemplate(
        name: tplName,
        levelNames: names.isNotEmpty ? names : ['区域'],
      );
      showPhotoToast(context, '已创建模板「$tplName」');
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
    if (ok == true && mounted) {
      widget.appState.deleteTagTemplate(key);
      showPhotoToast(context, '已删除模板「$name」');
    }
  }

  Future<void> _exportTemplate() async {
    final tpl = widget.appState.currentTags;
    if (tpl == null) {
      showPhotoToast(context, '当前没有可导出的标签模板');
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
                  if (ctx.mounted) Navigator.pop(ctx);
                  await SharePlus.instance.share(ShareParams(files: [XFile(f.path)], text: '${tpl.name} 标签模板'));
                },
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('复制 JSON 文本'),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: tpl.toPrettyJson()));
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (mounted) showPhotoToast(context, '已复制模板 JSON');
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
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (mounted) showPhotoToast(context, '已存入全局文件管理');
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
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) showPhotoToast(context, '已导入模板「$name」');
                    } catch (e) {
                      if (mounted) showPhotoToast(context, '导入失败：$e');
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
                    if (mounted) showPhotoToast(context, '已导入模板「$name」');
                  } catch (e) {
                    if (mounted) showPhotoToast(context, 'JSON 格式错误：$e');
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

  @override
  Widget build(BuildContext context) {
    final st = widget.appState;
    final tpl = st.currentTags;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        PhotoProjectContextBar(appState: st, trailingText: '独立标签'),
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
                          activePath.isEmpty
                              ? '当前路径：未选中节点（点击下方标签切换分支，长按标签可重命名）'
                              : '当前路径：${activePath.join(' › ')}',
                          style: const TextStyle(fontSize: 12, color: SketchColors.ink, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            for (int lvl = 0; lvl < tpl.levelCount; lvl++)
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
                              onPressed: () => showAddTagDialog(context, st, lvl),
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
                                onLongPress: () => showRenameTagDialog(context, st, lvl, t),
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
                                  onDeleted: () => confirmDeleteTagDialog(context, st, lvl, t),
                                ),
                              );
                            }).toList(),
                          ),
                      ],
                    ),
                  );
                },
              ),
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
}
