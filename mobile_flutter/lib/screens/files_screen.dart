import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/app_state.dart';

class FilesScreen extends StatefulWidget {
  final AppState appState;
  final bool multiVersionOnly;
  final bool autoImport;

  const FilesScreen({
    super.key,
    required this.appState,
    this.multiVersionOnly = false,
    this.autoImport = false,
  });

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends State<FilesScreen> {
  late String _projectFilter = widget.appState.activeProject;
  late bool _multiOnly = widget.multiVersionOnly;
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.autoImport) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _importNewFile());
    }
  }

  Future<void> _importNewFile() async {
    final res = await FilePicker.platform.pickFiles();
    if (res == null || res.files.single.path == null) return;
    final picked = res.files.single;
    final f = File(picked.path!);
    final bytes = await f.length();
    final sizeText = bytes >= 1024 * 1024
        ? '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB'
        : '${(bytes / 1024).toStringAsFixed(1)} KB';

    widget.appState.addManagedFile(
      name: picked.name,
      project: _projectFilter == '全局' || _projectFilter == '全部' ? widget.appState.activeProject : _projectFilter,
      isGlobal: _projectFilter == '全局',
      size: sizeText,
      note: '从本机导入',
      localPath: picked.path,
    );
  }

  List<ManagedFile> _filterFiles({String? overrideProject}) {
    final proj = overrideProject ?? _projectFilter;
    return widget.appState.files.where((f) {
      if (proj == '全局') {
        if (!f.isGlobal) return false;
      } else if (proj != '全部') {
        if (f.project != proj && !f.isGlobal) return false;
      }
      if (_multiOnly && f.versions.length <= 1) return false;
      return f.matchesQuery(_searchQuery);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.appState,
      builder: (context, _) {
        final st = widget.appState;
        final effectiveFilter =
            (_projectFilter == '全局' || _projectFilter == '全部' || st.projects.contains(_projectFilter))
                ? _projectFilter
                : st.activeProject;
        final projTabs = [
          st.activeProject,
          '全局',
          '全部',
          ...st.projects.where((p) => p != st.activeProject),
        ];
        final list = _filterFiles(overrideProject: effectiveFilter);
        final allMatches = _searchQuery.trim().isNotEmpty && effectiveFilter != '全部'
            ? _filterFiles(overrideProject: '全部')
            : <ManagedFile>[];

        return Scaffold(
          appBar: AppBar(
            title: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _modeBtn(false, '全部文件'),
                const SizedBox(width: 6),
                _modeBtn(true, '多版本'),
              ],
            ),
            centerTitle: true,
            actions: [
              IconButton(icon: const Icon(Icons.add), onPressed: _importNewFile),
            ],
          ),
          body: Column(
            children: [
              // Live Search Bar
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _searchQuery = v),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search, size: 18),
                    suffixIcon: _searchQuery.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close, size: 16),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _searchQuery = '');
                            },
                          )
                        : null,
                    hintText: '搜索文件名、格式、项目或版本备注...',
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFFE4E4E7)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFFE4E4E7)),
                    ),
                  ),
                ),
              ),

              // Project / Global / All Filter Pills
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Row(
                  children: projTabs.map((p) {
                    final active = effectiveFilter == p;
                    return Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(p, style: TextStyle(fontSize: 12, color: active ? Colors.white : const Color(0xFF52525B))),
                        selected: active,
                        selectedColor: const Color(0xFF18181B),
                        backgroundColor: Colors.white,
                        showCheckmark: false,
                        onSelected: (_) => setState(() => _projectFilter = p),
                      ),
                    );
                  }).toList(),
                ),
              ),

              Expanded(
                child: list.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              st.files.isEmpty ? '暂无文件，点击右上角 + 导入' : '暂无匹配文件',
                              style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 13),
                            ),
                            if (allMatches.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              OutlinedButton(
                                onPressed: () => setState(() => _projectFilter = '全部'),
                                child: Text('在全部项目中查看 ${allMatches.length} 个匹配结果'),
                              ),
                            ],
                          ],
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                        itemCount: list.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, i) => _FileCard(
                          file: list[i],
                          onOpen: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => FileVersionDetailScreen(appState: widget.appState, fileId: list[i].id),
                            ),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _modeBtn(bool multi, String label) {
    final active = _multiOnly == multi;
    return GestureDetector(
      onTap: () => setState(() => _multiOnly = multi),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: active ? const Color(0xFF18181B) : const Color(0xFFE4E4E7),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(label, style: TextStyle(fontSize: 12, color: active ? Colors.white : const Color(0xFF52525B))),
      ),
    );
  }
}

class _FileCard extends StatelessWidget {
  final ManagedFile file;
  final VoidCallback onOpen;

