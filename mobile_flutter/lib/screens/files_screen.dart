import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams, XFile;

import '../models/models.dart';
import '../services/file_storage_service.dart';
import '../services/lan_service.dart';
import '../services/native_bridge.dart';
import '../state/app_state.dart';
import '../theme/sketch_theme.dart';
import '../widgets/sketch_widgets.dart';
import 'lan_screen.dart';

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
  static const _filterGlobal = '__global__';
  static const _filterAll = '__all__';

  late String _projectFilter = widget.appState.activeProject;
  late bool _multiOnly = widget.multiVersionOnly;
  String _searchQuery = '';
  bool _importingFiles = false;
  String? _importStatus;
  final TextEditingController _searchCtrl = TextEditingController();
  final Map<String, bool> _fileExistsCache = {};
  int _lastCheckedCount = -1;

  @override
  void initState() {
    super.initState();
    widget.appState.addListener(_onAppStateChanged);
    unawaited(_refreshFileExistenceCache());
    if (widget.autoImport) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _importNewFiles());
    }
  }

  @override
  void dispose() {
    widget.appState.removeListener(_onAppStateChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onAppStateChanged() {
    if (widget.appState.files.length != _lastCheckedCount) {
      unawaited(_refreshFileExistenceCache());
    }
  }

  Future<void> _refreshFileExistenceCache() async {
    final files = List<ManagedFile>.from(widget.appState.files);
    _lastCheckedCount = files.length;
    final updates = <String, bool>{};
    for (final f in files) {
      final path = f.headVersion.localPath;
      if (path != null && path.isNotEmpty) {
        try {
          updates[path] = await File(path).exists();
        } catch (_) {
          updates[path] = false;
        }
      }
    }
    if (!mounted) return;
    setState(() {
      _fileExistsCache
        ..clear()
        ..addAll(updates);
    });
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Future<void> _importNewFiles() async {
    if (_importingFiles) return;
    final pickedList = await FilePicker.pickFiles();
    if (pickedList.isEmpty || !mounted) return;

    final isGlobalTarget = _projectFilter == _filterGlobal;
    final targetProject = (isGlobalTarget || _projectFilter == _filterAll)
        ? widget.appState.activeProject
        : _projectFilter;

    setState(() {
      _importingFiles = true;
      _importStatus = '正在导入 ${pickedList.length} 个文件至持久存储...';
    });

    int importedCount = 0;
    try {
      for (int i = 0; i < pickedList.length; i++) {
        final picked = pickedList[i];
        if (picked.path == null) continue;
        final src = File(picked.path!);
        if (!await src.exists()) continue;

        if (mounted) {
          setState(() {
            _importStatus = '正在导入 (${i + 1}/${pickedList.length})：${picked.name}';
          });
        }

        final copied = await FileStorageService.copyToManagedStorage(src, picked.name);
        final bytes = await copied.length();
        final sizeText = FileStorageService.formatBytes(bytes);

        final existing = widget.appState.findManagedFileByName(
          picked.name,
          project: targetProject,
          isGlobal: isGlobalTarget,
        );

        if (existing != null && mounted) {
          final action = await showDialog<String>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('发现同名文件', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              content: Text(
                '「${picked.name}」已存在于${existing.isGlobal ? '全局文件' : '项目「${existing.project}」'}（当前 ${existing.currentVersion}），希望如何处理？',
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx, 'cancel'), child: const Text('跳过')),
                OutlinedButton(onPressed: () => Navigator.pop(ctx, 'new'), child: const Text('另存为新文件')),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: SketchColors.files),
                  onPressed: () => Navigator.pop(ctx, 'commit'),
                  child: const Text('提交为新版本'),
                ),
              ],
            ),
          );
          if (action == 'cancel' || action == null) {
            try {
              await copied.delete();
            } catch (_) {}
            continue;
          }
          if (action == 'commit') {
            final nextVer = widget.appState.suggestNextVersion(existing);
            widget.appState.commitNewVersion(
              existing.id,
              ver: nextVer,
              note: '从本机导入更新',
              size: sizeText,
              localPath: copied.path,
            );
            _fileExistsCache[copied.path] = true;
            importedCount++;
            continue;
          }
        }

        widget.appState.addManagedFile(
          name: picked.name,
          project: targetProject,
          isGlobal: isGlobalTarget,
          size: sizeText,
          note: '从本机导入',
          localPath: copied.path,
        );
        _fileExistsCache[copied.path] = true;
        importedCount++;
      }

      if (importedCount > 0 && mounted) {
        _toast(importedCount == 1 ? '已导入文件至持久存储' : '已导入 $importedCount 个文件');
      }
    } finally {
      if (mounted) {
        setState(() {
          _importingFiles = false;
          _importStatus = null;
        });
      }
    }
  }

  List<ManagedFile> _filterFiles({String? overrideFilter}) {
    final proj = overrideFilter ?? _projectFilter;
    return widget.appState.files.where((f) {
      if (proj == _filterGlobal) {
        if (!f.isGlobal) return false;
      } else if (proj != _filterAll) {
        if (f.project != proj && !f.isGlobal) return false;
      }
      if (_multiOnly && f.versions.length <= 1) return false;
      return f.matchesQuery(_searchQuery);
    }).toList();
  }

  String _filterLabel(String key) {
    if (key == _filterGlobal) return '仅全局';
    if (key == _filterAll) return '全部项目';
    return key;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.appState,
      builder: (context, _) {
        final st = widget.appState;
        final effectiveFilter =
            (_projectFilter == _filterGlobal || _projectFilter == _filterAll || st.projects.contains(_projectFilter))
                ? _projectFilter
                : st.activeProject;
        final projTabs = [
          st.activeProject,
          _filterGlobal,
          _filterAll,
          ...st.projects.where((p) => p != st.activeProject),
        ];
        final list = _filterFiles(overrideFilter: effectiveFilter);
        final allMatches = _searchQuery.trim().isNotEmpty && effectiveFilter != _filterAll
            ? _filterFiles(overrideFilter: _filterAll)
            : <ManagedFile>[];

        return Scaffold(
          appBar: AppBar(
            title: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _modeBtn(false, '所有文件'),
                const SizedBox(width: 8),
                _modeBtn(true, '多版本'),
              ],
            ),
            centerTitle: true,
            actions: [
              IconButton(
                tooltip: '导入本机文件（支持多选）',
                icon: _importingFiles
                    ? const NestedSquareLoader(
                        size: 18,
                        outerColor: SketchColors.files,
                        innerColor: SketchColors.notes,
                        strokeWidth: 2.0,
                      )
                    : const Icon(Icons.add_circle_outline, color: SketchColors.files),
                onPressed: _importingFiles ? null : _importNewFiles,
              ),
            ],
          ),
          body: SketchPaperBackground(
            child: Column(
              children: [
                if (_importingFiles && _importStatus != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                    child: SketchLoadingBanner(
                      label: _importStatus!,
                      accentColor: SketchColors.files,
                      fillColor: SketchColors.filesSoft,
                    ),
                  ),

                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _searchQuery = v),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search, size: 18, color: SketchColors.muted),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() => _searchQuery = '');
                              },
                            )
                          : null,
                      hintText: '搜索文件名、格式、项目或版本备注...',
                      isDense: true,
                    ),
                  ),
                ),

                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: Row(
                    children: projTabs.map((key) {
                      final active = effectiveFilter == key;
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(
                            _filterLabel(key),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: active ? Colors.white : SketchColors.ink,
                            ),
                          ),
                          selected: active,
                          selectedColor: SketchColors.files,
                          backgroundColor: SketchColors.surface,
                          side: BorderSide(color: active ? SketchColors.files : SketchColors.softLine, width: 1.2),
                          showCheckmark: false,
                          onSelected: (_) => setState(() => _projectFilter = key),
                        ),
                      );
                    }).toList(),
                  ),
                ),

                Expanded(
                  child: list.isEmpty
                      ? SketchEmptyState(
                          icon: Icons.account_tree_outlined,
                          color: SketchColors.files,
                          fillColor: SketchColors.filesSoft,
                          message: st.files.isEmpty ? '暂无文件，点击右上角 + 导入' : '暂无匹配文件',
                          action: allMatches.isNotEmpty
                              ? OutlinedButton(
                                  onPressed: () => setState(() => _projectFilter = _filterAll),
                                  child: Text('在全部项目中查看 ${allMatches.length} 个匹配结果'),
                                )
                              : (st.files.isEmpty
                                  ? OutlinedButton.icon(
                                      onPressed: _importNewFiles,
                                      icon: const Icon(Icons.upload_file_outlined, size: 16, color: SketchColors.files),
                                      label: const Text('导入本机文件'),
                                    )
                                  : null),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                          itemCount: list.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 11),
                          itemBuilder: (context, i) {
                            final f = list[i];
                            final headPath = f.headVersion.localPath;
                            final hasPhysicalFile = headPath != null && (_fileExistsCache[headPath] ?? false);
                            return _FileCard(
                              file: f,
                              hasPhysicalFile: hasPhysicalFile,
                              onOpen: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => FileVersionDetailScreen(appState: widget.appState, fileId: f.id),
                                ),
                              ).then((_) => _refreshFileExistenceCache()),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _modeBtn(bool multi, String label) {
    final active = _multiOnly == multi;
    return Material(
      color: active ? SketchColors.files : SketchColors.surface,
      borderRadius: BorderRadius.circular(999),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () => setState(() => _multiOnly = multi),
        child: Container(
          constraints: const BoxConstraints(minHeight: 36),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active ? SketchColors.stroke : SketchColors.softLine,
              width: 1.3,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: active ? Colors.white : SketchColors.ink,
            ),
          ),
        ),
      ),
    );
  }
}

