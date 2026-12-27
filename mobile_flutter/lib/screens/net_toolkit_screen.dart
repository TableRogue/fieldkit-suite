import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/lan_service.dart';
import '../services/net_toolkit_service.dart';
import '../state/app_state.dart';
import '../theme/sketch_theme.dart';
import '../widgets/sketch_widgets.dart';

/// Offline weak-current & network field engineering toolkit (Future Vision).
class NetToolkitScreen extends StatefulWidget {
  final AppState appState;
  final int initialTab; // 0: 探测, 1: 子网, 2: 速算, 3: 配置
  final String? prefillHost;

  const NetToolkitScreen({
    super.key,
    required this.appState,
    this.initialTab = 0,
    this.prefillHost,
  });

  @override
  State<NetToolkitScreen> createState() => _NetToolkitScreenState();
}

class _NetToolkitScreenState extends State<NetToolkitScreen> {
  final LanService _lan = LanService();
  late int _tab = widget.initialTab;

  // Tab 0: TCP Probe
  late final TextEditingController _hostCtrl = TextEditingController(
    text: widget.prefillHost ?? widget.appState.activeLanDevice?.ip ?? '127.0.0.1',
  );
  final TextEditingController _customPortCtrl = TextEditingController();
  final Set<int> _selectedPorts = {22, 80, 443, 554, 8000, 8765};
  bool _probing = false;
  bool _scanning = false;
  List<PortProbeResult> _probeResults = [];
  List<HostProbeSummary> _scanResults = [];

  // Tab 1: Subnet Calculator
  final TextEditingController _subnetIpCtrl = TextEditingController(text: '10.10.20.11');
  double _prefix = 24;
  int _splitTarget = 26;

  // Tab 2: PoE & CCTV Storage Calc
  double _afCount = 4;
  double _atCount = 4;
  double _btCount = 0;
  double _switchWatts = 240;
  double _camCount = 16;
  double _bitrateMbps = 4;
  double _recordDays = 30;
  bool _includeAudio = true;

  // Tab 3: CLI Snippets
  String _vendor = 'huawei';
  String _template = 'vlan_batch';
  final TextEditingController _vlansCtrl = TextEditingController(text: '10 20 30');
  final TextEditingController _ifaceCtrl = TextEditingController(text: 'GigabitEthernet0/0/1');
  final TextEditingController _netCtrl = TextEditingController(text: '192.168.10.0');
  final TextEditingController _gwCtrl = TextEditingController(text: '192.168.10.1');
  final TextEditingController _userCtrl = TextEditingController(text: 'ops_admin');
  final TextEditingController _nhCtrl = TextEditingController(text: '10.0.0.254');