  const _FileCard({required this.file, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final head = file.headVersion;
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFE4E4E7)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: const Color(0xFFF4F4F5), borderRadius: BorderRadius.circular(10)),
                  child: Text(file.ext, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, fontFamily: 'monospace')),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(file.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                          ),
                          if (file.isGlobal) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(color: const Color(0xFF18181B), borderRadius: BorderRadius.circular(4)),
                              child: const Text('全局', style: TextStyle(color: Colors.white, fontSize: 9)),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text('${file.project} · ${head.size} · ${head.time}', style: const TextStyle(fontSize: 11, color: Color(0xFF71717A))),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            // Mini Horizontal Git Version Rail
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (int i = 0; i < file.versions.length; i++) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: file.versions[i].ver == file.currentVersion ? const Color(0xFF18181B) : const Color(0xFFF4F4F5),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        file.versions[i].ver,
                        style: TextStyle(
                          fontSize: 10,
                          fontFamily: 'monospace',
                          color: file.versions[i].ver == file.currentVersion ? Colors.white : const Color(0xFF52525B),
                        ),
                      ),
                    ),
                    if (i < file.versions.length - 1)
                      Container(width: 14, height: 1.5, color: const Color(0xFFD4D4D8)),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class FileVersionDetailScreen extends StatelessWidget {
  final AppState appState;
  final String fileId;

  const FileVersionDetailScreen({super.key, required this.appState, required this.fileId});

  Future<void> _commitNewVersion(BuildContext context, ManagedFile file) async {
    final verCtrl = TextEditingController(text: 'v1.${file.versions.length}');
    final noteCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('提交新版本', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: verCtrl, decoration: const InputDecoration(labelText: '版本号 (如 v2.2)')),
            TextField(controller: noteCtrl, decoration: const InputDecoration(labelText: '变更备注')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('提交')),
        ],
      ),
    );
    if (ok == true && verCtrl.text.trim().isNotEmpty) {
      appState.commitNewVersion(file.id, ver: verCtrl.text.trim(), note: noteCtrl.text.trim().isEmpty ? '更新版本' : noteCtrl.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: appState,
      builder: (context, _) {
        final idx = appState.files.indexWhere((f) => f.id == fileId);
        if (idx < 0) {
          return Scaffold(appBar: AppBar(), body: const Center(child: Text('文件已删除')));
        }
        final file = appState.files[idx];
        return Scaffold(
          appBar: AppBar(
            title: Text(file.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            actions: [
              IconButton(
                icon: const Icon(Icons.delete_outline),
                onPressed: () {
                  appState.deleteManagedFile(file.id);
                  Navigator.pop(context);
                },
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              SwitchListTile(
                tileColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: Color(0xFFE4E4E7))),
                title: const Text('允许跨项目全局访问', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                subtitle: Text('归属项目：${file.project}', style: const TextStyle(fontSize: 11)),
                value: file.isGlobal,
                onChanged: (_) => appState.toggleFileGlobal(file.id),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () => _commitNewVersion(context, file),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('提交新版本 (Commit)'),
              ),
              const SizedBox(height: 16),
              // Vertical Git Commit Timeline
              for (int i = 0; i < file.versions.length; i++)
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: 24,
                        child: Column(
                          children: [
                            Container(
                              width: 12,
                              height: 12,
                              margin: const EdgeInsets.only(top: 14),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: file.versions[i].ver == file.currentVersion ? const Color(0xFF18181B) : Colors.white,
                                border: Border.all(color: const Color(0xFF18181B), width: 2),
                              ),
                            ),
                            if (i < file.versions.length - 1)
                              Expanded(child: Container(width: 2, color: const Color(0xFFE4E4E7))),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: file.versions[i].ver == file.currentVersion ? const Color(0xFF18181B) : const Color(0xFFE4E4E7),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Text(file.versions[i].ver, style: const TextStyle(fontWeight: FontWeight.w700, fontFamily: 'monospace')),
                                  if (file.versions[i].ver == file.currentVersion) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(color: const Color(0xFF18181B), borderRadius: BorderRadius.circular(4)),
                                      child: const Text('HEAD', style: TextStyle(color: Colors.white, fontSize: 9, fontFamily: 'monospace')),
                                    ),
                                  ],
                                  const Spacer(),
                                  Text('${file.versions[i].size} · ${file.versions[i].time}',
                                      style: const TextStyle(fontSize: 11, color: Color(0xFF71717A))),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(file.versions[i].note, style: const TextStyle(fontSize: 12, color: Color(0xFF3F3F46))),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  if (file.versions[i].ver != file.currentVersion)
                                    TextButton(
                                      onPressed: () => appState.checkoutVersion(file.id, file.versions[i].ver),
                                      child: const Text('设为当前 HEAD', style: TextStyle(fontSize: 12)),
                                    ),
                                  if (file.versions.length > 1)
                                    TextButton(
                                      onPressed: () => appState.deleteFileVersion(file.id, file.versions[i].ver),
                                      child: const Text('删除版本', style: TextStyle(fontSize: 12, color: Colors.redAccent)),
                                    ),
                                ],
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
        );
      },
    );
  }
}
