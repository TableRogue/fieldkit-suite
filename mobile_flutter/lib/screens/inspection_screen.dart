import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams, XFile;

import '../models/vision_models.dart';
import '../services/file_storage_service.dart';
import '../services/lan_service.dart';
import '../services/report_generator_service.dart';
import '../state/app_state.dart';
import '../theme/sketch_theme.dart';
import '../widgets/sketch_widgets.dart';

/// Engineering acceptance checklist, defect closure tickets, handwritten signature pad & delivery report workshop.
class InspectionScreen extends StatefulWidget {
  final AppState appState;
  final int initialTab; // 0: 验收清单, 1: 整改闭环, 2: 签收报告

  const InspectionScreen({
    super.key,
    required this.appState,
    this.initialTab = 0,
  });

  @override
  State<InspectionScreen> createState() => _InspectionScreenState();
}

class _InspectionScreenState extends State<InspectionScreen> {
  final LanService _lan = LanService();
  late int _tab = widget.initialTab;
  String _defectStatusFilter = 'all';
  bool _busyReport = false;

  // Signature Pad state
  final TextEditingController _signerNameCtrl = TextEditingController();
  String _signerRole = '甲方代表';
  final List<List<Offset>> _sigStrokes = [];
  List<Offset>? _activeSigStroke;

  @override
  void initState() {
    super.initState();
    final existing = widget.appState.currentSignature;
    if (existing != null) {
      _signerNameCtrl.text = existing.signerName;
      _signerRole = existing.signerRole;
    }
  }

