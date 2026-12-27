import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/lan_service.dart';
import '../state/app_state.dart';
import 'lan_screen.dart';

class NotesScreen extends StatefulWidget {
  final AppState appState;
  final String initialFilter;
  final bool autoOpenComposer;

  const NotesScreen({
    super.key,
    required this.appState,
    this.initialFilter = 'all',
    this.autoOpenComposer = false,
  });

  @override
  State<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends State<NotesScreen> {
  final LanService _lan = LanService();
  final TextEditingController _searchCtrl = TextEditingController();
  late String _filter = widget.initialFilter;
  bool _currentProjectOnly = false;
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    if (widget.autoOpenComposer) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openComposer());
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Future<void> _openComposer({NoteItem? editing}) async {
    final titleCtrl = TextEditingController(text: editing?.title ?? '');
    final bodyCtrl = TextEditingController(text: editing?.body ?? '');
    bool isTodo = editing?.isTodo ?? (_filter == 'todo' || _filter == 'pending');
    String selectedProject = editing != null && editing.project.isNotEmpty
        ? editing.project
        : widget.appState.activeProject;
    String? errorMsg;

    final projectChoices = <String>{
      '',
      ...widget.appState.projects,
      if (selectedProject.isNotEmpty) selectedProject,
    }.toList();

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, 18, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    editing == null ? '新建便签' : '编辑便签',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: titleCtrl,
                    autofocus: editing == null,
                    textInputAction: TextInputAction.next,
                    onChanged: (_) {
                      if (errorMsg != null) setModalState(() => errorMsg = null);
                    },
                    decoration: const InputDecoration(hintText: '标题', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: bodyCtrl,
                    minLines: 3,
                    maxLines: 6,
                    onChanged: (_) {
                      if (errorMsg != null) setModalState(() => errorMsg = null);
                    },
                    decoration: const InputDecoration(hintText: '现场记录内容（IP、端口、账号、整改事项...）', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: projectChoices.contains(selectedProject) ? selectedProject : '',
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: '关联项目',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: projectChoices
                        .map(
                          (p) => DropdownMenuItem<String>(
                            value: p,
                            child: Text(p.isEmpty ? '不限项目（全局）' : p, overflow: TextOverflow.ellipsis),
                          ),
                        )
                        .toList(),
                    onChanged: (v) => setModalState(() => selectedProject = v ?? ''),
                  ),
                  CheckboxListTile(
                    value: isTodo,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('标记为待办事项', style: TextStyle(fontSize: 14)),
                    onChanged: (v) => setModalState(() => isTodo = v ?? false),
                  ),
                  if (errorMsg != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(errorMsg!, style: const TextStyle(fontSize: 12, color: Colors.redAccent)),
                    ),
                  FilledButton(
                    style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                    onPressed: () {
                      final t = titleCtrl.text.trim();
                      final b = bodyCtrl.text.trim();
                      if (t.isEmpty && b.isEmpty) {
                        setModalState(() => errorMsg = '请至少填写标题或内容');
                        return;
                      }
                      if (editing == null) {
                        widget.appState.addNote(
                          title: t.isEmpty ? '现场速记' : t,
                          body: b,
                          isTodo: isTodo,
                          project: selectedProject,
                        );
                      } else {
                        widget.appState.updateNote(
                          editing.id,
                          title: t.isEmpty ? '现场速记' : t,
                          body: b,
                          isTodo: isTodo,
                          project: selectedProject,
                        );
                      }
                      Navigator.pop(ctx);
                    },
                    child: Text(editing == null ? '保存' : '更新保存'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    titleCtrl.dispose();
    bodyCtrl.dispose();
  }

  Future<void> _sendNoteToLan(NoteItem note) async {
    final dev = widget.appState.activeLanDevice;
    if (dev == null) {
      _toast('请先在「局域网传输」中连接 Windows 终端');
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => LanScreen(appState: widget.appState, initialTab: 1)),
      );
      return;
    }
    final content = note.body.isEmpty ? note.title : '${note.title}\n${note.body}';
    try {
      final sent = await _lan.sendText(
        dev,
        sender: widget.appState.deviceName,
        text: content,
      );
      widget.appState.prependLanItem(sent);
      _toast('已发送至 ${dev.name}');
    } catch (_) {
      _toast('发送失败：无法连接 ${dev.name}');
    }
  }

  Future<void> _confirmDeleteNote(NoteItem note) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除便签', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        content: Text('确认删除便签「${note.title}」？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      final removed = widget.appState.deleteNote(note.id);
      if (removed != null && mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('已删除「${removed.title}」'),
              duration: const Duration(seconds: 4),
              action: SnackBarAction(
                label: '撤销',
                onPressed: () => widget.appState.restoreNote(removed),
              ),
            ),
          );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.appState,
      builder: (context, _) {
        final activeProj = widget.appState.activeProject;
        final list = widget.appState.notes.where((n) {
          if (_currentProjectOnly && n.project.isNotEmpty && n.project != activeProj) {
            return false;
          }
          if (_filter == 'todo' && !n.isTodo) return false;
          if (_filter == 'pending' && (!n.isTodo || n.done)) return false;
          if (_filter == 'pinned' && !n.pinned) return false;
          return n.matchesQuery(_searchQuery);
        }).toList()
          ..sort((a, b) {
            final pinCmp = (b.pinned ? 1 : 0).compareTo(a.pinned ? 1 : 0);
            if (pinCmp != 0) return pinCmp;
            // Push completed todos below unfinished items
            final doneCmp = (a.done ? 1 : 0).compareTo(b.done ? 1 : 0);
            return doneCmp;
          });

        return Scaffold(
          appBar: AppBar(
            title: const Text('便签', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            actions: [
              IconButton(
                tooltip: '新建便签',
                icon: const Icon(Icons.add),
                onPressed: () => _openComposer(),
              ),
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
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _searchQuery = '');
                            },
                          )
                        : null,
                    hintText: '搜索便签标题、内容或项目...',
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
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Row(
                  children: [
                    _chip('all', '全部'),
                    const SizedBox(width: 6),
                    _chip('todo', '待办'),
                    const SizedBox(width: 6),
                    _chip('pending', '未完成'),
                    const SizedBox(width: 6),
                    _chip('pinned', '置顶'),
                    const SizedBox(width: 10),
                    FilterChip(
                      label: Text(
                        '仅当前项目',
                        style: TextStyle(
                          fontSize: 12,
                          color: _currentProjectOnly ? Colors.white : const Color(0xFF3F3F46),
                        ),
                      ),
                      selected: _currentProjectOnly,
                      selectedColor: const Color(0xFF18181B),
                      backgroundColor: Colors.white,
                      showCheckmark: false,
                      onSelected: (v) => setState(() => _currentProjectOnly = v),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: list.isEmpty
                    ? Center(
                        child: Text(
                          _searchQuery.isNotEmpty ? '没有匹配的便签' : '暂无便签，点击右上角 + 新建',
                          style: const TextStyle(color: Color(0xFF52525B), fontSize: 13),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: list.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, i) {
                          final n = list[i];
                          return Material(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: () => _openComposer(editing: n),
                              child: Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: n.pinned ? const Color(0xFF18181B) : const Color(0xFFE4E4E7),
                                  ),
                                ),
                                padding: const EdgeInsets.fromLTRB(12, 12, 8, 10),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        if (n.isTodo)
                                          Checkbox(
                                            value: n.done,
                                            onChanged: (_) => widget.appState.toggleNoteDone(n.id),
                                          ),
                                        Expanded(
                                          child: Padding(
                                            padding: const EdgeInsets.only(top: 4),
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  n.title,
                                                  style: TextStyle(
                                                    fontSize: 14,
                                                    fontWeight: FontWeight.w600,
                                                    decoration: n.done ? TextDecoration.lineThrough : null,
                                                    color: n.done ? const Color(0xFF71717A) : const Color(0xFF18181B),
                                                  ),
                                                ),
                                                if (n.body.isNotEmpty) ...[
                                                  const SizedBox(height: 4),
                                                  SelectableText(
                                                    n.body,
                                                    style: const TextStyle(fontSize: 13, color: Color(0xFF3F3F46), height: 1.45),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            '${n.project.isNotEmpty ? '${n.project} · ' : ''}${n.updatedAt}',
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontSize: 11, color: Color(0xFF52525B)),
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: '复制内容',
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.copy_outlined, size: 18, color: Color(0xFF52525B)),
                                          onPressed: () {
                                            final copyText = n.body.isEmpty ? n.title : '${n.title}\n${n.body}';
                                            Clipboard.setData(ClipboardData(text: copyText));
                                            _toast('已复制便签内容');
                                          },
                                        ),
                                        IconButton(
                                          tooltip: '通过局域网发送',
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.wifi_tethering_rounded, size: 18, color: Color(0xFF52525B)),
                                          onPressed: () => _sendNoteToLan(n),
                                        ),
                                        IconButton(
                                          tooltip: n.pinned ? '取消置顶' : '置顶',
                                          visualDensity: VisualDensity.compact,
                                          icon: Icon(
                                            n.pinned ? Icons.push_pin : Icons.push_pin_outlined,
                                            size: 18,
                                            color: n.pinned ? const Color(0xFF18181B) : const Color(0xFF71717A),
                                          ),
                                          onPressed: () => widget.appState.toggleNotePin(n.id),
                                        ),
                                        IconButton(
                                          tooltip: '删除便签',
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.delete_outline, size: 18, color: Color(0xFF71717A)),
                                          onPressed: () => _confirmDeleteNote(n),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _chip(String key, String label) {
    final active = _filter == key;
    return ChoiceChip(
      label: Text(label, style: TextStyle(fontSize: 12, color: active ? Colors.white : const Color(0xFF3F3F46))),
      selected: active,
      selectedColor: const Color(0xFF18181B),
      backgroundColor: Colors.white,
      showCheckmark: false,
      onSelected: (_) => setState(() => _filter = key),
    );
  }
}