class _FileCard extends StatelessWidget {
  final ManagedFile file;
  final bool hasPhysicalFile;
  final VoidCallback onOpen;

  const _FileCard({
    required this.file,
    required this.hasPhysicalFile,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final head = file.headVersion;
    return SketchCard(
      accentStripeColor: SketchColors.files,
      padding: const EdgeInsets.all(14),
      onTap: onOpen,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: SketchColors.filesSoft,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: SketchColors.files, width: 1.4),
                ),
                child: Text(
                  file.ext,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    fontFamily: 'monospace',
                    color: SketchColors.files,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            file.name,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: SketchColors.ink),
                          ),
                        ),
                        if (file.isGlobal) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(color: SketchColors.lan, borderRadius: BorderRadius.circular(4)),
                            child: const Text('全局', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600)),
                          ),
                        ],
                        if (!hasPhysicalFile) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(color: SketchColors.dangerSoft, borderRadius: BorderRadius.circular(4)),
                            child: const Text('缺实体', style: TextStyle(color: SketchColors.danger, fontSize: 10, fontWeight: FontWeight.w700)),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${file.project} · ${head.size} · ${head.time}',
                      style: const TextStyle(fontSize: 12, color: SketchColors.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (int i = 0; i < file.versions.length; i++) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                    decoration: BoxDecoration(
                      color: file.versions[i].ver == file.currentVersion ? SketchColors.files : SketchColors.paper,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: file.versions[i].ver == file.currentVersion ? SketchColors.files : SketchColors.softLine,
                        width: 1.1,
                      ),
                    ),
                    child: Text(
                      file.versions[i].ver,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        fontFamily: 'monospace',
                        color: file.versions[i].ver == file.currentVersion ? Colors.white : SketchColors.ink,
                      ),
                    ),
                  ),
                  if (i < file.versions.length - 1)
                    Container(width: 14, height: 1.5, color: SketchColors.softLine),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class FileVersionDetailScreen extends StatefulWidget {
  final AppState appState;
  final String fileId;

  const FileVersionDetailScreen({super.key, required this.appState, required this.fileId});

  @override
  State<FileVersionDetailScreen> createState() => _FileVersionDetailScreenState();
}

