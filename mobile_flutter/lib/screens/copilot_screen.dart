import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/lan_service.dart';
import '../services/net_toolkit_service.dart';
import '../state/app_state.dart';
import '../theme/sketch_theme.dart';
import '../widgets/sketch_widgets.dart';
import 'inspection_screen.dart';

class _ChatEntry {
  final bool isUser;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _ChatEntry({
    required this.isUser,
    required this.text,
    this.actionLabel,
    this.onAction,
  });
}

/// Offline Field Copilot & 2027 Future Lab (小华助理 · Bottom Tab 3).
class CopilotScreen extends StatefulWidget {
  final AppState appState;

  const CopilotScreen({super.key, required this.appState});

  @override
  State<CopilotScreen> createState() => _CopilotScreenState();
}

class _CopilotScreenState extends State<CopilotScreen> {
  final LanService _lan = LanService();
  final TextEditingController _inputCtrl = TextEditingController();
  int _tab = 0; // 0: 离线助理, 1: 未来实验室
  final List<_ChatEntry> _messages = [];
  String? _ocrDemoResult;

  @override
  void initState() {
    super.initState();
    _messages.add(
      const _ChatEntry(
        isUser: false,
        text: '你好，我是小华离线现场助理。无需联网即可直接分析当前项目的验收进度、风险缺漏、施工日报，也能帮你从杂乱文本中提取 IP / VLAN / 待办。',
      ),
    );
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    super.dispose();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  void _ask(String prompt) {
    final clean = prompt.trim();
    if (clean.isEmpty) return;
    final st = widget.appState;
    final summary = st.projectHealthSummary();
    _ChatEntry reply;

    if (clean.contains('进度') || clean.contains('总结')) {
      reply = _ChatEntry(
        isUser: false,
        text: '【${st.activeProject}】当前综合就绪度 ${(summary.readinessScore * 100).round()}%：\n'
            '• 归档照片：${summary.photoCount} 张\n'
            '• 图纸点位：${summary.pinCount} 个（异常 ${summary.pinIssueCount}）\n'
            '• 机柜资产：${summary.rackUnitsCount} 台 / ${summary.rackTotalU}U / ${summary.rackTotalWatts.toStringAsFixed(0)}W\n'
            '• 验收通过：${summary.checklistPassed}/${summary.checklistTotal}\n'
            '• 未闭环隐患：${summary.openDefects} 项',
        actionLabel: '打开签收报告工坊',
        onAction: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => InspectionScreen(appState: st, initialTab: 2)),
        ),
      );
    } else if (clean.contains('缺漏') || clean.contains('风险') || clean.contains('隐患')) {
      final notes = <String>[];
      if (summary.highDefects > 0) notes.add('1. 有 ${summary.highDefects} 项紧急隐患尚未复验闭环。');
      if (summary.checklistFailed > 0) notes.add('2. 验收清单存在 ${summary.checklistFailed} 项不通过。');
      if (summary.pinIssueCount > 0) notes.add('3. 平面图纸上标注了 ${summary.pinIssueCount} 个异常点位。');
      if (!summary.signed) notes.add('4. 尚未采集甲方/监理电子签收。');
      if (summary.photoCount == 0) notes.add('5. 尚未归档现场实景照片。');
      reply = _ChatEntry(
        isUser: false,
        text: notes.isEmpty
            ? '未排查到明显交付缺漏，各项指标齐备，可以导出 HTML 交付报告。'
            : '排查到以下待补齐项：\n${notes.join('\n')}',
        actionLabel: '前往整改闭环',
        onAction: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => InspectionScreen(appState: st, initialTab: 1)),
        ),
      );
    } else if (clean.contains('日报')) {
      final report = '【施工日报 · ${st.activeProject}】\n'
          '1. 今日进展：累计归档照片 ${summary.photoCount} 张，图纸标点 ${summary.pinCount} 个，机柜上架 ${summary.rackUnitsCount} 台设备。\n'
          '2. 质量核查：验收项通过 ${summary.checklistPassed}/${summary.checklistTotal}，异常 ${summary.checklistFailed} 项。\n'
          '3. 待办与风险：未闭环隐患 ${summary.openDefects} 项（紧急 ${summary.highDefects} 项），待办 ${summary.pendingTodos} 条。\n'
          '4. 明日计划：优先闭环高危隐患并完成最终电子签收归档。';
      reply = _ChatEntry(
        isUser: false,
        text: report,
        actionLabel: '写入便签',
        onAction: () {
          st.addNote(title: '施工日报 · ${st.activeProject}', body: report);
          _toast('施工日报已存入便签');
        },
      );
    } else if (clean.contains('排障') || clean.contains('锦囊')) {
      reply = const _ChatEntry(
        isUser: false,
        text: '弱电现场快速排障清单：\n'
            '• 无法发现电脑终端：确认同 Wi-Fi/热点、关闭代理 TUN 模式、放行 Windows 防火墙 8765/8766/8767。\n'
            '• 监控无画面：检查 PoE 供电预算、554/RTSP 与 8000 端口、VLAN 互通。\n'
            '• 光口丢包：查 Rx 光衰（建议 -14dBm 以上）与 CRC 错包计数。',
      );
    } else {
      final extracted = NetToolkitService.parseFieldText(clean);
      if (!extracted.isEmpty) {
        final summaryText = extracted.toStructuredSummary();
        reply = _ChatEntry(
          isUser: false,
          text: '已为你离线提取结构化工程线索：\n$summaryText',
          actionLabel: '存为便签',
          onAction: () {
            st.addNote(title: '智能提取线索', body: summaryText);
            _toast('已保存提取结果至便签');
          },
        );
      } else {
        reply = _ChatEntry(
          isUser: false,
          text: '收到：「$clean」。\n你可以点选上方快捷指令（如“总结项目进度”“生成今日施工日报”），或直接粘贴一段含 IP、VLAN、MAC 或待办的现场文字让我帮你提取。',
        );
      }
    }

    setState(() {
      _messages.add(_ChatEntry(isUser: true, text: clean));
      _messages.add(reply);
      _inputCtrl.clear();
    });
  }

  void _runSimulatedNameplateOcr() {
    const sampleRaw = 'HUAWEI CloudEngine S5735-L24P4S-A-V2\nSN: 2102353XYZ10N9000128\nMAC: 4C1F-CC92-8A10\nIP: 10.10.10.18 / 24V / 370W PoE';
    widget.appState.addBlueprintPin(
      x: 0.62,
      y: 0.42,
      label: 'S5735-L24P4S (VLM识别)',
      category: 'switch',
      status: 'installed',
      ip: '10.10.10.18',
      note: '端侧 VLM 铭牌识别自动入库演示',
    );
    setState(() => _ocrDemoResult = sampleRaw);
    _toast('模拟识别完成：已自动写入 1 个图纸点位');
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: const Row(
              children: [
                SketchIconBadge(
                  icon: Icons.auto_awesome_outlined,
                  color: SketchColors.vision,
                  fillColor: SketchColors.visionSoft,
                  size: 40,
                  iconSize: 20,
                ),
                SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('小华助理', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                      Text('离线规则智能 · 2027 未来实验室', style: TextStyle(fontSize: 11.5, color: SketchColors.muted)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Row(
              children: [
                for (final (i, label) in const [(0, '离线现场助理'), (1, '2027 未来实验室')])
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(right: i == 0 ? 8 : 0),
                      child: ChoiceChip(
                        label: SizedBox(
                          width: double.infinity,
                          child: Text(
                            label,
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _tab == i ? Colors.white : SketchColors.ink),
                          ),
                        ),
                        selected: _tab == i,
                        selectedColor: SketchColors.vision,
                        backgroundColor: SketchColors.surface,
                        showCheckmark: false,
                        onSelected: (_) => setState(() => _tab = i),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(child: _tab == 0 ? _buildChatTab() : _buildFutureLabTab()),
        ],
      ),
    );
  }

  Widget _buildChatTab() {
    return Column(
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              for (final chip in const ['总结项目进度', '排查验收缺漏', '生成今日施工日报', '现场排障锦囊'])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ActionChip(
                    label: Text(chip, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
                    backgroundColor: SketchColors.visionSoft,
                    onPressed: () => _ask(chip),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            itemCount: _messages.length,
            itemBuilder: (_, i) {
              final m = _messages[i];
              return Align(
                alignment: m.isUser ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  constraints: const BoxConstraints(maxWidth: 300),
                  child: SketchCard(
                    color: m.isUser ? SketchColors.lanSoft : SketchColors.surface,
                    borderColor: m.isUser ? SketchColors.lan : SketchColors.stroke,
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SelectableText(m.text, style: const TextStyle(fontSize: 12.5, height: 1.5, color: SketchColors.ink)),
                        if (!m.isUser) ...[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              if (m.actionLabel != null && m.onAction != null)
                                OutlinedButton(
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    minimumSize: const Size(0, 26),
                                  ),
                                  onPressed: m.onAction,
                                  child: Text(m.actionLabel!, style: const TextStyle(fontSize: 11)),
                                ),
                              TextButton(
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  minimumSize: const Size(0, 26),
                                ),
                                onPressed: () async {
                                  await Clipboard.setData(ClipboardData(text: m.text));
                                  _toast('已复制回复');
                                },
                                child: const Text('复制', style: TextStyle(fontSize: 11)),
                              ),
                              if (widget.appState.activeLanDevice != null)
                                TextButton(
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    minimumSize: const Size(0, 26),
                                  ),
                                  onPressed: () async {
                                    try {
                                      await _lan.sendText(widget.appState.activeLanDevice!, sender: widget.appState.deviceName, text: m.text);
                                      _toast('已发送至电脑端');
                                    } catch (e) {
                                      _toast('发送失败：$e');
                                    }
                                  },
                                  child: const Text('发电脑', style: TextStyle(fontSize: 11)),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _inputCtrl,
                  textInputAction: TextInputAction.send,
                  onSubmitted: _ask,
                  decoration: const InputDecoration(
                    hintText: '输入指令或粘贴含 IP/VLAN 的现场文本...',
                    contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: SketchColors.vision,
                  minimumSize: const Size(52, 46),
                  padding: EdgeInsets.zero,
                ),
                onPressed: () => _ask(_inputCtrl.text),
                child: const Icon(Icons.send_rounded, size: 19),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFutureLabTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        SketchCard(
          accentStripeColor: SketchColors.vision,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  SketchPillBadge(label: '概念演示', color: SketchColors.vision, fillColor: SketchColors.visionSoft),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text('端侧 VLM 铭牌识别与自动标点', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                '未来版本将集成轻量级离线视觉模型：对准交换机/摄像头铭牌拍照，即可自动识别型号、SN、MAC、PoE 功率并直接写入树状标签、图纸点位和机柜 U 位图。',
                style: TextStyle(fontSize: 12, color: SketchColors.muted, height: 1.5),
              ),
              if (_ocrDemoResult != null) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: SketchColors.darkCanvas,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _ocrDemoResult!,
                    style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace', color: Color(0xFFF3ECE0), height: 1.45),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: SketchColors.vision),
                onPressed: _runSimulatedNameplateOcr,
                icon: const Icon(Icons.document_scanner_outlined, size: 17),
                label: const Text('模拟拍照识别设备铭牌'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        for (final (icon, color, fill, stage, title, desc) in const [
          (
            Icons.hub_rounded,
            SketchColors.lan,
            SketchColors.lanSoft,
            '2027 Q1',
            '多机局域网 Mesh 协同同步',
            '多名工程师在同一工地热点下无需外网与中心服务器，通过 CRDT 自动合并照片归档、点位状态与隐患整改单。',
          ),
          (
            Icons.layers_outlined,
            SketchColors.blueprint,
            SketchColors.blueprintSoft,
            '2027 Q2',
            '离线 CAD / DWG 矢量图层叠加',
            '直接解析轻量化 DXF/SVG 施工底图，按弱电、强电、消防、综合布线分层开关显示并支持测距估算线缆长度。',
          ),
          (
            Icons.mic_none_rounded,
            SketchColors.notes,
            SketchColors.notesSoft,
            '2027 Q3',
            '离线语音巡检与免手操作流',
            '在爬梯、机柜背面双手占用时，通过本地语音指令完成「拍照 + 打标签 + 报隐患」并自动转为结构化记录。',
          ),
          (
            Icons.shield_outlined,
            SketchColors.inspect,
            SketchColors.inspectSoft,
            '2027 Q4',
            '零知识加密归档与审计时间轴',
            '为甲方敏感网络拓扑与账号密码提供端到端加密保险箱，导出验收包时自动生成 SHA-256 校验清单。',
          ),
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: SketchCard(
              accentStripeColor: color,
              padding: const EdgeInsets.all(13),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SketchIconBadge(icon: icon, color: color, fillColor: fill, size: 40, iconSize: 20),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                            ),
                            SketchPillBadge(label: stage, color: color, fillColor: fill, monospace: true),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Text(desc, style: const TextStyle(fontSize: 11.5, color: SketchColors.muted, height: 1.48)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
