import 'package:flutter/material.dart';
import '../state/app_state.dart';
import '../theme/sketch_theme.dart';
import '../widgets/sketch_widgets.dart';
import 'photo_module_screen.dart';
import 'blueprint_screen.dart';
import 'inspection_screen.dart';
import 'net_toolkit_screen.dart';
import 'notes_screen.dart';
import 'lan_screen.dart';
import 'files_screen.dart';

class HomeScreen extends StatelessWidget {
  final AppState appState;

  const HomeScreen({super.key, required this.appState});

  void _open(BuildContext context, Widget page) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
  }

  void _toast(BuildContext context, String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Future<void> _showAddProjectDialog(BuildContext context) async {
    final ctrl = TextEditingController();
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建项目', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(ctx, v),
          decoration: const InputDecoration(hintText: '输入项目名称'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('创建')),
        ],
      ),
    );
    ctrl.dispose();
    if (res != null && res.trim().isNotEmpty) {
      final clean = res.trim();
      final existed = appState.projects.contains(clean);
      appState.addProject(clean);
      if (existed && context.mounted) {
        _toast(context, '已切换至同名已有项目「$clean」');
      }
    }
  }

  Future<void> _showRenameProjectDialog(BuildContext context, String oldName) async {
    final ctrl = TextEditingController(text: oldName);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名项目', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(ctx, v),
          decoration: const InputDecoration(hintText: '输入新的项目名称'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('保存')),
        ],
      ),
    );
    ctrl.dispose();
    if (res != null && res.trim().isNotEmpty && res.trim() != oldName) {
      final ok = appState.renameProject(oldName, res);
      if (!ok && context.mounted) {
        _toast(context, '项目名已存在或无效');
      }
    }
  }

  Future<void> _confirmDeleteProject(BuildContext context, String projectName) async {
    if (appState.projects.length <= 1) {
      _toast(context, '至少保留一个项目，可先新建项目或直接重命名');
      return;
    }
    bool alsoPurgeData = false;
    final photoCount = appState.photosForProject(projectName).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('移除项目', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('确认将项目「$projectName」从项目列表移出？（当前含 $photoCount 张归档照片）'),
              const SizedBox(height: 10),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: alsoPurgeData,
                title: const Text('同时永久清理该项目的照片、文件与标签', style: TextStyle(fontSize: 13)),
                subtitle: const Text('不勾选时将保留数据，后续可在项目管理底部一键恢复', style: TextStyle(fontSize: 11)),
                onChanged: (v) => setDialogState(() => alsoPurgeData = v ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: SketchColors.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(alsoPurgeData ? '移除并清理' : '仅移出列表'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) {
      appState.deleteProject(projectName, deleteData: alsoPurgeData);
    }
  }

  Future<void> _confirmPurgeArchived(BuildContext context, String projectName) async {
    final photoCount = appState.photosForProject(projectName).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('彻底清理已移出项目', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: Text('将永久删除「$projectName」残留的 $photoCount 张照片、非全局文件及标签模板并释放存储空间，是否继续？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SketchColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('彻底清理'),
          ),
        ],
      ),
    );
    if (ok == true) {
      appState.purgeArchivedProjectData(projectName);
      if (context.mounted) _toast(context, '已清理「$projectName」的残留数据');
    }
  }

  Future<void> _showManageProjectsSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SketchColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (sheetCtx) => AnimatedBuilder(
        animation: appState,
        builder: (ctx, _) {
          final archived = appState.archivedProjectNames;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('项目管理', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: SketchColors.ink)),
                      TextButton.icon(
                        onPressed: () => _showAddProjectDialog(ctx),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('新建项目', style: TextStyle(fontSize: 13)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 380),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (int i = 0; i < appState.projects.length; i++) ...[
                          Builder(
                            builder: (_) {
                              final p = appState.projects[i];
                              final isActive = p == appState.activeProject;
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: SketchCard(
                                  color: isActive ? SketchColors.lanSoft : SketchColors.surface,
                                  borderColor: isActive ? SketchColors.lan : SketchColors.softLine,
                                  radius: 13,
                                  child: ListTile(
                                    dense: true,
                                    title: Text(
                                      p,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                                        color: SketchColors.ink,
                                      ),
                                    ),
                                    subtitle: Text(
                                      '归档 ${appState.photosForProject(p).length} 张',
                                      style: const TextStyle(fontSize: 12, color: SketchColors.muted),
                                    ),
                                    leading: Icon(
                                      isActive ? Icons.radio_button_checked : Icons.radio_button_off,
                                      size: 18,
                                      color: isActive ? SketchColors.lan : SketchColors.muted,
                                    ),
                                    onTap: () {
                                      appState.switchProject(p);
                                      Navigator.pop(sheetCtx);
                                    },
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          tooltip: '重命名',
                                          icon: const Icon(Icons.edit_outlined, size: 19, color: SketchColors.muted),
                                          onPressed: () => _showRenameProjectDialog(ctx, p),
                                        ),
                                        IconButton(
                                          tooltip: '移除',
                                          icon: Icon(
                                            Icons.delete_outline,
                                            size: 19,
                                            color: appState.projects.length > 1 ? SketchColors.danger : SketchColors.softLine,
                                          ),
                                          onPressed: () => _confirmDeleteProject(ctx, p),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                        if (archived.isNotEmpty) ...[
                          const Divider(height: 20),
                          const Padding(
                            padding: EdgeInsets.only(bottom: 8),
                            child: Text(
                              '已移出的历史项目数据（可恢复或清理空间）',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: SketchColors.muted),
                            ),
                          ),
                          for (final oldProj in archived)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: SketchCard(
                                color: SketchColors.paper,
                                borderColor: SketchColors.softLine,
                                radius: 13,
                                child: ListTile(
                                  dense: true,
                                  title: Text(oldProj, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                                  subtitle: Text(
                                    '残留照片 ${appState.photosForProject(oldProj).length} 张',
                                    style: const TextStyle(fontSize: 11, color: SketchColors.muted),
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      TextButton(
                                        onPressed: () {
                                          appState.restoreArchivedProject(oldProj);
                                          Navigator.pop(sheetCtx);
                                        },
                                        child: const Text('恢复', style: TextStyle(fontSize: 12)),
                                      ),
                                      TextButton(
                                        onPressed: () => _confirmPurgeArchived(ctx, oldProj),
                                        child: const Text('清理', style: TextStyle(fontSize: 12, color: SketchColors.danger)),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _showGlobalSearchSheet(BuildContext context) async {
    final ctrl = TextEditingController();
    String query = '';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SketchColors.surface,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          final q = query.trim().toLowerCase();
          final results = <(String, String, Color, VoidCallback)>[];
          if (q.isNotEmpty) {
            for (final p in appState.currentProjectPhotos) {
              if (p.matchesQuery(q)) {
                results.add((
                  '照片 · ${p.nonEmptyTags.isEmpty ? "未分类" : p.nonEmptyTags.join(" / ")}',
                  p.timestamp,
                  SketchColors.photo,
                  () {
                    Navigator.pop(ctx);
                    _open(context, PhotoModuleScreen(appState: appState, initialTab: 1));
                  },
                ));
              }
            }
            for (final n in appState.notes) {
              if (n.matchesQuery(q)) {
                results.add((
                  '便签 · ${n.title}',
                  n.body.replaceAll('\n', ' '),
                  SketchColors.notes,
                  () {
                    Navigator.pop(ctx);
                    _open(context, NotesScreen(appState: appState));
                  },
                ));
              }
            }
            for (final f in appState.files) {
              if (f.matchesQuery(q)) {
                results.add((
                  '文件 · ${f.name}',
                  '${f.currentVersion} · ${f.project}',
                  SketchColors.files,
                  () {
                    Navigator.pop(ctx);
                    _open(context, FilesScreen(appState: appState));
                  },
                ));
              }
            }
            for (final pin in appState.currentBlueprint.pins) {
              if (pin.label.toLowerCase().contains(q) || pin.ip.toLowerCase().contains(q) || pin.note.toLowerCase().contains(q)) {
                results.add((
                  '点位 · ${pin.label}',
                  pin.ip.isEmpty ? pin.note : pin.ip,
                  SketchColors.blueprint,
                  () {
                    Navigator.pop(ctx);
                    _open(context, BlueprintScreen(appState: appState, initialTab: 0));
                  },
                ));
              }
            }
            for (final c in appState.currentInspectionItems) {
              if (c.title.toLowerCase().contains(q) || c.phase.toLowerCase().contains(q)) {
                results.add((
                  '验收 · ${c.title}',
                  c.phase,
                  SketchColors.inspect,
                  () {
                    Navigator.pop(ctx);
                    _open(context, InspectionScreen(appState: appState, initialTab: 0));
                  },
                ));
              }
            }
            for (final d in appState.currentDefects) {
              if (d.title.toLowerCase().contains(q) || d.description.toLowerCase().contains(q)) {
                results.add((
                  '隐患 · ${d.title}',
                  d.assignee,
                  SketchColors.danger,
                  () {
                    Navigator.pop(ctx);
                    _open(context, InspectionScreen(appState: appState, initialTab: 1));
                  },
                ));
              }
            }
          }
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('全域快速搜索', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 10),
                  TextField(
                    controller: ctrl,
                    autofocus: true,
                    onChanged: (v) => setModal(() => query = v),
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: '搜索照片、便签、文件、点位、验收项、隐患...',
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (q.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 16),
                      child: Text('输入关键词即可跨全部现场模块检索', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: SketchColors.muted)),
                    )
                  else if (results.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 16),
                      child: Text('未找到匹配记录', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: SketchColors.muted)),
                    )
                  else
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 300),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: results.length,
                        itemBuilder: (_, i) {
                          final (title, sub, color, onTap) = results[i];
                          return ListTile(
                            dense: true,
                            leading: Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                            ),
                            title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                            subtitle: sub.isEmpty ? null : Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: SketchColors.muted)),
                            onTap: onTap,
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
    ctrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final summary = appState.projectHealthSummary();
    return SketchPaperBackground(
      style: appState.paperStyle,
      child: SafeArea(
        child: Column(
          children: [
            // Brand + Overflow-Safe Active Project Header (Theme A Warm Sketchbook)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 14, 8),
              child: Row(
                children: [
                  const CompanyLogoBadge(size: 40),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          '小华实施 · 现场手记',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: SketchColors.lan,
                            letterSpacing: 0.4,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: PopupMenuButton<String>(
                            offset: const Offset(0, 36),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                              side: const BorderSide(color: SketchColors.stroke, width: 1.4),
                            ),
                            color: SketchColors.surface,
                            onSelected: (val) {
                              if (val == '__add__') {
                                _showAddProjectDialog(context);
                              } else if (val == '__manage__') {
                                _showManageProjectsSheet(context);
                              } else {
                                appState.switchProject(val);
                              }
                            },
                            itemBuilder: (_) => [
                              ...appState.projects.map(
                                (p) => PopupMenuItem<String>(
                                  value: p,
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Flexible(
                                        child: Text(p, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                                      ),
                                      if (p == appState.activeProject)
                                        const Icon(Icons.check, size: 16, color: SketchColors.lan),
                                    ],
                                  ),
                                ),
                              ),
                              const PopupMenuDivider(),
                              const PopupMenuItem<String>(
                                value: '__add__',
                                child: Row(
                                  children: [
                                    Icon(Icons.add, size: 16, color: SketchColors.photo),
                                    SizedBox(width: 6),
                                    Text('新建项目', style: TextStyle(fontSize: 13)),
                                  ],
                                ),
                              ),
                              const PopupMenuItem<String>(
                                value: '__manage__',
                                child: Row(
                                  children: [
                                    Icon(Icons.tune, size: 16, color: SketchColors.lan),
                                    SizedBox(width: 6),
                                    Text('管理项目（重命名 / 恢复 / 删除）', style: TextStyle(fontSize: 13)),
                                  ],
                                ),
                              ),
                            ],
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      appState.activeProject,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w800,
                                        color: SketchColors.ink,
                                        letterSpacing: -0.2,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 3),
                                  const Icon(Icons.keyboard_arrow_down_rounded, size: 20, color: SketchColors.muted),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  SketchCard(
                    radius: 12,
                    borderColor: SketchColors.stroke,
                    color: SketchColors.surface,
                    onTap: () => _showGlobalSearchSheet(context),
                    child: const Padding(
                      padding: EdgeInsets.all(8),
                      child: Icon(Icons.search_rounded, size: 19, color: SketchColors.ink),
                    ),
                  ),
                  const SizedBox(width: 6),
                  SketchCard(
                    radius: 12,
                    borderColor: SketchColors.stroke,
                    color: SketchColors.surface,
                    onTap: () => _showManageProjectsSheet(context),
                    child: const Padding(
                      padding: EdgeInsets.all(8),
                      child: Icon(Icons.folder_special_outlined, size: 19, color: SketchColors.ink),
                    ),
                  ),
                ],
              ),
            ),

            // Compact Future Vision Project Pulse Strip
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SketchCard(
                color: SketchColors.visionSoft,
                borderColor: SketchColors.vision,
                radius: 13,
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                child: Row(
                  children: [
                    const Icon(Icons.auto_awesome_outlined, size: 15, color: SketchColors.vision),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        '就绪 ${(summary.readinessScore * 100).round()}% · 点位 ${summary.pinCount} · 隐患 ${summary.openDefects}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: SketchColors.ink),
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      onTap: () {
                        appState.loadFutureDemoScenario();
                        _toast(context, '已切换至「智慧园区三期」示范工程');
                      },
                      borderRadius: BorderRadius.circular(999),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: SketchColors.vision,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          '体验未来示范',
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: Colors.white),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Reorderable 1-row-per-tool colored-pencil card list
            Expanded(
              child: ReorderableListView.builder(
                buildDefaultDragHandles: false,
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 20),
                itemCount: appState.toolOrder.length,
                onReorder: appState.reorderTools,
                proxyDecorator: (child, _, __) => Material(
                  color: Colors.transparent,
                  child: child,
                ),
                itemBuilder: (context, index) {
                  final toolId = appState.toolOrder[index];
                  return Padding(
                    key: ValueKey(toolId),
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _buildToolRow(context, toolId, index),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildToolRow(BuildContext context, String toolId, int index) {
    final todoCount = appState.notes.where((n) => n.isTodo && !n.done).length;
    switch (toolId) {
      case 'photo':
        return _ToolCard(
          index: index,
          icon: Icons.camera_alt_outlined,
          title: '拍照归档',
          subtitle: '现场实拍 · 树状标签与水印归档',
          accent: SketchColors.photo,
          accentSoft: SketchColors.photoSoft,
          onTap: () => _open(context, PhotoModuleScreen(appState: appState, initialTab: 0)),
          actions: [
            _SubPill(
              icon: Icons.photo_library_outlined,
              label: '归档 (${appState.currentProjectPhotos.length})',
              accent: SketchColors.photo,
              accentSoft: SketchColors.photoSoft,
              onTap: () => _open(context, PhotoModuleScreen(appState: appState, initialTab: 1)),
            ),
            _SubPill(
              icon: Icons.sell_outlined,
              label: '标签',
              accent: SketchColors.photo,
              accentSoft: SketchColors.photoSoft,
              onTap: () => _open(context, PhotoModuleScreen(appState: appState, initialTab: 2)),
            ),
            _SubPill(
              icon: Icons.download_outlined,
              label: '导出',
              accent: SketchColors.photo,
              accentSoft: SketchColors.photoSoft,
              onTap: () => _open(context, PhotoModuleScreen(appState: appState, initialTab: 3)),
            ),
          ],
        );
      case 'blueprint':
        return _ToolCard(
          index: index,
          icon: Icons.map_outlined,
          title: '图纸与机柜',
          subtitle: '平面标点、拓扑连线与 42U 立面',
          accent: SketchColors.blueprint,
          accentSoft: SketchColors.blueprintSoft,
          onTap: () => _open(context, BlueprintScreen(appState: appState, initialTab: 0)),
          actions: [
            _SubPill(
              icon: Icons.place_outlined,
              label: '点位 (${appState.currentBlueprint.pins.length})',
              accent: SketchColors.blueprint,
              accentSoft: SketchColors.blueprintSoft,
              onTap: () => _open(context, BlueprintScreen(appState: appState, initialTab: 0)),
            ),
            _SubPill(
              icon: Icons.dns_outlined,
              label: '机柜 (${appState.currentRackUnits.length})',
              accent: SketchColors.blueprint,
              accentSoft: SketchColors.blueprintSoft,
              onTap: () => _open(context, BlueprintScreen(appState: appState, initialTab: 1)),
            ),
          ],
        );
      case 'inspection':
        final openDefects = appState.currentDefects.where((d) => d.status != 'verified').length;
        return _ToolCard(
          index: index,
          icon: Icons.fact_check_outlined,
          title: '验收与整改',
          subtitle: '检查清单、隐患闭环与手写签收报告',
          accent: SketchColors.inspect,
          accentSoft: SketchColors.inspectSoft,
          onTap: () => _open(context, InspectionScreen(appState: appState, initialTab: 0)),
          actions: [
            _SubPill(
              icon: Icons.checklist_rounded,
              label: '清单 (${appState.currentInspectionItems.length})',
              accent: SketchColors.inspect,
              accentSoft: SketchColors.inspectSoft,
              onTap: () => _open(context, InspectionScreen(appState: appState, initialTab: 0)),
            ),
            _SubPill(
              icon: Icons.report_problem_outlined,
              label: '隐患 ($openDefects)',
              accent: SketchColors.inspect,
              accentSoft: SketchColors.inspectSoft,
              onTap: () => _open(context, InspectionScreen(appState: appState, initialTab: 1)),
            ),
            _SubPill(
              icon: Icons.draw_outlined,
              label: '签收报告',
              accent: SketchColors.inspect,
              accentSoft: SketchColors.inspectSoft,
              onTap: () => _open(context, InspectionScreen(appState: appState, initialTab: 2)),
            ),
          ],
        );
      case 'toolkit':
        return _ToolCard(
          index: index,
          icon: Icons.handyman_outlined,
          title: '网络工具箱',
          subtitle: 'TCP 探测、CIDR 子网、PoE 速算与 CLI',
          accent: SketchColors.toolkit,
          accentSoft: SketchColors.toolkitSoft,
          onTap: () => _open(context, NetToolkitScreen(appState: appState, initialTab: 0)),
          actions: [
            _SubPill(
              icon: Icons.radar_rounded,
              label: '探测',
              accent: SketchColors.toolkit,
              accentSoft: SketchColors.toolkitSoft,
              onTap: () => _open(context, NetToolkitScreen(appState: appState, initialTab: 0)),
            ),
            _SubPill(
              icon: Icons.grid_4x4_rounded,
              label: '子网',
              accent: SketchColors.toolkit,
              accentSoft: SketchColors.toolkitSoft,
              onTap: () => _open(context, NetToolkitScreen(appState: appState, initialTab: 1)),
            ),
            _SubPill(
              icon: Icons.terminal_rounded,
              label: 'CLI',
              accent: SketchColors.toolkit,
              accentSoft: SketchColors.toolkitSoft,
              onTap: () => _open(context, NetToolkitScreen(appState: appState, initialTab: 3)),
            ),
          ],
        );
      case 'notes':
        return _ToolCard(
          index: index,
          icon: Icons.sticky_note_2_outlined,
          title: '便签',
          subtitle: '速记 IP 账号、待办与现场变更',
          accent: SketchColors.notes,
          accentSoft: SketchColors.notesSoft,
          onTap: () => _open(context, NotesScreen(appState: appState)),
          actions: [
            _SubPill(
              icon: Icons.add,
              label: '新建',
              accent: SketchColors.notes,
              accentSoft: SketchColors.notesSoft,
              onTap: () => _open(context, NotesScreen(appState: appState, autoOpenComposer: true)),
            ),
            _SubPill(
              icon: Icons.check_box_outlined,
              label: '待办 ($todoCount)',
              accent: SketchColors.notes,
              accentSoft: SketchColors.notesSoft,
              onTap: () => _open(context, NotesScreen(appState: appState, initialFilter: 'todo')),
            ),
          ],
        );
      case 'lan':
        return _ToolCard(
          index: index,
          icon: Icons.wifi_tethering_rounded,
          title: '局域网传输',
          subtitle: '与电脑端实时互传文件与文本',
          accent: SketchColors.lan,
          accentSoft: SketchColors.lanSoft,
          onTap: () => _open(context, LanScreen(appState: appState)),
          actions: [
            _SubPill(
              icon: Icons.upload_file_outlined,
              label: '发文件',
              accent: SketchColors.lan,
              accentSoft: SketchColors.lanSoft,
              onTap: () => _open(context, LanScreen(appState: appState, autoPickLocalFile: true)),
            ),
            _SubPill(
              icon: Icons.devices_outlined,
              label: '设备 (${appState.lanDevices.length})',
              accent: SketchColors.lan,
              accentSoft: SketchColors.lanSoft,
              onTap: () => _open(context, LanScreen(appState: appState, initialTab: 1)),
            ),
          ],
        );
      default:
        return _ToolCard(
          index: index,
          icon: Icons.account_tree_outlined,
          title: '文件管理',
          subtitle: '多版本图纸、配置与归档包管理',
          accent: SketchColors.files,
          accentSoft: SketchColors.filesSoft,
          onTap: () => _open(context, FilesScreen(appState: appState)),
          actions: [
            _SubPill(
              icon: Icons.add,
              label: '导入',
              accent: SketchColors.files,
              accentSoft: SketchColors.filesSoft,
              onTap: () => _open(context, FilesScreen(appState: appState, autoImport: true)),
            ),
            _SubPill(
              icon: Icons.history_rounded,
              label: '多版本',
              accent: SketchColors.files,
              accentSoft: SketchColors.filesSoft,
              onTap: () => _open(context, FilesScreen(appState: appState, multiVersionOnly: true)),
            ),
          ],
        );
    }
  }
}

class _ToolCard extends StatelessWidget {
  final int index;
  final IconData icon;
  final String title;
  final String subtitle;
  final Color accent;
  final Color accentSoft;
  final VoidCallback onTap;
  final List<Widget> actions;

  const _ToolCard({
    required this.index,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.accent,
    required this.accentSoft,
    required this.onTap,
    required this.actions,
  });

  @override
  Widget build(BuildContext context) {
    return SketchCard(
      accentStripeColor: accent,
      padding: const EdgeInsets.fromLTRB(13, 13, 10, 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        SketchIconBadge(
                          icon: icon,
                          color: accent,
                          fillColor: accentSoft,
                          size: 42,
                          iconSize: 21,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                  color: SketchColors.ink,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11.5, color: SketchColors.muted),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right_rounded, size: 20, color: accent),
                      ],
                    ),
                  ),
                ),
              ),
              ReorderableDragStartListener(
                index: index,
                child: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Icon(Icons.drag_indicator, size: 20, color: SketchColors.muted),
                ),
              ),
            ],
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: actions),
          ],
        ],
      ),
    );
  }
}

class _SubPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color accent;
  final Color accentSoft;
  final VoidCallback onTap;

  const _SubPill({
    required this.icon,
    required this.label,
    required this.accent,
    required this.accentSoft,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: accentSoft,
      borderRadius: BorderRadius.circular(999),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          constraints: const BoxConstraints(minHeight: 33),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: accent.withValues(alpha: 0.45), width: 1.2),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: accent),
              const SizedBox(width: 5),
              Text(
                label,
                style: const TextStyle(fontSize: 12, color: SketchColors.ink, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
