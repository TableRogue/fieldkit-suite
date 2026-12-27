import 'dart:io';

import 'package:flutter/material.dart';

import '../../services/photo_crop_service.dart';
import '../../state/app_state.dart';
import '../../theme/sketch_theme.dart';
import '../../widgets/sketch_widgets.dart';

List<String> buildPhotoWatermarkLines(
  AppState st, {
  List<String>? tagsOverride,
  String? projectOverride,
  DateTime? time,
}) {
  final now = time ?? DateTime.now();
  final project = projectOverride ?? st.activeProject;
  final tags = (tagsOverride ?? st.selectedTags)
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  final lines = <String>[];
  if (tags.isNotEmpty) {
    lines.add(tags.join(' · '));
  }
  final dateStr =
      '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} '
      '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  lines.add(st.watermarkShowTime ? '$project · $dateStr' : project);
  if (st.watermarkCustomText.trim().isNotEmpty) {
    lines.add(st.watermarkCustomText.trim());
  }
  return lines;
}

Future<void> enqueuePhotoRenderJob({
  required AppState appState,
  required String sourcePath,
  required String destPath,
  double? targetRatio,
  required bool applyWatermark,
  List<String>? tagsOverride,
  String? projectOverride,
  DateTime? watermarkTime,
  VoidCallback? onCompleted,
}) async {
  WatermarkOverlayData? overlay;
  List<String>? wmLines;
  if (applyWatermark) {
    wmLines = buildPhotoWatermarkLines(
      appState,
      tagsOverride: tagsOverride,
      projectOverride: projectOverride,
      time: watermarkTime,
    );
    try {
      overlay = await renderWatermarkBadgeRgba(lines: wmLines);
    } catch (_) {}
  }

  if (targetRatio == null && overlay == null && wmLines == null) return;

  final quality = appState.photoJpegQuality;
  await PhotoProcessingQueue.instance.enqueue(() async {
    final updated = await processPhotoInIsolate(
      sourcePath: sourcePath,
      destPath: destPath,
      targetAspectRatio: targetRatio,
      watermarkOverlay: overlay,
      fallbackWatermarkLines: wmLines,
      jpegQuality: quality,
    );
    if (updated) {
      await FileImage(File(destPath)).evict();
      onCompleted?.call();
    }
  });
}

void showPhotoToast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(milliseconds: 1600)),
    );
}

Future<void> showQuickProjectSwitcherSheet(BuildContext context, AppState appState) async {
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
            for (final p in appState.projects)
              ListTile(
                dense: true,
                title: Text(p, overflow: TextOverflow.ellipsis),
                subtitle: Text('归档 ${appState.photosForProject(p).length} 张', style: const TextStyle(color: SketchColors.muted)),
                trailing: p == appState.activeProject ? const Icon(Icons.check, size: 18, color: SketchColors.photo) : null,
                onTap: () {
                  appState.switchProject(p);
                  Navigator.pop(ctx);
                },
              ),
          ],
        ),
      ),
    ),
  );
}

class PhotoProjectContextBar extends StatelessWidget {
  final AppState appState;
  final String? trailingText;

  const PhotoProjectContextBar({
    super.key,
    required this.appState,
    this.trailingText,
  });

  @override
  Widget build(BuildContext context) {
    return SketchCard(
      radius: 13,
      accentStripeColor: SketchColors.photo,
      onTap: () => showQuickProjectSwitcherSheet(context, appState),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          const Icon(Icons.folder_outlined, size: 16, color: SketchColors.photo),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              '当前项目：${appState.activeProject}',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: SketchColors.ink),
            ),
          ),
          if (trailingText != null) ...[
            const SizedBox(width: 8),
            Text(
              trailingText!,
              style: const TextStyle(fontSize: 12, color: SketchColors.muted, fontWeight: FontWeight.w600),
            ),
          ],
          const SizedBox(width: 4),
          const Icon(Icons.swap_horiz, size: 16, color: SketchColors.muted),
        ],
      ),
    );
  }
}

Future<void> showAddTagDialog(BuildContext context, AppState appState, int level) async {
  final tpl = appState.currentTags;
  if (tpl == null || level < 0 || level >= tpl.levelCount) {
    showPhotoToast(context, '请先新建或导入标签模板');
    return;
  }
  final item = tpl.levelItems[level];
  final missingParent = tpl.missingParentLevelName(level, appState.selectedTags);
  if (missingParent != null) {
    showPhotoToast(context, '请先添加并选择上级「$missingParent」');
    return;
  }

  final ancestorPath = (!item.shared && level > 0)
      ? tpl.resolveAncestorPath(level, appState.selectedTags)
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
  if (!context.mounted || val == null || val.trim().isEmpty) return;
  final parts = val.split(RegExp(r'[,，\n]+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  if (parts.length > 1) {
    final count = appState.addTagValuesBatch(level, parts);
    showPhotoToast(context, '已批量添加 $count 个标签');
  } else if (parts.isNotEmpty) {
    appState.addTagValue(level, parts.first);
  }
}

Future<void> showRenameTagDialog(BuildContext context, AppState appState, int level, String oldTag) async {
  final tpl = appState.currentTags;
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
  if (!context.mounted || res == null || res.trim().isEmpty || res.trim() == oldTag) return;
  final ok = appState.renameTagValue(level, oldTag, res.trim());
  showPhotoToast(context, ok ? '已重命名为「${res.trim()}」' : '重命名失败：同级已存在相同名称');
}

Future<void> confirmDeleteTagDialog(BuildContext context, AppState appState, int level, String tag) async {
  final tpl = appState.currentTags;
  if (tpl == null || level < 0 || level >= tpl.levelCount) return;
  final item = tpl.levelItems[level];
  final levelName = item.name;

  bool hasSubtree = false;
  if (!item.shared) {
    final ancestorPath = tpl.resolveAncestorPath(level, appState.selectedTags);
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
  if (ok == true && context.mounted) {
    appState.deleteTagValue(level, tag);
    showPhotoToast(context, '已删除标签「$tag」');
  }
}

Future<void> showTagActionSheet(BuildContext context, AppState appState, int level, String tag) async {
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
              showRenameTagDialog(context, appState, level, tag);
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline, color: SketchColors.danger),
            title: Text('删除标签「$tag」', style: const TextStyle(color: SketchColors.danger)),
            onTap: () {
              Navigator.pop(ctx);
              confirmDeleteTagDialog(context, appState, level, tag);
            },
          ),
        ],
      ),
    ),
  );
}
