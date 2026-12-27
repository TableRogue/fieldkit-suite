import 'package:flutter/material.dart';
import '../state/app_state.dart';
import 'photo_module_screen.dart';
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
        title: const Text('新建项目', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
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
        title: const Text('重命名项目', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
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
          title: const Text('移除项目', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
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
              style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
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
        title: const Text('彻底清理已移出项目', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        content: Text('将永久删除「$projectName」残留的 $photoCount 张照片、非全局文件及标签模板并释放存储空间，是否继续？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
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
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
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
                      const Text('项目管理', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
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
                                child: Material(
                                  color: isActive ? const Color(0xFFF4F4F5) : Colors.white,
                                  clipBehavior: Clip.antiAlias,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    side: BorderSide(
                                      color: isActive ? const Color(0xFF18181B) : const Color(0xFFE4E4E7),
                                    ),
                                  ),
                                  child: ListTile(
                                    dense: true,
                                    title: Text(
                                      p,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: isActive ? FontWeight.w600 : FontWeight.normal,
                                      ),
                                    ),
                                    subtitle: Text(
                                      '归档 ${appState.photosForProject(p).length} 张',
                                      style: const TextStyle(fontSize: 12, color: Color(0xFF52525B)),
                                    ),
                                    leading: Icon(
                                      isActive ? Icons.radio_button_checked : Icons.radio_button_off,
                                      size: 18,
                                      color: isActive ? const Color(0xFF18181B) : const Color(0xFF71717A),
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
                                          icon: const Icon(Icons.edit_outlined, size: 19, color: Color(0xFF52525B)),
                                          onPressed: () => _showRenameProjectDialog(ctx, p),
                                        ),
                                        IconButton(
                                          tooltip: '移除',
                                          icon: Icon(
                                            Icons.delete_outline,
                                            size: 19,
                                            color: appState.projects.length > 1 ? Colors.redAccent : const Color(0xFFD4D4D8),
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
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF52525B)),
                            ),
                          ),
                          for (final oldProj in archived)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Material(
                                color: const Color(0xFFFAFAFA),
                                clipBehavior: Clip.antiAlias,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  side: const BorderSide(color: Color(0xFFE4E4E7)),
                                ),
                                child: ListTile(
                                  dense: true,
                                  title: Text(oldProj, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                                  subtitle: Text(
                                    '残留照片 ${appState.photosForProject(oldProj).length} 张',
                                    style: const TextStyle(fontSize: 11, color: Color(0xFF52525B)),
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
                                        child: const Text('清理', style: TextStyle(fontSize: 12, color: Colors.redAccent)),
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

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          // Top Inline Anchored Project Dropdown (overflow-safe for long project names)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 8),
            child: Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: PopupMenuButton<String>(
                      offset: const Offset(0, 42),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      color: Colors.white,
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
                                  const Icon(Icons.check, size: 16, color: Color(0xFF18181B)),
                              ],
                            ),
                          ),
                        ),
                        const PopupMenuDivider(),
                        const PopupMenuItem<String>(
                          value: '__add__',
                          child: Row(
                            children: [
                              Icon(Icons.add, size: 16),
                              SizedBox(width: 6),
                              Text('新建项目', style: TextStyle(fontSize: 13)),
                            ],
                          ),
                        ),
                        const PopupMenuItem<String>(
                          value: '__manage__',
                          child: Row(
                            children: [
                              Icon(Icons.tune, size: 16),
                              SizedBox(width: 6),
                              Text('管理项目（重命名 / 恢复 / 删除）', style: TextStyle(fontSize: 13)),
                            ],
                          ),
                        ),
                      ],
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                appState.activeProject,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700, letterSpacing: -0.3),
                              ),
                            ),
                            const SizedBox(width: 4),
                            const Icon(Icons.keyboard_arrow_down_rounded, size: 22, color: Color(0xFF52525B)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Reorderable 1-row-per-tool list (direct drag handle reorder)
          Expanded(
            child: ReorderableListView.builder(
              buildDefaultDragHandles: false,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
              itemCount: appState.toolOrder.length,
              onReorder: appState.reorderTools,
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
          onTap: () => _open(context, PhotoModuleScreen(appState: appState, initialTab: 0)),
          actions: [
            _SubPill(
              icon: Icons.photo_library_outlined,
              label: '归档 (${appState.currentProjectPhotos.length})',
              onTap: () => _open(context, PhotoModuleScreen(appState: appState, initialTab: 1)),
            ),
            _SubPill(
              icon: Icons.sell_outlined,
              label: '标签',
              onTap: () => _open(context, PhotoModuleScreen(appState: appState, initialTab: 2)),
            ),
            _SubPill(
              icon: Icons.download_outlined,
              label: '导出',
              onTap: () => _open(context, PhotoModuleScreen(appState: appState, initialTab: 3)),
            ),
          ],
        );
      case 'notes':
        return _ToolCard(
          index: index,
          icon: Icons.sticky_note_2_outlined,
          title: '便签',
          onTap: () => _open(context, NotesScreen(appState: appState)),
          actions: [
            _SubPill(
              icon: Icons.add,
              label: '新建',
              onTap: () => _open(context, NotesScreen(appState: appState, autoOpenComposer: true)),
            ),
            _SubPill(
              icon: Icons.check_box_outlined,
              label: '待办 ($todoCount)',
              onTap: () => _open(context, NotesScreen(appState: appState, initialFilter: 'todo')),
            ),
          ],
        );
      case 'lan':
        return _ToolCard(
          index: index,
          icon: Icons.wifi_tethering_rounded,
          title: '局域网传输',
          onTap: () => _open(context, LanScreen(appState: appState)),
          actions: [
            _SubPill(
              icon: Icons.upload_file_outlined,
              label: '发文件',
              onTap: () => _open(context, LanScreen(appState: appState, autoPickLocalFile: true)),
            ),
            _SubPill(
              icon: Icons.devices_outlined,
              label: '设备 (${appState.lanDevices.length})',
              onTap: () => _open(context, LanScreen(appState: appState, initialTab: 1)),
            ),
          ],
        );
      default:
        return _ToolCard(
          index: index,
          icon: Icons.account_tree_outlined,
          title: '文件管理',
          onTap: () => _open(context, FilesScreen(appState: appState)),
          actions: [
            _SubPill(
              icon: Icons.add,
              label: '导入',
              onTap: () => _open(context, FilesScreen(appState: appState, autoImport: true)),
            ),
            _SubPill(
              icon: Icons.history_rounded,
              label: '多版本',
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
  final VoidCallback onTap;
  final List<Widget> actions;

  const _ToolCard({
    required this.index,
    required this.icon,
    required this.title,
    required this.onTap,
    required this.actions,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFE4E4E7)),
      ),
      padding: const EdgeInsets.all(14),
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
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: const Color(0xFF18181B),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(icon, color: Colors.white, size: 20),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                        ),
                        const Icon(Icons.chevron_right_rounded, size: 20, color: Color(0xFF71717A)),
                      ],
                    ),
                  ),
                ),
              ),
              ReorderableDragStartListener(
                index: index,
                child: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Icon(Icons.drag_indicator, size: 20, color: Color(0xFF71717A)),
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
  final VoidCallback onTap;

  const _SubPill({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        constraints: const BoxConstraints(minHeight: 34),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: const Color(0xFFF4F4F5),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: const Color(0xFF3F3F46)),
            const SizedBox(width: 5),
            Text(label, style: const TextStyle(fontSize: 12, color: Color(0xFF18181B), fontWeight: FontWeight.w500)),
          ],
        ),
      ),
    );
  }
}