class _FileVersionDetailScreenState extends State<FileVersionDetailScreen> {
  final LanService _lan = LanService();
  final Map<String, bool> _versionExistsCache = {};
  bool _sendingLan = false;
  bool _committingVersion = false;
  double? _sendProgress;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshVersionExistence());
  }

  Future<void> _refreshVersionExistence() async {
    final idx = widget.appState.files.indexWhere((f) => f.id == widget.fileId);
    if (idx < 0) return;
    final file = widget.appState.files[idx];
    final updates = <String, bool>{};
    for (final v in file.versions) {
      final path = v.localPath;
      if (path != null && path.isNotEmpty) {
        try {
          updates[path] = await File(path).exists();
        } catch (_) {
          updates[path] = false;
        }
      }
    }
    if (!mounted) return;
    setState(() {
      _versionExistsCache
        ..clear()
        ..addAll(updates);
    });
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Future<void> _openVersion(ManagedFile file, FileVersion version) async {
    final path = version.localPath;
    if (path == null || !await File(path).exists()) {
      _toast('该版本未绑定本地实体文件，无法打开');
      return;
    }
    final opened = await NativeBridge.openFile(path);
    if (!opened && mounted) {
      await _shareVersion(file, version);
    }
  }

  Future<void> _shareVersion(ManagedFile file, FileVersion version) async {
    if (version.localPath == null || !await File(version.localPath!).exists()) {
      _toast('该版本未绑定本地实体文件，无法分享');
      return;
    }
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(version.localPath!)],
        text: '${file.name} (${version.ver})',
      ),
    );
  }

  Future<void> _sendVersionOverLan(ManagedFile file, FileVersion version) async {
    if (_sendingLan) return;
    if (version.localPath == null || !await File(version.localPath!).exists()) {
      _toast('该版本未绑定本地实体文件，无法发送');
      return;
    }
    final dev = widget.appState.activeLanDevice;
    if (dev == null) {
      if (!mounted) return;
      _toast('请先在「局域网传输」中扫描或添加 Windows 终端');
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => LanScreen(appState: widget.appState, initialTab: 1)),
      );
      return;
    }

    setState(() {
      _sendingLan = true;
      _sendProgress = 0.0;
    });
    try {
      final sent = await _lan.uploadFile(
        dev,
        file: File(version.localPath!),
        sender: widget.appState.deviceName,
        senderId: widget.appState.deviceId,
        project: file.project,
        version: version.ver,
        fileNameOverride: file.name,
        onProgress: (sentBytes, total) {
          if (!mounted) return;
          setState(() {
            _sendProgress = total > 0 ? (sentBytes / total).clamp(0.0, 1.0) : null;
          });
        },
      );
      widget.appState.prependLanItem(sent);
      if (mounted) _toast('已发送 ${file.name} (${version.ver}) 至 ${dev.name}');
    } on LanAuthException {
      if (!mounted) return;
      _toast('需要配对码验证，请前往「局域网传输」输入 PIN');
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => LanScreen(appState: widget.appState)),
      );
    } catch (_) {
      if (mounted) _toast('发送失败：请检查与 ${dev.name} 的局域网连接');
    } finally {
      if (mounted) {
        setState(() {
          _sendingLan = false;
          _sendProgress = null;
        });
      }
    }
  }

  Future<void> _commitNewVersion(ManagedFile file) async {
    if (_committingVersion) return;
    final verCtrl = TextEditingController(text: widget.appState.suggestNextVersion(file));
    final noteCtrl = TextEditingController();
    PlatformFile? pickedFile;
    String? errorText;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          void validateAndSubmit() {
            final v = verCtrl.text.trim();
            if (v.isEmpty) {
              setDialogState(() => errorText = '请输入版本号');
              return;
            }
            if (file.hasVersion(v)) {
              setDialogState(() => errorText = '版本号「$v」已存在，请使用新的版本号');
              return;
            }
            Navigator.pop(ctx, true);
          }

          return AlertDialog(
            title: const Text('提交新版本', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  OutlinedButton.icon(
                    onPressed: () async {
                      final f = await FilePicker.pickFile();
                      if (f != null && f.path != null) {
                        setDialogState(() => pickedFile = f);
                      }
                    },
                    icon: const Icon(Icons.upload_file_outlined, size: 18, color: SketchColors.files),
                    label: Text(
                      pickedFile != null ? '已选：${pickedFile!.name}' : '选择新版实体文件（推荐）',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (pickedFile == null)
                    const Padding(
                      padding: EdgeInsets.only(top: 4, bottom: 6),
                      child: Text(
                        '若不选择新文件，将沿用当前 HEAD 版本的实体文件',
                        style: TextStyle(fontSize: 11, color: SketchColors.muted),
                      ),
                    ),
                  TextField(
                    controller: verCtrl,
                    textInputAction: TextInputAction.next,
                    onChanged: (_) {
                      if (errorText != null) setDialogState(() => errorText = null);
                    },
                    decoration: InputDecoration(labelText: '版本号 (如 v2.0)', errorText: errorText),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: noteCtrl,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => validateAndSubmit(),
                    decoration: const InputDecoration(labelText: '变更备注'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: SketchColors.files),
                onPressed: validateAndSubmit,
                child: const Text('提交'),
              ),
            ],
          );
        },
      ),
    );

    final verText = verCtrl.text.trim();
    final noteText = noteCtrl.text.trim();
    verCtrl.dispose();
    noteCtrl.dispose();

    if (ok != true || verText.isEmpty || !mounted) return;

    setState(() => _committingVersion = true);
    try {
      String? localPath = file.headVersion.localPath;
      String sizeText = file.headVersion.size;
      if (pickedFile != null && pickedFile!.path != null) {
        final src = File(pickedFile!.path!);
        if (await src.exists()) {
          final copied = await FileStorageService.copyToManagedStorage(src, pickedFile!.name);
          localPath = copied.path;
          sizeText = FileStorageService.formatBytes(await copied.length());
          _versionExistsCache[localPath] = true;
        }
      }

      final committed = widget.appState.commitNewVersion(
        file.id,
        ver: verText,
        note: noteText.isEmpty ? '更新版本' : noteText,
        size: sizeText,
        localPath: localPath,
      );
      if (!mounted) return;
      _toast(committed ? '已提交版本 $verText' : '提交失败：版本号重复或无效');
    } finally {
      if (mounted) setState(() => _committingVersion = false);
    }
  }

  Future<void> _editFileInfo(ManagedFile file) async {
    final nameCtrl = TextEditingController(text: file.name);
    String selectedProject = widget.appState.projects.contains(file.project)
        ? file.project
        : widget.appState.activeProject;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('编辑文件信息', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: nameCtrl,
                autofocus: true,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => Navigator.pop(ctx, true),
                decoration: const InputDecoration(labelText: '文件名'),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: selectedProject,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '归属项目'),
                items: widget.appState.projects
                    .map((p) => DropdownMenuItem<String>(value: p, child: Text(p, overflow: TextOverflow.ellipsis)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setDialogState(() => selectedProject = v);
                },
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
          ],
        ),
      ),
    );
    final newName = nameCtrl.text.trim();
    nameCtrl.dispose();
    if (ok == true && newName.isNotEmpty && mounted) {
      widget.appState.updateManagedFile(file.id, name: newName, project: selectedProject);
      _toast('已更新文件信息');
    }
  }

  Future<void> _editVersionNote(ManagedFile file, FileVersion version) async {
    final ctrl = TextEditingController(text: version.note);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('编辑 ${version.ver} 备注', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(ctx, v),
          decoration: const InputDecoration(hintText: '输入变更说明'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('保存')),
        ],
      ),
    );
    ctrl.dispose();
    if (res != null && mounted) {
      widget.appState.updateFileVersionNote(file.id, version.ver, res);
      _toast('已更新备注');
    }
  }

  Future<void> _confirmDeleteFile(ManagedFile file) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除文件', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: Text('确认删除「${file.name}」及其全部 ${file.versions.length} 个版本？此操作不可撤销。'),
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
      widget.appState.deleteManagedFile(file.id);
      Navigator.pop(context);
    }
  }

  Future<void> _confirmDeleteVersion(ManagedFile file, FileVersion version) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除版本', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: Text('确认删除版本「${version.ver}」？'),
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
      widget.appState.deleteFileVersion(file.id, version.ver);
      await _refreshVersionExistence();
      if (mounted) _toast('已删除版本 ${version.ver}');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.appState,
      builder: (context, _) {
        final idx = widget.appState.files.indexWhere((f) => f.id == widget.fileId);
        if (idx < 0) {
          return Scaffold(
            appBar: AppBar(),
            body: const SketchPaperBackground(child: Center(child: Text('文件已删除', style: TextStyle(color: SketchColors.muted)))),
          );
        }
        final file = widget.appState.files[idx];
        final head = file.headVersion;
        final headPath = head.localPath;
        final headExists = headPath != null && (_versionExistsCache[headPath] ?? false);

        return Scaffold(
          appBar: AppBar(
            title: Text(file.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            actions: [
              IconButton(
                tooltip: '编辑文件名或项目',
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => _editFileInfo(file),
              ),
              IconButton(
                tooltip: '删除文件',
                icon: const Icon(Icons.delete_outline, color: SketchColors.danger),
                onPressed: () => _confirmDeleteFile(file),
              ),
            ],
          ),
          body: SketchPaperBackground(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                SketchCard(
                  accentStripeColor: SketchColors.files,
                  child: SwitchListTile(
                    title: const Text('允许跨项目全局访问', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                    subtitle: Text('归属项目：${file.project}', style: const TextStyle(fontSize: 12, color: SketchColors.muted)),
                    value: file.isGlobal,
                    onChanged: (_) => widget.appState.toggleFileGlobal(file.id),
                  ),
                ),
                const SizedBox(height: 12),
                if (_committingVersion)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 10),
                    child: SketchLoadingBanner(
                      label: '正在写入新版本实体文件...',
                      accentColor: SketchColors.files,
                      fillColor: SketchColors.filesSoft,
                    ),
                  ),
                if (_sendingLan)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: SketchLoadingBanner(
                      label: '正在发送至局域网终端...',
                      progress: _sendProgress,
                      accentColor: SketchColors.lan,
                      fillColor: SketchColors.lanSoft,
                    ),
                  ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: SketchColors.files),
                      onPressed: _committingVersion ? null : () => _commitNewVersion(file),
                      icon: const Icon(Icons.add, size: 17),
                      label: const Text('提交新版本'),
                    ),
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        backgroundColor: SketchColors.lanSoft,
                        foregroundColor: SketchColors.lan,
                      ),
                      onPressed: (_sendingLan || !headExists) ? null : () => _sendVersionOverLan(file, head),
                      icon: const Icon(Icons.wifi_tethering_rounded, size: 17),
                      label: const Text('局域网发送 HEAD'),
                    ),
                    OutlinedButton.icon(
                      onPressed: headExists ? () => _openVersion(file, head) : null,
                      icon: const Icon(Icons.open_in_new_rounded, size: 17),
                      label: const Text('打开'),
                    ),
                    OutlinedButton.icon(
                      onPressed: headExists ? () => _shareVersion(file, head) : null,
                      icon: const Icon(Icons.share_outlined, size: 17),
                      label: const Text('分享'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                for (int i = 0; i < file.versions.length; i++)
                  Builder(
                    builder: (_) {
                      final ver = file.versions[i];
                      final isHead = ver.ver == file.currentVersion;
                      final path = ver.localPath;
                      final hasLocal = path != null && (_versionExistsCache[path] ?? false);
                      return IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              width: 24,
                              child: Column(
                                children: [
                                  Container(
                                    width: 13,
                                    height: 13,
                                    margin: const EdgeInsets.only(top: 14),
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: isHead ? SketchColors.files : SketchColors.surface,
                                      border: Border.all(
                                        color: isHead ? SketchColors.files : SketchColors.stroke,
                                        width: 2,
                                      ),
                                    ),
                                  ),
                                  if (i < file.versions.length - 1)
                                    Expanded(child: Container(width: 2, color: SketchColors.softLine)),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SketchCard(
                                margin: const EdgeInsets.only(bottom: 12),
                                padding: const EdgeInsets.all(12),
                                borderColor: isHead ? SketchColors.files : SketchColors.stroke,
                                accentStripeColor: isHead ? SketchColors.files : SketchColors.softLine,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 4,
                                      crossAxisAlignment: WrapCrossAlignment.center,
                                      children: [
                                        Text(
                                          ver.ver,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w800,
                                            fontFamily: 'monospace',
                                            color: SketchColors.ink,
                                          ),
                                        ),
                                        if (isHead)
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(color: SketchColors.files, borderRadius: BorderRadius.circular(4)),
                                            child: const Text('HEAD', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700, fontFamily: 'monospace')),
                                          ),
                                        if (!hasLocal)
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(color: SketchColors.dangerSoft, borderRadius: BorderRadius.circular(4)),
                                            child: const Text('无实体文件', style: TextStyle(color: SketchColors.danger, fontSize: 10, fontWeight: FontWeight.w600)),
                                          ),
                                        Text(
                                          '${ver.size} · ${ver.time}',
                                          style: const TextStyle(fontSize: 11, color: SketchColors.muted),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                    Text(ver.note, style: const TextStyle(fontSize: 13, color: SketchColors.ink)),
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 4,
                                      children: [
                                        if (!isHead)
                                          TextButton(
                                            onPressed: () => widget.appState.checkoutVersion(file.id, ver.ver),
                                            child: const Text('设为 HEAD', style: TextStyle(fontSize: 12)),
                                          ),
                                        TextButton(
                                          onPressed: () => _editVersionNote(file, ver),
                                          child: const Text('编辑备注', style: TextStyle(fontSize: 12)),
                                        ),
                                        if (hasLocal)
                                          TextButton(
                                            onPressed: () => _openVersion(file, ver),
                                            child: const Text('打开', style: TextStyle(fontSize: 12)),
                                          ),
                                        if (hasLocal)
                                          TextButton(
                                            onPressed: () => _shareVersion(file, ver),
                                            child: const Text('分享', style: TextStyle(fontSize: 12)),
                                          ),
                                        if (hasLocal)
                                          TextButton(
                                            onPressed: _sendingLan ? null : () => _sendVersionOverLan(file, ver),
                                            child: const Text('局域网发送', style: TextStyle(fontSize: 12)),
                                          ),
                                        if (file.versions.length > 1)
                                          TextButton(
                                            onPressed: () => _confirmDeleteVersion(file, ver),
                                            child: const Text('删除版本', style: TextStyle(fontSize: 12, color: SketchColors.danger)),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
