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

  Future<void> _showAddProjectDialog(BuildContext context) async {
    final ctrl = TextEditingController();
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建项目', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '输入项目名称'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('创建')),
        ],
      ),
    );
    if (res != null && res.trim().isNotEmpty) {
      appState.addProject(res);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          // Top Inline Anchored Project Dropdown (no bottom sheet)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 8),
            child: Row(
              children: [
                PopupMenuButton<String>(
                  offset: const Offset(0, 38),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  color: Colors.white,
                  onSelected: (val) {
                    if (val == '__add__') {
                      _showAddProjectDialog(context);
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
                            Text(p, style: const TextStyle(fontSize: 13)),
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
                  ],
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        appState.activeProject,
                        style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700, letterSpacing: -0.3),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.keyboard_arrow_down_rounded, size: 20, color: Color(0xFF71717A)),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Reorderable 1-row-per-tool list (long-press drag reorder)
          Expanded(
            child: ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
              itemCount: appState.toolOrder.length,
              onReorder: appState.reorderTools,
              itemBuilder: (context, index) {
                final toolId = appState.toolOrder[index];
                return Padding(
                  key: ValueKey(toolId),
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _buildToolRow(context, toolId),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToolRow(BuildContext context, String toolId) {
    final todoCount = appState.notes.where((n) => n.isTodo && !n.done).length;
    switch (toolId) {
      case 'photo':
        return _ToolCard(
          icon: Icons.camera_alt_outlined,
          title: '拍照归档',
          onTap: () => _open(context, PhotoModuleScreen(appState: appState, initialTab: 0)),
          actions: [
            _SubPill(
              icon: Icons.photo_library_outlined,
              label: '归档 (${appState.photos.length})',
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
          icon: Icons.wifi_tethering_rounded,
          title: '局域网传输',
          onTap: () => _open(context, LanScreen(appState: appState)),
          actions: [
            _SubPill(
              icon: Icons.upload_file_outlined,
              label: '发文件',
              onTap: () => _open(context, LanScreen(appState: appState)),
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
  final IconData icon;
  final String title;
  final VoidCallback onTap;
  final List<Widget> actions;

  const _ToolCard({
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
          InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: const Color(0xFF18181B),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, color: Colors.white, size: 19),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                ),
                const Icon(Icons.drag_indicator, size: 18, color: Color(0xFFD4D4D8)),
                const SizedBox(width: 4),
                const Icon(Icons.chevron_right_rounded, size: 18, color: Color(0xFFA1A1AA)),
              ],
            ),
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 12),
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
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFFF4F4F5),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: const Color(0xFF52525B)),
            const SizedBox(width: 5),
            Text(label, style: const TextStyle(fontSize: 12, color: Color(0xFF27272A), fontWeight: FontWeight.w500)),
          ],
        ),
      ),
    );
  }
}