  @override
  void dispose() {
    _hostCtrl.dispose();
    _customPortCtrl.dispose();
    _subnetIpCtrl.dispose();
    _vlansCtrl.dispose();
    _ifaceCtrl.dispose();
    _netCtrl.dispose();
    _gwCtrl.dispose();
    _userCtrl.dispose();
    _nhCtrl.dispose();
    super.dispose();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Future<void> _runPortProbe() async {
    final host = _hostCtrl.text.trim();
    if (host.isEmpty) {
      _toast('请输入目标 IP 或主机名');
      return;
    }
    final ports = List<int>.from(_selectedPorts);
    final custom = int.tryParse(_customPortCtrl.text.trim());
    if (custom != null && custom > 0 && custom <= 65535 && !ports.contains(custom)) {
      ports.add(custom);
    }
    setState(() {
      _probing = true;
      _probeResults = [];
    });
    try {
      final res = await NetToolkitService.probePorts(host, ports, timeout: const Duration(milliseconds: 900));
      if (mounted) setState(() => _probeResults = res);
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  Future<void> _runMiniSubnetScan() async {
    final host = _hostCtrl.text.trim();
    setState(() {
      _scanning = true;
      _scanResults = [];
    });
    try {
      final found = await NetToolkitService.quickScanSubnet(host, port: 80, startHost: 1, endHost: 24);
      if (mounted) setState(() => _scanResults = found);
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _sendToLan(String text) async {
    final dev = widget.appState.activeLanDevice;
    if (dev == null) {
      _toast('请先在「局域网传输」连接电脑端');
      return;
    }
    try {
      await _lan.sendText(dev, sender: widget.appState.deviceName, text: text);
      _toast('已发送至 ${dev.name}');
    } catch (e) {
      _toast('发送失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('弱电与网络工具箱', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
      ),
      body: SketchPaperBackground(
        style: widget.appState.paperStyle,
        child: Column(
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: Row(
                children: [
                  for (final (i, label, icon) in const [
                    (0, '端口探测', Icons.radar_rounded),
                    (1, '子网规划', Icons.grid_4x4_rounded),
                    (2, '弱电速算', Icons.calculate_outlined),
                    (3, '配置锦囊', Icons.terminal_rounded),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        avatar: Icon(icon, size: 15, color: _tab == i ? Colors.white : SketchColors.toolkit),
                        label: Text(
                          label,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: _tab == i ? Colors.white : SketchColors.ink,
                          ),
                        ),
                        selected: _tab == i,
                        selectedColor: SketchColors.toolkit,
                        backgroundColor: SketchColors.surface,
                        showCheckmark: false,
                        onSelected: (_) => setState(() => _tab = i),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: switch (_tab) {
                0 => _buildProbeTab(),
                1 => _buildSubnetTab(),
                2 => _buildCalcTab(),
                _ => _buildCliTab(),
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProbeTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        SketchCard(
          accentStripeColor: SketchColors.toolkit,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _hostCtrl,
                decoration: const InputDecoration(
                  labelText: '目标 IP / 主机',
                  hintText: '如 192.168.1.1 或 127.0.0.1',
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ActionChip(
                    label: const Text('本机 127.0.0.1', style: TextStyle(fontSize: 11)),
                    onPressed: () => setState(() => _hostCtrl.text = '127.0.0.1'),
                  ),
                  if (widget.appState.activeLanDevice != null)
                    ActionChip(
                      label: Text('电脑端 ${widget.appState.activeLanDevice!.ip}', style: const TextStyle(fontSize: 11)),
                      onPressed: () => setState(() => _hostCtrl.text = widget.appState.activeLanDevice!.ip),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              const Text('常用端口', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: SketchColors.muted)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final port in const [22, 80, 443, 554, 3389, 8000, 8765])
                    FilterChip(
                      label: Text('$port', style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace')),
                      selected: _selectedPorts.contains(port),
                      onSelected: (sel) => setState(() {
                        if (sel) {
                          _selectedPorts.add(port);
                        } else {
                          _selectedPorts.remove(port);
                        }
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _customPortCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '追加自定义端口（选填）', hintText: '1 ~ 65535'),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: SketchColors.toolkit),
                      onPressed: _probing ? null : _runPortProbe,
                      icon: const Icon(Icons.radar_rounded, size: 17),
                      label: const Text('开始 TCP 探测'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: _scanning ? null : _runMiniSubnetScan,
                    child: const Text('扫网段 .1-.24'),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (_probing || _scanning) ...[
          const SizedBox(height: 12),
          SketchLoadingBanner(
            label: _probing ? '正在并发探测 TCP 端口与 RTT 时延...' : '正在快速扫描同网段 HTTP 80 端口...',
            accentColor: SketchColors.toolkit,
            fillColor: SketchColors.toolkitSoft,
          ),
        ],
        if (_probeResults.isNotEmpty) ...[
          const SizedBox(height: 14),
          SketchSectionTitle(title: '端口探测结果', color: SketchColors.toolkit),
          for (final r in _probeResults)
            Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: SketchCard(
                accentStripeColor: r.open ? SketchColors.photo : SketchColors.softLine,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                child: Row(
                  children: [
                    Text(
                      '${r.port}',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        fontFamily: 'monospace',
                        color: r.open ? SketchColors.photo : SketchColors.muted,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        r.serviceHint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                    ),
                    SketchPillBadge(
                      label: r.open ? '开放 ${r.latencyMs ?? 0}ms' : (r.error ?? '关闭'),
                      color: r.open ? SketchColors.photo : SketchColors.muted,
                      fillColor: r.open ? SketchColors.photoSoft : SketchColors.paper,
                      monospace: r.open,
                    ),
                  ],
                ),
              ),
            ),
        ],
        if (_scanResults.isNotEmpty) ...[
          const SizedBox(height: 14),
          SketchSectionTitle(title: '在线主机 (.1-.24 · TCP 80)', color: SketchColors.lan),
          for (final h in _scanResults)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: SketchCard(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  children: [
                    Text(h.host, style: const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w700)),
                    const Spacer(),
                    SketchPillBadge(label: '${h.latencyMs}ms', color: SketchColors.photo, fillColor: SketchColors.photoSoft, monospace: true),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildSubnetTab() {
    final p = _prefix.round();
    final res = NetToolkitService.calculateSubnet(_subnetIpCtrl.text, p);
    final splitChildren = (res != null && p < _splitTarget)
        ? NetToolkitService.splitSubnet(res.network, p, _splitTarget)
        : const <SubnetResult>[];

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        SketchCard(
          accentStripeColor: SketchColors.toolkit,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _subnetIpCtrl,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: 'IPv4 地址', hintText: '如 10.10.20.11'),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  const Text('CIDR 前缀', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                  const Spacer(),
                  SketchPillBadge(label: '/$p', color: SketchColors.toolkit, fillColor: SketchColors.toolkitSoft, monospace: true),
                ],
              ),
              Slider(
                value: _prefix,
                min: 8,
                max: 32,
                divisions: 24,
                activeColor: SketchColors.toolkit,
                onChanged: (v) => setState(() {
                  _prefix = v;
                  if (_splitTarget <= v.round()) _splitTarget = (v.round() + 1).clamp(9, 32);
                }),
              ),
              if (res == null)
                const Text('请输入合法 IPv4 地址（如 192.168.10.1）', style: TextStyle(color: SketchColors.danger, fontSize: 12))
              else ...[
                _kvGrid([
                  ('网络地址', res.network),
                  ('广播地址', res.broadcast),
                  ('子网掩码', res.subnetMask),
                  ('反掩码', res.wildcardMask),
                  ('可用范围', '${res.firstHost} ~ ${res.lastHost}'),
                  ('可用主机', '${res.usableHosts} 台 (${res.ipClass})'),
                ]),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: res.toSummaryText()));
                        _toast('已复制子网规划结果');
                      },
                      icon: const Icon(Icons.copy_outlined, size: 15),
                      label: const Text('复制'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () {
                        widget.appState.addNote(title: '子网规划 ${res.cidr}', body: res.toSummaryText());
                        _toast('已存入便签');
                      },
                      icon: const Icon(Icons.sticky_note_2_outlined, size: 15),
                      label: const Text('存为便签'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _sendToLan(res.toSummaryText()),
                      icon: const Icon(Icons.send_outlined, size: 15),
                      label: const Text('发电脑'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        if (res != null && p < 30) ...[
          const SizedBox(height: 14),
          SketchSectionTitle(
            title: '子网拆分子网',
            color: SketchColors.lan,
            trailing: DropdownButton<int>(
              value: _splitTarget.clamp(p + 1, 32),
              isDense: true,
              underline: const SizedBox.shrink(),
              items: [
                for (int t = p + 1; t <= (p + 4).clamp(p + 1, 32); t++)
                  DropdownMenuItem(value: t, child: Text('拆为 /$t', style: const TextStyle(fontSize: 12, fontFamily: 'monospace'))),
              ],
              onChanged: (v) => setState(() => _splitTarget = v ?? _splitTarget),
            ),
          ),
          for (final child in splitChildren)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: SketchCard(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  children: [
                    Text(child.cidr, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, fontFamily: 'monospace')),
                    const Spacer(),
                    Text('${child.firstHost} ~ ${child.lastHost}', style: const TextStyle(fontSize: 10.5, color: SketchColors.muted, fontFamily: 'monospace')),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildCalcTab() {
    final poe = NetToolkitService.calculatePoeBudget(
      afCount: _afCount.round(),
      atCount: _atCount.round(),
      btCount: _btCount.round(),
      switchBudgetWatts: _switchWatts,
    );
    final storage = NetToolkitService.calculateVideoStorage(
      cameras: _camCount.round(),
      bitrateMbps: _bitrateMbps,
      days: _recordDays.round(),
      includeAudio: _includeAudio,
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        SketchSectionTitle(title: 'PoE 供电预算核算', color: SketchColors.toolkit),
        SketchCard(
          accentStripeColor: poe.overloaded ? SketchColors.danger : SketchColors.photo,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _sliderRow('802.3af (15.4W) 数量', _afCount, 0, 24, '${_afCount.round()} 台', (v) => setState(() => _afCount = v)),
              _sliderRow('802.3at (30W) 数量', _atCount, 0, 24, '${_atCount.round()} 台', (v) => setState(() => _atCount = v)),
              _sliderRow('802.3bt (60W) 数量', _btCount, 0, 12, '${_btCount.round()} 台', (v) => setState(() => _btCount = v)),
              _sliderRow('交换机总预算', _switchWatts, 60, 740, '${_switchWatts.round()}W', (v) => setState(() => _switchWatts = v)),
              const SizedBox(height: 6),
              Row(
                children: [
                  Text(
                    '总需求 ${poe.totalWatts.toStringAsFixed(1)}W / ${poe.switchBudgetWatts.toStringAsFixed(0)}W',
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, fontFamily: 'monospace'),
                  ),
                  const Spacer(),
                  SketchPillBadge(
                    label: poe.overloaded ? '超载! 建议≥${poe.recommendedMinWatts.round()}W' : '余量充足',
                    color: poe.overloaded ? SketchColors.danger : SketchColors.photo,
                    fillColor: poe.overloaded ? SketchColors.dangerSoft : SketchColors.photoSoft,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: poe.usageRatio.clamp(0.0, 1.0),
                  minHeight: 8,
                  backgroundColor: SketchColors.paper,
                  valueColor: AlwaysStoppedAnimation(poe.overloaded ? SketchColors.danger : SketchColors.photo),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        SketchSectionTitle(title: '监控录像存储容量估算', color: SketchColors.lan),
        SketchCard(
          accentStripeColor: SketchColors.lan,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _sliderRow('摄像头路数', _camCount, 1, 128, '${_camCount.round()} 路', (v) => setState(() => _camCount = v)),
              _sliderRow('单路码率', _bitrateMbps, 1, 16, '${_bitrateMbps.toStringAsFixed(1)} Mbps', (v) => setState(() => _bitrateMbps = v)),
              _sliderRow('录像天数', _recordDays, 7, 180, '${_recordDays.round()} 天', (v) => setState(() => _recordDays = v)),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('包含音频流 (+128kbps/路)', style: TextStyle(fontSize: 12.5)),
                value: _includeAudio,
                onChanged: (v) => setState(() => _includeAudio = v),
              ),
              const Divider(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  SketchPillBadge(label: '需 ${storage.totalTB.toStringAsFixed(2)} TB', color: SketchColors.lan, fillColor: SketchColors.lanSoft, monospace: true),
                  SketchPillBadge(label: '带宽 ${storage.totalBandwidthMbps.toStringAsFixed(0)} Mbps', color: SketchColors.inspect, fillColor: SketchColors.inspectSoft, monospace: true),
                  SketchPillBadge(label: '建议 ${storage.recommended8TBDisks}×8TB', color: SketchColors.photo, fillColor: SketchColors.photoSoft, monospace: true),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        SketchSectionTitle(title: 'T568B / T568A 彩铅线序对照', color: SketchColors.notes),
        SketchCard(
          accentStripeColor: SketchColors.notes,
          padding: const EdgeInsets.all(12),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('T568B（常用直通线）', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
              SizedBox(height: 6),
              SizedBox(height: 36, child: CustomPaint(painter: _CableOrderPainter(isT568B: true))),
              SizedBox(height: 10),
              Text('T568A', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
              SizedBox(height: 6),
              SizedBox(height: 36, child: CustomPaint(painter: _CableOrderPainter(isT568B: false))),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCliTab() {
    final snippet = NetToolkitService.generateCliSnippet(
      vendor: _vendor,
      template: _template,
      params: {
        'vlans': _vlansCtrl.text,
        'interface': _ifaceCtrl.text,
        'network': _netCtrl.text,
        'gateway': _gwCtrl.text,
        'user': _userCtrl.text,
        'nexthop': _nhCtrl.text,
      },
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final v in NetToolkitService.vendors)
              ChoiceChip(
                label: Text(
                  NetToolkitService.vendorLabel(v),
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: _vendor == v ? Colors.white : SketchColors.ink),
                ),
                selected: _vendor == v,
                selectedColor: SketchColors.toolkit,
                showCheckmark: false,
                onSelected: (_) => setState(() => _vendor = v),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final e in NetToolkitService.cliTemplates.entries)
              ChoiceChip(
                label: Text(
                  e.value,
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: _template == e.key ? Colors.white : SketchColors.ink),
                ),
                selected: _template == e.key,
                selectedColor: SketchColors.ink,
                showCheckmark: false,
                onSelected: (_) => setState(() => _template = e.key),
              ),
          ],
        ),
        const SizedBox(height: 12),
        SketchCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              if (_template == 'vlan_batch' || _template == 'trunk_port')
                TextField(
                  controller: _vlansCtrl,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(labelText: 'VLAN 列表（空格分隔）'),
                ),
              if (_template == 'trunk_port') ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _ifaceCtrl,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(labelText: '接口名称'),
                ),
              ],
              if (_template == 'dhcp_pool') ...[
                TextField(controller: _netCtrl, onChanged: (_) => setState(() {}), decoration: const InputDecoration(labelText: '网段地址')),
                const SizedBox(height: 8),
                TextField(controller: _gwCtrl, onChanged: (_) => setState(() {}), decoration: const InputDecoration(labelText: '网关地址')),
              ],
              if (_template == 'ssh_init')
                TextField(controller: _userCtrl, onChanged: (_) => setState(() {}), decoration: const InputDecoration(labelText: '管理员用户名')),
              if (_template == 'static_route')
                TextField(controller: _nhCtrl, onChanged: (_) => setState(() {}), decoration: const InputDecoration(labelText: '下一跳地址')),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SketchCard(
          color: SketchColors.darkCanvas,
          borderColor: SketchColors.stroke,
          padding: const EdgeInsets.all(14),
          child: SelectableText(
            snippet,
            style: const TextStyle(fontSize: 12, fontFamily: 'monospace', color: Color(0xFFF3ECE0), height: 1.55),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: SketchColors.toolkit),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: snippet));
                  _toast('已复制 CLI 命令模板');
                },
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('复制命令'),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: () => _sendToLan(snippet),
              icon: const Icon(Icons.send_outlined, size: 16),
              label: const Text('发送到电脑'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _kvGrid(List<(String, String)> pairs) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final (k, v) in pairs)
          Container(
            width: 150,
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: SketchColors.paper,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: SketchColors.softLine),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(k, style: const TextStyle(fontSize: 10.5, color: SketchColors.muted)),
                const SizedBox(height: 2),
                Text(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, fontFamily: 'monospace')),
              ],
            ),
          ),
      ],
    );
  }

  Widget _sliderRow(String label, double value, double min, double max, String display, ValueChanged<double> onChanged) {
    return Column(
      children: [
        Row(
          children: [
            Text(label, style: const TextStyle(fontSize: 12, color: SketchColors.ink)),
            const Spacer(),
            Text(display, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, fontFamily: 'monospace', color: SketchColors.toolkit)),
          ],
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          activeColor: SketchColors.toolkit,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _CableOrderPainter extends CustomPainter {
  final bool isT568B;

  const _CableOrderPainter({required this.isT568B});

  @override
  void paint(Canvas canvas, Size size) {
    const t568b = [
      ('白橙', Color(0xFFF6C28B), true),
      ('橙', Color(0xFFD97E3A), false),
      ('白绿', Color(0xFFA7D4B6), true),
      ('蓝', Color(0xFF3B6EA5), false),
      ('白蓝', Color(0xFF96BCE3), true),
      ('绿', Color(0xFF4E8C6F), false),
      ('白棕', Color(0xFFCBB19A), true),
      ('棕', Color(0xFF7A553A), false),
    ];
    final t568a = [
      t568b[2],
      t568b[5],
      t568b[0],
      t568b[3],
      t568b[4],
      t568b[1],
      t568b[6],
      t568b[7],
    ];
    final wires = isT568B ? t568b : t568a;
    final slotW = size.width / 8.0;

    for (int i = 0; i < 8; i++) {
      final (label, color, striped) = wires[i];
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(i * slotW + 2, 0, slotW - 4, 20),
        const Radius.circular(4),
      );
      canvas.drawRRect(rect, Paint()..color = striped ? SketchColors.surface : color);
      if (striped) {
        canvas.drawRRect(
          rect,
          Paint()..color = color.withValues(alpha: 0.72),
        );
        canvas.drawLine(
          Offset(i * slotW + 4, 10),
          Offset((i + 1) * slotW - 4, 10),
          Paint()..color = Colors.white..strokeWidth = 3,
        );
      }
      canvas.drawRRect(rect, Paint()..color = SketchColors.stroke..style = PaintingStyle.stroke..strokeWidth = 0.9);
      final tp = TextPainter(
        text: TextSpan(text: '${i + 1}$label', style: const TextStyle(fontSize: 8.5, color: SketchColors.ink, fontWeight: FontWeight.w600)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(i * slotW + (slotW - tp.width) / 2, 23));
    }
  }

  @override
  bool shouldRepaint(covariant _CableOrderPainter oldDelegate) => oldDelegate.isT568B != isT568B;
}
