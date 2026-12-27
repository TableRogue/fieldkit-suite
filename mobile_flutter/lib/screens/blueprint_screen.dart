import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/vision_models.dart';
import '../services/file_storage_service.dart';
import '../state/app_state.dart';
import '../theme/sketch_theme.dart';
import '../widgets/sketch_widgets.dart';
import 'net_toolkit_screen.dart';

/// Spatial blueprint pinning + 12U/24U/42U rack elevation visualizer (Future Vision).
class BlueprintScreen extends StatefulWidget {
  final AppState appState;
  final int initialTab; // 0: 平面图, 1: 机柜

  const BlueprintScreen({
    super.key,
    required this.appState,
    this.initialTab = 0,
  });

  @override
  State<BlueprintScreen> createState() => _BlueprintScreenState();
}

class _BlueprintScreenState extends State<BlueprintScreen> {
  late int _tab = widget.initialTab;
  bool _placeMode = false;
  String _categoryFilter = 'all';
  int _rackCapacityU = 42;
  String? _selectedPinId;

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Future<void> _importCustomBlueprintImage() async {
    try {
      final picked = await FilePicker.pickFiles();
      if (picked.isEmpty || picked.first.path == null) return;
      final src = File(picked.first.path!);
      if (!await src.exists()) return;
      final copied = await FileStorageService.copyToManagedStorage(src, picked.first.name);
      widget.appState.setBlueprintCustomImage(copied.path, title: picked.first.name);
      _toast('已导入自定义平面图纸');
    } catch (e) {
      _toast('导入图纸失败：$e');
    }
  }