  @override
  void dispose() {
    _signerNameCtrl.dispose();
    super.dispose();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Future<void> _showTemplateSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: SketchColors.surface,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('导入标准验收模板', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              for (final entry in AppState.inspectionTemplates.entries)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: SketchCard(
                    accentStripeColor: SketchColors.inspect,
                    onTap: () {
                      final added = widget.appState.applyInspectionTemplate(entry.key);
                      Navigator.pop(ctx);
                      _toast(added > 0 ? '已导入 $added 项检查标准' : '模板项均已存在');
                    },
                    child: ListTile(
                      title: Text(entry.key, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                      subtitle: Text('包含 ${entry.value.length} 个标准核查节点', style: const TextStyle(fontSize: 11.5, color: SketchColors.muted)),
                      trailing: const Icon(Icons.add_circle_outline, color: SketchColors.inspect),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showAddCheckDialog() async {
    final phaseCtrl = TextEditingController(text: '现场核查');
    final titleCtrl = TextEditingController();
    final stdCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新增检查项', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: phaseCtrl, decoration: const InputDecoration(labelText: '所属阶段')),
            const SizedBox(height: 8),
            TextField(controller: titleCtrl, decoration: const InputDecoration(labelText: '检查项名称')),
            const SizedBox(height: 8),
            TextField(controller: stdCtrl, decoration: const InputDecoration(labelText: '验收标准（选填）')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SketchColors.inspect),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    if (ok == true && titleCtrl.text.trim().isNotEmpty) {
      widget.appState.addInspectionItem(
        phase: phaseCtrl.text,
        title: titleCtrl.text,
        standard: stdCtrl.text,
      );
      _toast('已新增检查项');
    }
    phaseCtrl.dispose();
    titleCtrl.dispose();
    stdCtrl.dispose();
  }

  Future<void> _showDefectEditor({DefectTicket? editing}) async {
    final titleCtrl = TextEditingController(text: editing?.title ?? '');
    final locCtrl = TextEditingController(
      text: editing?.locationTag ?? widget.appState.selectedTags.where((e) => e.trim().isNotEmpty).join(' / '),
    );
    final assigneeCtrl = TextEditingController(text: editing?.assignee ?? '');
    final descCtrl = TextEditingController(text: editing?.description ?? '');
    final resCtrl = TextEditingController(text: editing?.resolution ?? '');
    String severity = editing?.severity ?? 'medium';
    String status = editing?.status ?? 'open';

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SketchColors.surface,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, 16, 18, MediaQuery.of(ctx).viewInsets.bottom + 18),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const SketchIconBadge(
                        icon: Icons.build_circle_outlined,
                        color: SketchColors.danger,
                        fillColor: SketchColors.dangerSoft,
                        size: 34,
                        iconSize: 18,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          editing == null ? '新建隐患整改单' : '编辑整改单',
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (editing != null)
                        IconButton(
                          icon: const Icon(Icons.delete_outline, color: SketchColors.danger),
                          onPressed: () {
                            widget.appState.deleteDefect(editing.id);
                            Navigator.pop(ctx);
                            _toast('已删除整改单');
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(controller: titleCtrl, decoration: const InputDecoration(labelText: '隐患标题')),
                  const SizedBox(height: 8),
                  TextField(controller: locCtrl, decoration: const InputDecoration(labelText: '点位 / 标签位置')),
                  const SizedBox(height: 8),
                  TextField(controller: assigneeCtrl, decoration: const InputDecoration(labelText: '整改责任人')),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final sev in const ['high', 'medium', 'low'])
                        ChoiceChip(
                          label: Text(
                            DefectTicket.severityLabel(sev),
                            style: TextStyle(fontSize: 11.5, color: severity == sev ? Colors.white : SketchColors.ink),
                          ),
                          selected: severity == sev,
                          selectedColor: DefectTicket.severityColor(sev),
                          showCheckmark: false,
                          onSelected: (_) => setModal(() => severity = sev),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final st in const ['open', 'in_progress', 'verified'])
                        ChoiceChip(
                          label: Text(
                            DefectTicket.statusLabel(st),
                            style: TextStyle(fontSize: 11.5, color: status == st ? Colors.white : SketchColors.ink),
                          ),
                          selected: status == st,
                          selectedColor: DefectTicket.statusColor(st),
                          showCheckmark: false,
                          onSelected: (_) => setModal(() => status = st),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(controller: descCtrl, minLines: 2, maxLines: 3, decoration: const InputDecoration(labelText: '问题描述')),
                  const SizedBox(height: 8),
                  TextField(controller: resCtrl, minLines: 1, maxLines: 2, decoration: const InputDecoration(labelText: '复验 / 处理结果')),
                  const SizedBox(height: 12),
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: SketchColors.inspect),
                    onPressed: () {
                      if (titleCtrl.text.trim().isEmpty) return;
                      if (editing == null) {
                        widget.appState.addDefect(
                          title: titleCtrl.text,
                          locationTag: locCtrl.text,
                          severity: severity,
                          status: status,
                          assignee: assigneeCtrl.text,
                          description: descCtrl.text,
                          resolution: resCtrl.text,
                        );
                        _toast('已创建整改单');
                      } else {
                        widget.appState.updateDefect(
                          editing.id,
                          title: titleCtrl.text,
                          locationTag: locCtrl.text,
                          severity: severity,
                          status: status,
                          assignee: assigneeCtrl.text,
                          description: descCtrl.text,
                          resolution: resCtrl.text,
                        );
                        _toast('已更新整改单');
                      }
                      Navigator.pop(ctx);
                    },
                    child: Text(editing == null ? '创建整改单' : '保存修改'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    titleCtrl.dispose();
    locCtrl.dispose();
    assigneeCtrl.dispose();
    descCtrl.dispose();
    resCtrl.dispose();
  }

  Future<void> _saveReportHtmlToFiles() async {
    if (_busyReport) return;
    setState(() => _busyReport = true);
    try {
      final html = ReportGeneratorService.generateDeliveryHtml(widget.appState);
      final f = await ReportGeneratorService.saveReportToDocuments(
        content: html,
        projectName: widget.appState.activeProject,
        extension: 'html',
      );
      final managed = await FileStorageService.copyToManagedStorage(f, f.uri.pathSegments.last);
      final bytes = await managed.length();
      final existing = widget.appState.findManagedFileByName(
        '${widget.appState.activeProject}_交付验收报告.html',
        project: widget.appState.activeProject,
      );
      if (existing != null) {
        final nextVer = widget.appState.suggestNextVersion(existing);
        widget.appState.commitNewVersion(
          existing.id,
          ver: nextVer,
          note: '交付验收报告自动归档',
          size: FileStorageService.formatBytes(bytes),
          localPath: managed.path,
        );
      } else {
        widget.appState.addManagedFile(
          name: '${widget.appState.activeProject}_交付验收报告.html',
          project: widget.appState.activeProject,
          size: FileStorageService.formatBytes(bytes),
          note: '暖米素描本单文件 HTML 报告',
          localPath: managed.path,
        );
      }
      _toast('已生成 HTML 报告并版本化存入「文件管理」');
    } catch (e) {
      _toast('生成报告失败：$e');
    } finally {
      if (mounted) setState(() => _busyReport = false);
    }
  }

  Future<void> _shareMarkdownReport() async {
    if (_busyReport) return;
    setState(() => _busyReport = true);
    try {
      final md = ReportGeneratorService.generateDeliveryMarkdown(widget.appState);
      final f = await ReportGeneratorService.saveReportToDocuments(
        content: md,
        projectName: widget.appState.activeProject,
        extension: 'md',
      );
      await SharePlus.instance.share(
        ShareParams(files: [XFile(f.path)], text: '${widget.appState.activeProject} 交付验收报告'),
      );
    } catch (e) {
      _toast('分享报告失败：$e');
    } finally {
      if (mounted) setState(() => _busyReport = false);
    }
  }

  Future<void> _syncReportToDesktop() async {
    final dev = widget.appState.activeLanDevice;
    if (dev == null) {
      _toast('请先在「局域网传输」连接电脑端');
      return;
    }
    setState(() => _busyReport = true);
    try {
      final md = ReportGeneratorService.generateDeliveryMarkdown(widget.appState);
      final payload = widget.appState.buildProjectSnapshotPayload(reportMarkdown: md);
      await _lan.pushProjectSnapshot(dev, payload);
      _toast('已将项目快照与报告同步至 ${dev.name}');
    } catch (e) {
      _toast('同步失败：$e');
    } finally {
      if (mounted) setState(() => _busyReport = false);
    }
  }

  void _previewMarkdownDialog() {
    final md = ReportGeneratorService.generateDeliveryMarkdown(widget.appState);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('交付报告摘要预览', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: SizedBox(
          width: double.maxFinite,
          height: 360,
          child: SingleChildScrollView(
            child: SelectableText(
              md,
              style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace', height: 1.5),
            ),
          ),
        ),
        actions: [
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.appState,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(
            title: const Text('验收与整改闭环', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            actions: [
              if (_tab == 0)
                IconButton(
                  tooltip: '导入验收模板',
                  icon: const Icon(Icons.playlist_add_check_rounded),
                  onPressed: _showTemplateSheet,
                ),
            ],
          ),
          body: SketchPaperBackground(
            style: widget.appState.paperStyle,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                  child: Row(
                    children: [
                      for (final (i, label) in const [(0, '验收清单'), (1, '隐患闭环'), (2, '签收报告')])
                        Expanded(
                          child: Padding(
                            padding: EdgeInsets.only(right: i < 2 ? 6 : 0),
                            child: ChoiceChip(
                              label: SizedBox(
                                width: double.infinity,
                                child: Text(
                                  label,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: _tab == i ? Colors.white : SketchColors.ink,
                                  ),
                                ),
                              ),
                              selected: _tab == i,
                              selectedColor: SketchColors.inspect,
                              backgroundColor: SketchColors.surface,
                              showCheckmark: false,
                              onSelected: (_) => setState(() => _tab = i),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: switch (_tab) {
                    0 => _buildChecklistTab(),
                    1 => _buildDefectsTab(),
                    _ => _buildSignatureReportTab(),
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildChecklistTab() {
    final items = widget.appState.currentInspectionItems;
    final passed = items.where((e) => e.status == 'pass').length;
    final failed = items.where((e) => e.status == 'fail').length;
    final rate = items.isEmpty ? 0.0 : passed / items.length;

    final phases = <String, List<InspectionItem>>{};
    for (final item in items) {
      phases.putIfAbsent(item.phase, () => []).add(item);
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        SketchCard(
          accentStripeColor: SketchColors.inspect,
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              SketchProgressRing(
                progress: rate,
                size: 78,
                strokeWidth: 7.5,
                color: SketchColors.inspect,
                subtitle: '$passed/${items.length}',
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.appState.activeProject,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '通过 $passed 项 · 异常 $failed 项 · 待检 ${items.length - passed - failed} 项',
                      style: const TextStyle(fontSize: 11.5, color: SketchColors.muted),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            minimumSize: const Size(0, 30),
                          ),
                          onPressed: _showTemplateSheet,
                          icon: const Icon(Icons.library_add_check_outlined, size: 14),
                          label: const Text('模板', style: TextStyle(fontSize: 11.5)),
                        ),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: SketchColors.inspect,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            minimumSize: const Size(0, 30),
                          ),
                          onPressed: _showAddCheckDialog,
                          icon: const Icon(Icons.add, size: 14),
                          label: const Text('新增项', style: TextStyle(fontSize: 11.5)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (items.isEmpty)
          SketchCard(
            child: SketchEmptyState(
              icon: Icons.fact_check_outlined,
              color: SketchColors.inspect,
              fillColor: SketchColors.inspectSoft,
              message: '暂无检查项，可一键导入「机房布线 / 网络割接 / 安防监控」标准模板',
              action: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: SketchColors.inspect),
                onPressed: _showTemplateSheet,
                icon: const Icon(Icons.playlist_add_check_rounded, size: 16),
                label: const Text('选择标准模板'),
              ),
            ),
          )
        else
          for (final entry in phases.entries) ...[
            SketchSectionTitle(title: entry.key, color: SketchColors.inspect),
            for (final item in entry.value)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: SketchCard(
                  accentStripeColor: InspectionItem.statusColor(item.status),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          InkWell(
                            onTap: () => widget.appState.cycleInspectionStatus(item.id),
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: InspectionItem.statusColor(item.status).withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: InspectionItem.statusColor(item.status), width: 1.2),
                              ),
                              child: Text(
                                InspectionItem.statusLabel(item.status),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: InspectionItem.statusColor(item.status),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              item.title,
                              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                            ),
                          ),
                          IconButton(
                            tooltip: '删除',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.close, size: 17, color: SketchColors.muted),
                            onPressed: () => widget.appState.deleteInspectionItem(item.id),
                          ),
                        ],
                      ),
                      if (item.standard.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(item.standard, style: const TextStyle(fontSize: 11.5, color: SketchColors.muted)),
                      ],
                      if (item.status == 'fail') ...[
                        const SizedBox(height: 6),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            onPressed: () {
                              widget.appState.addDefect(
                                title: item.title,
                                locationTag: item.phase,
                                severity: 'high',
                                description: item.standard.isEmpty ? '验收核查不通过，待整改' : '未满足：${item.standard}',
                              );
                              _toast('已转为隐患整改单');
                            },
                            icon: const Icon(Icons.arrow_forward_rounded, size: 14, color: SketchColors.danger),
                            label: const Text('一键转整改单', style: TextStyle(fontSize: 11.5, color: SketchColors.danger)),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
          ],
      ],
    );
  }

  Widget _buildDefectsTab() {
    final all = widget.appState.currentDefects;
    final list = _defectStatusFilter == 'all'
        ? all
        : all.where((d) => d.status == _defectStatusFilter).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final (key, label) in const [
                      ('all', '全部'),
                      ('open', '待整改'),
                      ('in_progress', '整改中'),
                      ('verified', '已复验'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(
                            label,
                            style: TextStyle(fontSize: 11.5, color: _defectStatusFilter == key ? Colors.white : SketchColors.ink),
                          ),
                          selected: _defectStatusFilter == key,
                          selectedColor: SketchColors.ink,
                          showCheckmark: false,
                          onSelected: (_) => setState(() => _defectStatusFilter = key),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: SketchColors.danger,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: const Size(0, 34),
              ),
              onPressed: () => _showDefectEditor(),
              icon: const Icon(Icons.add, size: 15),
              label: const Text('报隐患', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (list.isEmpty)
          SketchCard(
            child: SketchEmptyState(
              icon: Icons.verified_outlined,
              color: SketchColors.photo,
              fillColor: SketchColors.photoSoft,
              message: '当前筛选下无隐患整改单，现场状态良好',
            ),
          )
        else
          for (final d in list)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: SketchCard(
                accentStripeColor: DefectTicket.severityColor(d.severity),
                onTap: () => _showDefectEditor(editing: d),
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        SketchPillBadge(
                          label: DefectTicket.severityLabel(d.severity),
                          color: DefectTicket.severityColor(d.severity),
                          fillColor: SketchColors.paper,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            d.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                    if (d.locationTag.isNotEmpty || d.assignee.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        [if (d.locationTag.isNotEmpty) d.locationTag, if (d.assignee.isNotEmpty) '责任人：${d.assignee}'].join(' · '),
                        style: const TextStyle(fontSize: 11.5, color: SketchColors.muted),
                      ),
                    ],
                    if (d.description.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(d.description, style: const TextStyle(fontSize: 12, color: SketchColors.ink, height: 1.45)),
                    ],
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        SketchPillBadge(
                          label: DefectTicket.statusLabel(d.status),
                          color: DefectTicket.statusColor(d.status),
                          fillColor: SketchColors.surfaceSoft,
                        ),
                        const Spacer(),
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            minimumSize: const Size(0, 30),
                          ),
                          onPressed: () => widget.appState.advanceDefectStatus(d.id),
                          child: Text(
                            d.status == 'open'
                                ? '开始整改'
                                : (d.status == 'in_progress' ? '标记已复验' : '重新开启'),
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildSignatureReportTab() {
    final savedSig = widget.appState.currentSignature;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        SketchSectionTitle(title: '现场手写签收板', color: SketchColors.inspect),
        SketchCard(
          accentStripeColor: SketchColors.inspect,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _signerNameCtrl,
                      decoration: const InputDecoration(labelText: '签收人姓名', hintText: '如 张总监'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  DropdownButton<String>(
                    value: _signerRole,
                    items: const [
                      DropdownMenuItem(value: '甲方代表', child: Text('甲方代表', style: TextStyle(fontSize: 12))),
                      DropdownMenuItem(value: '项目监理', child: Text('项目监理', style: TextStyle(fontSize: 12))),
                      DropdownMenuItem(value: '实施负责人', child: Text('实施负责人', style: TextStyle(fontSize: 12))),
                    ],
                    onChanged: (v) => setState(() => _signerRole = v ?? _signerRole),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                height: 150,
                decoration: BoxDecoration(
                  color: SketchColors.paper,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: SketchColors.stroke, width: 1.4),
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final size = Size(constraints.maxWidth, constraints.maxHeight);
                    return GestureDetector(
                      onPanStart: (details) {
                        final p = Offset(
                          (details.localPosition.dx / size.width).clamp(0.0, 1.0),
                          (details.localPosition.dy / size.height).clamp(0.0, 1.0),
                        );
                        setState(() {
                          _activeSigStroke = [p];
                          _sigStrokes.add(_activeSigStroke!);
                        });
                      },
                      onPanUpdate: (details) {
                        if (_activeSigStroke == null) return;
                        final p = Offset(
                          (details.localPosition.dx / size.width).clamp(0.0, 1.0),
                          (details.localPosition.dy / size.height).clamp(0.0, 1.0),
                        );
                        setState(() => _activeSigStroke!.add(p));
                      },
                      onPanEnd: (_) => _activeSigStroke = null,
                      child: CustomPaint(
                        painter: _SignaturePainter(
                          strokes: _sigStrokes.isNotEmpty
                              ? _sigStrokes
                              : (savedSig?.strokes
                                      .map((st) => st.map((pt) => Offset(pt[0], pt[1])).toList())
                                      .toList() ??
                                  const []),
                        ),
                        child: _sigStrokes.isEmpty && savedSig == null
                            ? const Center(
                                child: Text('在此手写签名', style: TextStyle(color: SketchColors.softLine, fontSize: 14, fontWeight: FontWeight.w600)),
                              )
                            : null,
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
              if (savedSig != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    '已存档签名：${savedSig.signerName}（${savedSig.signerRole}）· ${savedSig.signedAt}',
                    style: const TextStyle(fontSize: 11.5, color: SketchColors.photo, fontWeight: FontWeight.w600),
                  ),
                ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton.icon(
                    onPressed: _sigStrokes.isEmpty ? null : () => setState(() => _sigStrokes.removeLast()),
                    icon: const Icon(Icons.undo_rounded, size: 15),
                    label: const Text('撤销'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      setState(() => _sigStrokes.clear());
                      widget.appState.clearSignature();
                    },
                    icon: const Icon(Icons.cleaning_services_outlined, size: 15),
                    label: const Text('清空'),
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: SketchColors.inspect),
                    onPressed: () {
                      final toSave = _sigStrokes.isNotEmpty
                          ? _sigStrokes.map((s) => s.map((p) => [p.dx, p.dy]).toList()).toList()
                          : (savedSig?.strokes ?? []);
                      if (toSave.isEmpty) {
                        _toast('请先在上方区域手写签名');
                        return;
                      }
                      widget.appState.saveSignature(
                        signerName: _signerNameCtrl.text,
                        signerRole: _signerRole,
                        strokes: toSave,
                      );
                      setState(() => _sigStrokes.clear());
                      _toast('已保存电子签名');
                    },
                    icon: const Icon(Icons.check_rounded, size: 15),
                    label: const Text('保存签收'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        SketchSectionTitle(title: '一键交付报告工坊', color: SketchColors.vision),
        if (_busyReport) ...[
          const SketchLoadingBanner(label: '正在生成交付验收报告...', accentColor: SketchColors.vision, fillColor: SketchColors.visionSoft),
          const SizedBox(height: 10),
        ],
        SketchCard(
          accentStripeColor: SketchColors.vision,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '将当前项目的照片标签分布、图纸点位、机柜 U 位、验收清单、隐患闭环与手写签名 SVG 自动汇编为单文件报告。',
                style: TextStyle(fontSize: 12, color: SketchColors.muted, height: 1.5),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _previewMarkdownDialog,
                icon: const Icon(Icons.preview_outlined, size: 17),
                label: const Text('预览报告摘要'),
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: SketchColors.vision),
                onPressed: _busyReport ? null : _saveReportHtmlToFiles,
                icon: const Icon(Icons.html_rounded, size: 18),
                label: const Text('生成 HTML 报告并存入文件管理'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busyReport ? null : _shareMarkdownReport,
                icon: const Icon(Icons.share_outlined, size: 17),
                label: const Text('生成 Markdown 并分享'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busyReport ? null : _syncReportToDesktop,
                icon: const Icon(Icons.cast_connected_outlined, size: 17, color: SketchColors.lan),
                label: const Text('一键发送至 Windows 电脑大屏'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SignaturePainter extends CustomPainter {
  final List<List<Offset>> strokes;

  const _SignaturePainter({required this.strokes});

  @override
  void paint(Canvas canvas, Size size) {
    final basePaint = Paint()
      ..color = SketchColors.softLine
      ..strokeWidth = 1.2;
    canvas.drawLine(Offset(18, size.height * 0.78), Offset(size.width - 18, size.height * 0.78), basePaint);

    final inkPaint = Paint()
      ..color = SketchColors.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    for (final stroke in strokes) {
      if (stroke.length < 2) continue;
      final path = Path()..moveTo(stroke.first.dx * size.width, stroke.first.dy * size.height);
      for (int i = 1; i < stroke.length; i++) {
        path.lineTo(stroke[i].dx * size.width, stroke[i].dy * size.height);
      }
      canvas.drawPath(path, inkPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _SignaturePainter oldDelegate) => true;
}
