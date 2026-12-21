import 'package:flutter/material.dart';
import '../state/app_state.dart';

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
  late String _filter = widget.initialFilter;

  @override
  void initState() {
    super.initState();
    if (widget.autoOpenComposer) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openComposer());
    }
  }

  Future<void> _openComposer() async {
    final titleCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();
    bool isTodo = _filter == 'todo';

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Padding(
          padding: EdgeInsets.fromLTRB(20, 18, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('新建便签', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              TextField(
                controller: titleCtrl,
                decoration: const InputDecoration(hintText: '标题', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: bodyCtrl,
                maxLines: 3,
                decoration: const InputDecoration(hintText: '现场记录内容...', border: OutlineInputBorder()),
              ),
              CheckboxListTile(
                value: isTodo,
                contentPadding: EdgeInsets.zero,
                title: const Text('标记为待办事项', style: TextStyle(fontSize: 13)),
                onChanged: (v) => setModalState(() => isTodo = v ?? false),
              ),
              FilledButton(
                onPressed: () {
                  if (titleCtrl.text.trim().isEmpty && bodyCtrl.text.trim().isEmpty) return;
                  widget.appState.addNote(
                    title: titleCtrl.text.trim().isEmpty ? '现场速记' : titleCtrl.text.trim(),
                    body: bodyCtrl.text.trim(),
                    isTodo: isTodo,
                  );
                  Navigator.pop(ctx);
                },
                child: const Text('保存'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.appState,
      builder: (context, _) {
        final list = widget.appState.notes.where((n) {
          if (_filter == 'todo') return n.isTodo;
          if (_filter == 'pinned') return n.pinned;
          return true;
        }).toList()
          ..sort((a, b) => (b.pinned ? 1 : 0).compareTo(a.pinned ? 1 : 0));

        return Scaffold(
          appBar: AppBar(
            title: const Text('便签', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            actions: [
              IconButton(icon: const Icon(Icons.add), onPressed: _openComposer),
            ],
          ),
          body: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Row(
                  children: [
                    _chip('all', '全部'),
                    const SizedBox(width: 8),
                    _chip('todo', '待办'),
                    const SizedBox(width: 8),
                    _chip('pinned', '置顶'),
                  ],
                ),
              ),
              Expanded(
                child: list.isEmpty
                    ? const Center(child: Text('暂无便签', style: TextStyle(color: Color(0xFFA1A1AA))))
                    : ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: list.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, i) {
                          final n = list[i];
                          return Container(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: const Color(0xFFE4E4E7)),
                            ),
                            padding: const EdgeInsets.all(14),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (n.isTodo)
                                  Checkbox(
                                    value: n.done,
                                    onChanged: (_) => widget.appState.toggleNoteDone(n.id),
                                  ),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        n.title,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          decoration: n.done ? TextDecoration.lineThrough : null,
                                        ),
                                      ),
                                      if (n.body.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(n.body, style: const TextStyle(fontSize: 12, color: Color(0xFF52525B))),
                                      ],
                                      const SizedBox(height: 6),
                                      Text(n.updatedAt, style: const TextStyle(fontSize: 11, color: Color(0xFFA1A1AA))),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  icon: Icon(
                                    n.pinned ? Icons.push_pin : Icons.push_pin_outlined,
                                    size: 18,
                                    color: n.pinned ? const Color(0xFF18181B) : const Color(0xFFA1A1AA),
                                  ),
                                  onPressed: () => widget.appState.toggleNotePin(n.id),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline, size: 18, color: Color(0xFFA1A1AA)),
                                  onPressed: () => widget.appState.deleteNote(n.id),
                                ),
                              ],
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
      label: Text(label, style: TextStyle(fontSize: 12, color: active ? Colors.white : const Color(0xFF52525B))),
      selected: active,
      selectedColor: const Color(0xFF18181B),
      backgroundColor: Colors.white,
      showCheckmark: false,
      onSelected: (_) => setState(() => _filter = key),
    );
  }
}