  Future<void> _showPinEditor({BlueprintPin? editing, double? newX, double? newY}) async {
    final bp = widget.appState.currentBlueprint;
    final labelCtrl = TextEditingController(text: editing?.label ?? '');
    final ipCtrl = TextEditingController(text: editing?.ip ?? '');
    final noteCtrl = TextEditingController(text: editing?.note ?? '');
    String category = editing?.category ?? 'camera';
    String status = editing?.status ?? 'planned';
    String? uplinkId = editing?.uplinkPinId;
    final linkedPhotos = List<String>.from(editing?.linkedPhotoIds ?? const []);

    final otherPins = bp.pins.where((p) => p.id != editing?.id).toList();
    final projectPhotos = widget.appState.currentProjectPhotos;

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
                        icon: Icons.place_outlined,
                        color: SketchColors.blueprint,
                        fillColor: SketchColors.blueprintSoft,
                        size: 34,
                        iconSize: 18,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          editing == null ? '新增图纸点位' : '编辑点位信息',
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (editing != null)
                        IconButton(
                          tooltip: '删除点位',
                          icon: const Icon(Icons.delete_outline, color: SketchColors.danger),
                          onPressed: () {
                            widget.appState.deleteBlueprintPin(editing.id);
                            Navigator.pop(ctx);
                            _toast('已删除点位');
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: labelCtrl,
                    decoration: const InputDecoration(labelText: '点位编号 / 名称', hintText: '如 CAM-01 入口半球'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: ipCtrl,
                    decoration: const InputDecoration(labelText: '管理 IP（选填）', hintText: '如 10.10.20.11'),
                  ),
                  const SizedBox(height: 10),
                  const Text('点位类别', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: SketchColors.muted)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final cat in BlueprintPin.allCategories)
                        ChoiceChip(
                          label: Text(
                            BlueprintPin.categoryShortLabel(cat),
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: category == cat ? Colors.white : SketchColors.ink,
                            ),
                          ),
                          selected: category == cat,
                          selectedColor: BlueprintPin.categoryColor(cat),
                          backgroundColor: SketchColors.paper,
                          showCheckmark: false,
                          onSelected: (_) => setModal(() => category = cat),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text('施工状态', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: SketchColors.muted)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final st in BlueprintPin.allStatuses)
                        ChoiceChip(
                          label: Text(
                            BlueprintPin.statusLabel(st),
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: status == st ? Colors.white : SketchColors.ink,
                            ),
                          ),
                          selected: status == st,
                          selectedColor: BlueprintPin.statusColor(st),
                          backgroundColor: SketchColors.paper,
                          showCheckmark: false,
                          onSelected: (_) => setModal(() => status = st),
                        ),
                    ],
                  ),
                  if (otherPins.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      initialValue: otherPins.any((p) => p.id == uplinkId) ? uplinkId : null,
                      decoration: const InputDecoration(labelText: '上联拓扑节点（绘制连线）'),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('无上联连线')),
                        for (final p in otherPins)
                          DropdownMenuItem<String?>(
                            value: p.id,
                            child: Text(p.label, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (v) => setModal(() => uplinkId = v),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    minLines: 2,
                    maxLines: 3,
                    decoration: const InputDecoration(labelText: '安装备注', hintText: '记录线缆长度、光衰或问题说明'),
                  ),
                  if (projectPhotos.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      '关联归档照片（已选 ${linkedPhotos.length} 张）',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: SketchColors.muted),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final p in projectPhotos.take(8))
                          FilterChip(
                            label: Text(
                              p.nonEmptyTags.isNotEmpty ? p.nonEmptyTags.last : p.timestamp,
                              style: const TextStyle(fontSize: 11),
                            ),
                            selected: linkedPhotos.contains(p.id),
                            onSelected: (sel) => setModal(() {
                              if (sel) {
                                if (!linkedPhotos.contains(p.id)) linkedPhotos.add(p.id);
                              } else {
                                linkedPhotos.remove(p.id);
                              }
                            }),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 14),
                  if (editing != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () {
                              widget.appState.addDefect(
                                title: '${editing.label} 现场异常',
                                locationTag: editing.label,
                                severity: 'high',
                                description: editing.note.isEmpty ? '由图纸点位一键转入整改闭环' : editing.note,
                                linkedPinId: editing.id,
                                linkedPhotoIds: editing.linkedPhotoIds,
                              );
                              Navigator.pop(ctx);
                              _toast('已生成整改单并关联该点位');
                            },
                            icon: const Icon(Icons.report_problem_outlined, size: 16, color: SketchColors.danger),
                            label: const Text('一键转隐患单'),
                          ),
                          if (editing.ip.isNotEmpty)
                            OutlinedButton.icon(
                              onPressed: () {
                                Navigator.pop(ctx);
                                Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => NetToolkitScreen(
                                      appState: widget.appState,
                                      initialTab: 0,
                                      prefillHost: editing.ip,
                                    ),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.radar_rounded, size: 16, color: SketchColors.toolkit),
                              label: const Text('TCP 探测'),
                            ),
                        ],
                      ),
                    ),
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: SketchColors.blueprint),
                    onPressed: () {
                      if (editing == null) {
                        widget.appState.addBlueprintPin(
                          x: newX ?? 0.5,
                          y: newY ?? 0.5,
                          label: labelCtrl.text,
                          category: category,
                          status: status,
                          ip: ipCtrl.text,
                          uplinkPinId: uplinkId,
                          note: noteCtrl.text,
                          linkedPhotoIds: linkedPhotos,
                        );
                        setState(() => _placeMode = false);
                        _toast('已添加点位');
                      } else {
                        widget.appState.updateBlueprintPin(
                          editing.id,
                          label: labelCtrl.text,
                          category: category,
                          status: status,
                          ip: ipCtrl.text,
                          uplinkPinId: uplinkId,
                          clearUplink: uplinkId == null,
                          note: noteCtrl.text,
                          linkedPhotoIds: linkedPhotos,
                        );
                        _toast('已更新点位');
                      }
                      Navigator.pop(ctx);
                    },
                    child: Text(editing == null ? '保存点位' : '保存修改'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    labelCtrl.dispose();
    ipCtrl.dispose();
    noteCtrl.dispose();
  }

  Future<void> _showRackUnitEditor({RackUnit? editing, int? defaultStartU}) async {
    final nameCtrl = TextEditingController(text: editing?.name ?? '');
    final ipCtrl = TextEditingController(text: editing?.ip ?? '');
    final vlanCtrl = TextEditingController(text: editing?.vlan ?? '');
    final powerCtrl = TextEditingController(text: (editing?.powerWatts ?? 65).toStringAsFixed(0));
    final portsUsedCtrl = TextEditingController(text: '${editing?.portsUsed ?? 8}');
    final portsTotalCtrl = TextEditingController(text: '${editing?.portsTotal ?? 24}');
    final noteCtrl = TextEditingController(text: editing?.note ?? '');
    int startU = (editing?.startU ?? defaultStartU ?? 20).clamp(1, _rackCapacityU);
    int heightU = editing?.heightU ?? 1;
    String category = editing?.category ?? 'switch';
    String status = editing?.status ?? 'ok';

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
                        icon: Icons.dns_outlined,
                        color: SketchColors.blueprint,
                        fillColor: SketchColors.blueprintSoft,
                        size: 34,
                        iconSize: 18,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          editing == null ? '上架机柜设备' : '编辑机柜设备',
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (editing != null)
                        IconButton(
                          tooltip: '下架删除',
                          icon: const Icon(Icons.delete_outline, color: SketchColors.danger),
                          onPressed: () {
                            widget.appState.deleteRackUnit(editing.id);
                            Navigator.pop(ctx);
                            _toast('已下架设备');
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: '设备型号 / 名称', hintText: '如 S5735 PoE 交换机'),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          initialValue: startU,
                          decoration: const InputDecoration(labelText: '起始 U 位'),
                          items: [
                            for (int u = _rackCapacityU; u >= 1; u--)
                              DropdownMenuItem(value: u, child: Text('${u}U')),
                          ],
                          onChanged: (v) => setModal(() => startU = v ?? startU),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          initialValue: heightU,
                          decoration: const InputDecoration(labelText: '占用高度'),
                          items: [
                            for (final h in [1, 2, 3, 4, 6])
                              DropdownMenuItem(value: h, child: Text('${h}U')),
                          ],
                          onChanged: (v) => setModal(() => heightU = v ?? heightU),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final cat in RackUnit.allCategories)
                        ChoiceChip(
                          label: Text(
                            RackUnit.categoryLabel(cat),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: category == cat ? Colors.white : SketchColors.ink,
                            ),
                          ),
                          selected: category == cat,
                          selectedColor: RackUnit.categoryColor(cat),
                          backgroundColor: SketchColors.paper,
                          showCheckmark: false,
                          onSelected: (_) => setModal(() => category = cat),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: ipCtrl,
                          decoration: const InputDecoration(labelText: '管理 IP'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: vlanCtrl,
                          decoration: const InputDecoration(labelText: 'VLAN'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: powerCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: '功耗 (W)'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: portsUsedCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: '已用端口'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: portsTotalCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: '总端口'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final (st, label, color) in const [
                        ('ok', '运行正常', SketchColors.photo),
                        ('warn', '告警待查', SketchColors.warning),
                        ('planned', '待上架', SketchColors.muted),
                      ])
                        ChoiceChip(
                          label: Text(label, style: TextStyle(fontSize: 11.5, color: status == st ? Colors.white : SketchColors.ink)),
                          selected: status == st,
                          selectedColor: color,
                          showCheckmark: false,
                          onSelected: (_) => setModal(() => status = st),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(labelText: '备注'),
                  ),
                  const SizedBox(height: 14),
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: SketchColors.blueprint),
                    onPressed: () {
                      final watts = double.tryParse(powerCtrl.text.trim()) ?? 0;
                      final pUsed = int.tryParse(portsUsedCtrl.text.trim()) ?? 0;
                      final pTotal = int.tryParse(portsTotalCtrl.text.trim()) ?? 0;
                      if (editing == null) {
                        widget.appState.addRackUnit(
                          startU: startU,
                          heightU: heightU,
                          name: nameCtrl.text,
                          category: category,
                          ip: ipCtrl.text,
                          vlan: vlanCtrl.text,
                          powerWatts: watts,
                          portsUsed: pUsed,
                          portsTotal: pTotal,
                          status: status,
                          note: noteCtrl.text,
                        );
                        _toast('已上架设备');
                      } else {
                        widget.appState.updateRackUnit(
                          editing.id,
                          startU: startU,
                          heightU: heightU,
                          name: nameCtrl.text,
                          category: category,
                          ip: ipCtrl.text,
                          vlan: vlanCtrl.text,
                          powerWatts: watts,
                          portsUsed: pUsed,
                          portsTotal: pTotal,
                          status: status,
                          note: noteCtrl.text,
                        );
                        _toast('已更新设备');
                      }
                      Navigator.pop(ctx);
                    },
                    child: Text(editing == null ? '确认上架' : '保存修改'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    nameCtrl.dispose();
    ipCtrl.dispose();
    vlanCtrl.dispose();
    powerCtrl.dispose();
    portsUsedCtrl.dispose();
    portsTotalCtrl.dispose();
    noteCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.appState,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(
            title: const Text('图纸点位与机柜', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            actions: [
              if (_tab == 0)
                IconButton(
                  tooltip: '导入自定义平面图',
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  onPressed: _importCustomBlueprintImage,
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
                      Expanded(
                        child: _TabSegment(
                          label: '平面图纸标点',
                          icon: Icons.map_outlined,
                          selected: _tab == 0,
                          color: SketchColors.blueprint,
                          softColor: SketchColors.blueprintSoft,
                          onTap: () => setState(() => _tab = 0),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _TabSegment(
                          label: '机柜 U 位图',
                          icon: Icons.dns_outlined,
                          selected: _tab == 1,
                          color: SketchColors.blueprint,
                          softColor: SketchColors.blueprintSoft,
                          onTap: () => setState(() => _tab = 1),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: _tab == 0 ? _buildBlueprintTab() : _buildRackTab(),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildBlueprintTab() {
    final bp = widget.appState.currentBlueprint;
    final filteredPins = _categoryFilter == 'all'
        ? bp.pins
        : bp.pins.where((p) => p.category == _categoryFilter).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        // Template switcher & place-pin toggle
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final (key, label) in const [
                ('server_room', '核心机房'),
                ('office_floor', '办公标准层'),
                ('campus_yard', '园区周界'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(
                      label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: bp.templateType == key ? Colors.white : SketchColors.ink,
                      ),
                    ),
                    selected: bp.templateType == key,
                    selectedColor: SketchColors.blueprint,
                    backgroundColor: SketchColors.surface,
                    showCheckmark: false,
                    onSelected: (_) => widget.appState.setBlueprintTemplate(key),
                  ),
                ),
              ActionChip(
                avatar: const Icon(Icons.upload_file_outlined, size: 15, color: SketchColors.blueprint),
                label: const Text('导入图纸', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                backgroundColor: SketchColors.surface,
                onPressed: _importCustomBlueprintImage,
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        // Interactive Blueprint Canvas Card
        SketchCard(
          accentStripeColor: SketchColors.blueprint,
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      bp.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                  const SizedBox(width: 6),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: _placeMode ? SketchColors.notes : SketchColors.blueprint,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      minimumSize: const Size(0, 32),
                    ),
                    onPressed: () {
                      setState(() => _placeMode = !_placeMode);
                      if (_placeMode) _toast('请轻点图纸任意位置放置新点位');
                    },
                    icon: Icon(_placeMode ? Icons.touch_app : Icons.add_location_alt_outlined, size: 15),
                    label: Text(_placeMode ? '取消标点' : '添加点位', style: const TextStyle(fontSize: 11.5)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              AspectRatio(
                aspectRatio: 1.35,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFFF6F1E6),
                      border: Border.all(
                        color: _placeMode ? SketchColors.notes : SketchColors.stroke,
                        width: _placeMode ? 2.0 : 1.3,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final w = constraints.maxWidth;
                        final h = constraints.maxHeight;
                        return InteractiveViewer(
                          minScale: 1.0,
                          maxScale: 3.5,
                          child: GestureDetector(
                            onTapUp: (details) {
                              if (!_placeMode) return;
                              final nx = (details.localPosition.dx / w).clamp(0.05, 0.95);
                              final ny = (details.localPosition.dy / h).clamp(0.05, 0.95);
                              _showPinEditor(newX: nx, newY: ny);
                            },
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (bp.templateType == 'custom_image' &&
                                    bp.customImagePath != null &&
                                    File(bp.customImagePath!).existsSync())
                                  Image.file(File(bp.customImagePath!), fit: BoxFit.contain)
                                else
                                  CustomPaint(
                                    painter: _BlueprintFloorPainter(
                                      templateType: bp.templateType,
                                      pins: filteredPins,
                                    ),
                                  ),
                                // Custom overlay for uplink edges when custom image is active
                                if (bp.templateType == 'custom_image')
                                  CustomPaint(
                                    painter: _BlueprintEdgesOnlyPainter(pins: filteredPins),
                                  ),
                                // Interactive pins
                                for (final pin in filteredPins)
                                  Positioned(
                                    left: (pin.x * w - 16).clamp(0.0, w - 32),
                                    top: (pin.y * h - 16).clamp(0.0, h - 32),
                                    child: GestureDetector(
                                      onTap: () {
                                        setState(() => _selectedPinId = pin.id);
                                        _showPinEditor(editing: pin);
                                      },
                                      child: Container(
                                        width: 32,
                                        height: 32,
                                        decoration: BoxDecoration(
                                          color: BlueprintPin.categoryColor(pin.category),
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: _selectedPinId == pin.id ? SketchColors.ink : Colors.white,
                                            width: _selectedPinId == pin.id ? 2.4 : 1.8,
                                          ),
                                          boxShadow: const [
                                            BoxShadow(color: SketchColors.shadow, offset: Offset(1, 2), blurRadius: 2),
                                          ],
                                        ),
                                        child: Icon(
                                          BlueprintPin.categoryIcon(pin.category),
                                          color: Colors.white,
                                          size: 16,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _placeMode ? '标点模式已开启：轻点图纸空白处即可新增点位' : '提示：双指可缩放平移图纸，点击圆点编辑详情或转隐患单',
                style: TextStyle(
                  fontSize: 11,
                  color: _placeMode ? SketchColors.notes : SketchColors.muted,
                  fontWeight: _placeMode ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Category filter chips
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text('全部 (${bp.pins.length})', style: const TextStyle(fontSize: 11.5)),
                  selected: _categoryFilter == 'all',
                  selectedColor: SketchColors.ink,
                  labelStyle: TextStyle(color: _categoryFilter == 'all' ? Colors.white : SketchColors.ink),
                  showCheckmark: false,
                  onSelected: (_) => setState(() => _categoryFilter = 'all'),
                ),
              ),
              for (final cat in BlueprintPin.allCategories)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(
                      '${BlueprintPin.categoryShortLabel(cat)} (${bp.pins.where((p) => p.category == cat).length})',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: _categoryFilter == cat ? Colors.white : SketchColors.ink,
                      ),
                    ),
                    selected: _categoryFilter == cat,
                    selectedColor: BlueprintPin.categoryColor(cat),
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _categoryFilter = cat),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        SketchSectionTitle(title: '点位台账', color: SketchColors.blueprint),
        if (filteredPins.isEmpty)
          SketchCard(
            padding: const EdgeInsets.all(18),
            child: SketchEmptyState(
              icon: Icons.add_location_alt_outlined,
              color: SketchColors.blueprint,
              fillColor: SketchColors.blueprintSoft,
              message: '当前暂无点位，点击上方「添加点位」并在图纸上轻点放置',
            ),
          )
        else
          for (final pin in filteredPins)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SketchCard(
                accentStripeColor: BlueprintPin.categoryColor(pin.category),
                onTap: () => _showPinEditor(editing: pin),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(
                  children: [
                    SketchIconBadge(
                      icon: BlueprintPin.categoryIcon(pin.category),
                      color: BlueprintPin.categoryColor(pin.category),
                      fillColor: SketchColors.surfaceSoft,
                      size: 36,
                      iconSize: 18,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            pin.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${pin.ip.isNotEmpty ? "${pin.ip} · " : ""}${pin.note.isEmpty ? "点击编辑备注或关联照片" : pin.note}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5, color: SketchColors.muted),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    SketchPillBadge(
                      label: BlueprintPin.statusLabel(pin.status),
                      color: BlueprintPin.statusColor(pin.status),
                      fillColor: SketchColors.paper,
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildRackTab() {
    final units = widget.appState.currentRackUnits;
    final usedU = units.fold<int>(0, (sum, r) => sum + r.heightU);
    final totalWatts = units.fold<double>(0.0, (sum, r) => sum + r.powerWatts);
    final usedPorts = units.fold<int>(0, (sum, r) => sum + r.portsUsed);
    final totalPorts = units.fold<int>(0, (sum, r) => sum + r.portsTotal);

    // Map occupied U slots -> RackUnit
    final slotOwner = <int, RackUnit>{};
    for (final u in units) {
      for (int s = u.startU; s <= u.endU; s++) {
        slotOwner[s] = u;
      }
    }

    final rows = <Widget>[];
    int cursor = _rackCapacityU;
    while (cursor >= 1) {
      final owner = slotOwner[cursor];
      if (owner != null && owner.endU == cursor) {
        final span = owner.heightU.clamp(1, cursor);
        final color = RackUnit.categoryColor(owner.category);
        rows.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: InkWell(
              onTap: () => _showRackUnitEditor(editing: owner),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                constraints: BoxConstraints(
                  minHeight: (span * 28.0 + (span - 1) * 3.0).clamp(42.0, 124.0),
                ),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: owner.status == 'warn' ? SketchColors.warning : color,
                    width: 1.5,
                  ),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                child: Row(
                  children: [
                    SizedBox(
                      width: 44,
                      child: Text(
                        span > 1 ? '${owner.endU}-${owner.startU}U' : '${owner.startU}U',
                        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, fontFamily: 'monospace', color: color),
                      ),
                    ),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            owner.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: SketchColors.ink),
                          ),
                          if (owner.ip.isNotEmpty || owner.portsTotal > 0)
                            Text(
                              [
                                if (owner.ip.isNotEmpty) owner.ip,
                                if (owner.portsTotal > 0) '${owner.portsUsed}/${owner.portsTotal}口',
                                '${owner.powerWatts.toStringAsFixed(0)}W',
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 10, color: SketchColors.muted, fontFamily: 'monospace'),
                            ),
                        ],
                      ),
                    ),
                    if (owner.status == 'warn')
                      const Icon(Icons.warning_amber_rounded, size: 16, color: SketchColors.warning),
                  ],
                ),
              ),
            ),
          ),
        );
        cursor -= span;
      } else {
        final slotU = cursor;
        rows.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: InkWell(
              onTap: () => _showRackUnitEditor(defaultStartU: slotU),
              child: Container(
                height: 20,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: SketchColors.paper,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: SketchColors.softLine, width: 0.9),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 44,
                      child: Text(
                        '${slotU}U',
                        style: const TextStyle(fontSize: 9.5, fontFamily: 'monospace', color: SketchColors.muted),
                      ),
                    ),
                    const Text('空槽位（点击上架）', style: TextStyle(fontSize: 9.5, color: SketchColors.softLine)),
                  ],
                ),
              ),
            ),
          ),
        );
        cursor -= 1;
      }
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        SketchCard(
          accentStripeColor: SketchColors.blueprint,
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text('A01 弱电总柜 · 正面立面', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                  ),
                  for (final cap in const [12, 24, 42])
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: ChoiceChip(
                        label: Text(
                          '${cap}U',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: _rackCapacityU == cap ? Colors.white : SketchColors.ink,
                          ),
                        ),
                        selected: _rackCapacityU == cap,
                        selectedColor: SketchColors.blueprint,
                        showCheckmark: false,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() => _rackCapacityU = cap),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  SketchPillBadge(label: '占用 $usedU/${_rackCapacityU}U', color: SketchColors.blueprint, fillColor: SketchColors.blueprintSoft, monospace: true),
                  SketchPillBadge(label: '功耗 ${totalWatts.toStringAsFixed(0)}W', color: SketchColors.toolkit, fillColor: SketchColors.toolkitSoft, monospace: true),
                  SketchPillBadge(label: '端口 $usedPorts/$totalPorts', color: SketchColors.lan, fillColor: SketchColors.lanSoft, monospace: true),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: SketchColors.blueprint),
                      onPressed: () => _showRackUnitEditor(),
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('上架设备'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final lines = units.map((u) => '${u.startU}U-${u.endU}U | ${u.name} | ${u.ip} | ${u.powerWatts.toStringAsFixed(0)}W').join('\n');
                      await Clipboard.setData(ClipboardData(text: lines.isEmpty ? '暂无机柜设备' : lines));
                      _toast('已复制机柜清单文本');
                    },
                    icon: const Icon(Icons.copy_outlined, size: 16),
                    label: const Text('复制清单'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SketchCard(
          color: SketchColors.surfaceSoft,
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        ),
      ],
    );
  }
}

class _TabSegment extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final Color color;
  final Color softColor;
  final VoidCallback onTap;

  const _TabSegment({
    required this.label,
    required this.icon,
    required this.selected,
    required this.color,
    required this.softColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? color : SketchColors.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: selected ? color : SketchColors.stroke, width: 1.4),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: selected ? Colors.white : color),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: selected ? Colors.white : SketchColors.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BlueprintFloorPainter extends CustomPainter {
  final String templateType;
  final List<BlueprintPin> pins;

  const _BlueprintFloorPainter({required this.templateType, required this.pins});

  @override
  void paint(Canvas canvas, Size size) {
    // Background blueprint grid
    final gridPaint = Paint()
      ..color = SketchColors.blueprint.withValues(alpha: 0.12)
      ..strokeWidth = 0.8;
    for (double x = 0; x < size.width; x += 22) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }
    for (double y = 0; y < size.height; y += 22) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final wallPaint = Paint()
      ..color = SketchColors.stroke
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;

    final zonePaint = Paint()
      ..color = SketchColors.surface.withValues(alpha: 0.72)
      ..style = PaintingStyle.fill;

    final outer = Rect.fromLTWH(size.width * 0.06, size.height * 0.08, size.width * 0.88, size.height * 0.84);
    canvas.drawRect(outer, zonePaint);
    canvas.drawRect(outer, wallPaint);

    if (templateType == 'server_room') {
      // Server racks row & air conditioning zones
      final rackPaint = Paint()
        ..color = SketchColors.blueprintSoft
        ..style = PaintingStyle.fill;
      for (int i = 0; i < 4; i++) {
        final r = Rect.fromLTWH(size.width * (0.28 + i * 0.115), size.height * 0.36, size.width * 0.09, size.height * 0.18);
        canvas.drawRect(r, rackPaint);
        canvas.drawRect(r, Paint()..color = SketchColors.blueprint..style = PaintingStyle.stroke..strokeWidth = 1.2);
      }
      _drawLabel(canvas, '主入口 / 门禁', Offset(size.width * 0.10, size.height * 0.11));
      _drawLabel(canvas, '核心机柜列 (A01-A04)', Offset(size.width * 0.30, size.height * 0.56));
      _drawLabel(canvas, 'ODF / 强电隔离区', Offset(size.width * 0.10, size.height * 0.82));
      _drawLabel(canvas, '精密空调区', Offset(size.width * 0.68, size.height * 0.82));
    } else if (templateType == 'office_floor') {
      canvas.drawLine(Offset(size.width * 0.38, size.height * 0.08), Offset(size.width * 0.38, size.height * 0.92), wallPaint);
      canvas.drawLine(Offset(size.width * 0.06, size.height * 0.50), Offset(size.width * 0.94, size.height * 0.50), wallPaint);
      _drawLabel(canvas, '会议室 A', Offset(size.width * 0.12, size.height * 0.14));
      _drawLabel(canvas, '开放办公工位区', Offset(size.width * 0.44, size.height * 0.14));
      _drawLabel(canvas, '弱电井', Offset(size.width * 0.12, size.height * 0.56));
      _drawLabel(canvas, '研发实验室', Offset(size.width * 0.44, size.height * 0.56));
    } else {
      final bldg1 = Rect.fromLTWH(size.width * 0.14, size.height * 0.18, size.width * 0.28, size.height * 0.32);
      final bldg2 = Rect.fromLTWH(size.width * 0.58, size.height * 0.26, size.width * 0.28, size.height * 0.44);
      canvas.drawRect(bldg1, Paint()..color = SketchColors.photoSoft);
      canvas.drawRect(bldg1, wallPaint);
      canvas.drawRect(bldg2, Paint()..color = SketchColors.lanSoft);
      canvas.drawRect(bldg2, wallPaint);
      _drawLabel(canvas, 'A栋数据中心', Offset(size.width * 0.16, size.height * 0.22));
      _drawLabel(canvas, 'B栋研发楼', Offset(size.width * 0.62, size.height * 0.30));
      _drawLabel(canvas, '园区南门岗亭', Offset(size.width * 0.36, size.height * 0.80));
    }

    _drawUplinkEdges(canvas, size, pins);
  }

  void _drawLabel(Canvas canvas, String text, Offset pos) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: SketchColors.muted.withValues(alpha: 0.9)),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, pos);
  }

  @override
  bool shouldRepaint(covariant _BlueprintFloorPainter oldDelegate) =>
      oldDelegate.templateType != templateType || oldDelegate.pins != pins;
}

class _BlueprintEdgesOnlyPainter extends CustomPainter {
  final List<BlueprintPin> pins;

  const _BlueprintEdgesOnlyPainter({required this.pins});

  @override
  void paint(Canvas canvas, Size size) => _drawUplinkEdges(canvas, size, pins);

  @override
  bool shouldRepaint(covariant _BlueprintEdgesOnlyPainter oldDelegate) => oldDelegate.pins != pins;
}

void _drawUplinkEdges(Canvas canvas, Size size, List<BlueprintPin> pins) {
  final byId = {for (final p in pins) p.id: p};
  final edgePaint = Paint()
    ..color = SketchColors.blueprint.withValues(alpha: 0.68)
    ..strokeWidth = 1.6;
  for (final pin in pins) {
    if (pin.uplinkPinId == null) continue;
    final parent = byId[pin.uplinkPinId];
    if (parent == null) continue;
    final p1 = Offset(pin.x * size.width, pin.y * size.height);
    final p2 = Offset(parent.x * size.width, parent.y * size.height);
    final delta = p2 - p1;
    final dist = delta.distance;
    if (dist < 4) continue;
    final dir = delta / dist;
    double traveled = 0;
    while (traveled < dist) {
      final end = (traveled + 6).clamp(0.0, dist);
      canvas.drawLine(p1 + dir * traveled, p1 + dir * end, edgePaint);
      traveled += 11;
    }
  }
}
