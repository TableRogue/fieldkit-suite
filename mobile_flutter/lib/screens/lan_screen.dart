import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/lan_service.dart';
import '../state/app_state.dart';
import 'files_screen.dart';

class LanScreen extends StatefulWidget {
  final AppState appState;
  final int initialTab; // 0: 收发, 1: 设备

  const LanScreen({super.key, required this.appState, this.initialTab = 0});

  @override
  State<LanScreen> createState() => _LanScreenState();
}

class _LanScreenState extends State<LanScreen> {
  final LanService _lan = LanService();
  final TextEditingController _textCtrl = TextEditingController();
  late int _tab = widget.initialTab;
  bool _loading = false;
  bool _scanning = false;
  bool _hasScanned = false;
  String? _scanStatus;
  List<String> _localLanIps = const [];
  final Set<String> _onlineKeys = {};

  @override
  void initState() {
    super.initState();
    _loadLocalLanIps();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_tab == 1) {
        _discoverDevices(autoTriggered: true);
      } else if (widget.appState.activeLanDevice != null && widget.appState.lanItems.isEmpty) {
        _refreshItems();
      }
    });
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadLocalLanIps() async {
    final ips = await _lan.getLocalLanAddresses();
    if (mounted) {
      setState(() => _localLanIps = ips);
    }
  }

  String _deviceKey(LanDevice dev) => '${dev.ip}:${dev.port}';

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  LanDevice? _requireDevice() {
    final dev = widget.appState.activeLanDevice;
    if (dev == null) {
      _toast('请先在「设备」页扫描或手动添加 Windows 终端');
      setState(() => _tab = 1);
      return null;
    }
    return dev;
  }

  Future<void> _refreshItems() async {
    final dev = _requireDevice();
    if (dev == null) return;
    setState(() => _loading = true);
    try {
      final list = await _lan.fetchItems(dev);
      widget.appState.lanItems = list;
      widget.appState.notifyListeners();
    } catch (_) {
      _toast('连接终端失败，请确认同一 Wi-Fi 且 Windows 端已启动');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _sendText() async {
    final text = _textCtrl.text.trim();
    if (text.isEmpty) return;
    final dev = _requireDevice();
    if (dev == null) return;
    try {
      final item = await _lan.sendText(
        dev,
        sender: Platform.isIOS ? 'iPhone 现场端' : 'Android 现场端',
        text: text,
      );
      _textCtrl.clear();
      widget.appState.lanItems.insert(0, item);
      widget.appState.notifyListeners();
    } catch (_) {
      _toast('发送失败：无法连接到 ${dev.baseUrl}');
    }
  }

  /// Top-right button: Pick local file from phone storage and upload over LAN
  Future<void> _pickAndSendLocalFile() async {
    final dev = _requireDevice();
    if (dev == null) return;
    final picked = await FilePicker.pickFile();
    if (picked == null || picked.path == null) return;
    final file = File(picked.path!);
    try {
      final item = await _lan.uploadFile(
        dev,
        file: file,
        sender: Platform.isIOS ? 'iPhone 现场端' : 'Android 现场端',
        project: widget.appState.activeProject,
      );
      widget.appState.lanItems.insert(0, item);
      widget.appState.notifyListeners();
      _toast('已发送：${item.fileName}');
    } catch (_) {
      _toast('上传失败：请检查与 Windows 端的局域网连接');
    }
  }

  /// Bottom-left button: Pick managed file from File Management (with search)
  Future<void> _openFileManagerPicker() async {
    final dev = _requireDevice();
    if (dev == null) return;
    String query = '';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final filtered = widget.appState.files.where((f) => f.matchesQuery(query)).toList();
          return Padding(
            padding: EdgeInsets.fromLTRB(18, 16, 18, MediaQuery.of(ctx).viewInsets.bottom + 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('从文件管理选择发送至「${dev.name}」',
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 10),
                TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search, size: 18),
                    hintText: '搜索文件名、格式或项目...',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) => setModalState(() => query = v),
                ),
                const SizedBox(height: 10),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: filtered.isEmpty
                      ? const Center(child: Padding(padding: EdgeInsets.all(20), child: Text('暂无可用文件')))
                      : ListView.separated(
                          shrinkWrap: true,
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 6),
                          itemBuilder: (_, i) {
                            final f = filtered[i];
                            final head = f.headVersion;
                            return ListTile(
                              dense: true,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                                side: const BorderSide(color: Color(0xFFE4E4E7)),
                              ),
                              title: Text(f.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                              subtitle: Text('${f.isGlobal ? '全局 · ' : ''}${f.project} · ${f.currentVersion} · ${head.size}',
                                  style: const TextStyle(fontSize: 11)),
                              trailing: const Text('发送', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                              onTap: () async {
                                Navigator.pop(ctx);
                                if (head.localPath != null && await File(head.localPath!).exists()) {
                                  try {
                                    final sent = await _lan.uploadFile(
                                      dev,
                                      file: File(head.localPath!),
                                      sender: Platform.isIOS ? 'iPhone 现场端' : 'Android 现场端',
                                      project: f.project,
                                      version: f.currentVersion,
                                    );
                                    widget.appState.lanItems.insert(0, sent);
                                    widget.appState.notifyListeners();
                                    _toast('已发送 ${f.name} (${f.currentVersion})');
                                  } catch (_) {
                                    _toast('发送失败：请检查 Windows 终端连接');
                                  }
                                } else {
                                  _toast('该记录未绑定本地实体文件，请先导入文件');
                                }
                              },
                            );
                          },
                        ),
                ),
                const SizedBox(height: 10),
                OutlinedButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => FilesScreen(appState: widget.appState)));
                  },
                  child: const Text('进入文件管理'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _discoverDevices({bool autoTriggered = false}) async {
    if (_scanning) return;
    final hadDevicesBefore = widget.appState.lanDevices.isNotEmpty;
    final previousActive = widget.appState.activeLanDevice;
    final previousActiveKey = previousActive != null ? _deviceKey(previousActive) : null;
    final discoveredInThisScan = <String>{};

    setState(() {
      _scanning = true;
      _scanStatus = '正在探测局域网终端...';
    });

    final ips = await _lan.getLocalLanAddresses();
    if (mounted) {
      setState(() => _localLanIps = ips);
    }

    final found = await _lan.discoverDevices(
      knownDevices: List<LanDevice>.from(widget.appState.lanDevices),
      onStatusChanged: (status) {
        if (mounted) setState(() => _scanStatus = status);
      },
      onDeviceFound: (dev) {
        final key = _deviceKey(dev);
        discoveredInThisScan.add(key);
        widget.appState.addLanDevice(
          dev,
          select: !hadDevicesBefore && discoveredInThisScan.length == 1,
        );
        if (mounted) {
          setState(() => _onlineKeys.add(key));
        }
      },
    );

    if (!mounted) return;

    // Update online markers to match the latest scan results
    _onlineKeys
      ..clear()
      ..addAll(found.map(_deviceKey));

    // If the previously selected device is unreachable while a live terminal was found, switch to it
    if (found.isNotEmpty &&
        (previousActiveKey == null || !_onlineKeys.contains(previousActiveKey))) {
      final firstOnline = found.first;
      final idx = widget.appState.lanDevices.indexWhere(
        (d) => d.ip == firstOnline.ip && d.port == firstOnline.port,
      );
      if (idx >= 0) {
        widget.appState.selectLanDevice(idx);
      }
    }

    setState(() {
      _scanning = false;
      _hasScanned = true;
      _scanStatus = null;
    });

    if (!autoTriggered || found.isNotEmpty) {
      _toast(
        found.isEmpty ? '未扫描到终端，请检查网络或使用「手动 IP」' : '发现 ${found.length} 台在线局域网终端',
      );
    }
  }

  Future<void> _addManualDevice() async {
    final ipCtrl = TextEditingController();
    final portCtrl = TextEditingController(text: '8765');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('手动连接 Windows 终端', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ipCtrl,
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: '局域网 IP 或完整地址',
                hintText: '如 192.168.1.100 或 http://192.168.1.100:8765',
              ),
            ),
            TextField(controller: portCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: '端口（完整地址含端口时自动覆盖）')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('连接')),
        ],
      ),
    );
    if (ok == true && ipCtrl.text.trim().isNotEmpty) {
      final defaultPort = int.tryParse(portCtrl.text.trim()) ?? LanService.defaultHttpPort;
      final endpoint = LanService.parseEndpoint(ipCtrl.text, defaultPort: defaultPort);
      if (endpoint == null) {
        _toast('地址格式无效，请输入如 192.168.1.100');
        return;
      }
      final probed = await _lan.pingDevice(endpoint.host, port: endpoint.port);
      final dev = probed ?? LanDevice(name: 'Windows 终端 (${endpoint.host})', ip: endpoint.host, port: endpoint.port);
      widget.appState.addLanDevice(dev, select: true);
      if (probed != null && mounted) {
        setState(() => _onlineKeys.add(_deviceKey(dev)));
      }
      _toast(probed != null ? '已连通 ${dev.name}' : '已添加终端地址（暂未连通，请确认 Windows 端已启动且防火墙已放行）');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.appState,
      builder: (context, _) {
        final dev = widget.appState.activeLanDevice;
        return Scaffold(
          appBar: AppBar(
            title: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _tabPill(0, '收发'),
                const SizedBox(width: 6),
                _tabPill(1, '设备'),
              ],
            ),
            centerTitle: true,
            actions: [
              IconButton(
                icon: const Icon(Icons.upload_file_outlined),
                tooltip: '从本机选择文件',
                onPressed: _pickAndSendLocalFile,
              ),
            ],
          ),
          body: _tab == 0 ? _buildTransferTab(dev) : _buildDevicesTab(),
        );
      },
    );
  }

  Widget _tabPill(int idx, String label) {
    final active = _tab == idx;
    return GestureDetector(
      onTap: () {
        setState(() => _tab = idx);
        if (idx == 1 && !_hasScanned && !_scanning && widget.appState.lanDevices.isEmpty) {
          _discoverDevices(autoTriggered: true);
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: active ? const Color(0xFF18181B) : const Color(0xFFE4E4E7),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(label, style: TextStyle(fontSize: 12, color: active ? Colors.white : const Color(0xFF52525B))),
      ),
    );
  }

  Widget _buildTransferTab(LanDevice? dev) {
    final items = widget.appState.lanItems;
    return Column(
      children: [
        InkWell(
          onTap: dev == null ? () => setState(() => _tab = 1) : null,
          child: Container(
            margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFE4E4E7)),
            ),
            child: Row(
              children: [
                Icon(dev == null ? Icons.link_off : Icons.computer, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    dev == null ? '未添加终端，点击前往「设备」扫描或输入 IP' : '${dev.name} · ${dev.baseUrl}',
                    style: TextStyle(fontSize: 12, color: dev == null ? const Color(0xFF71717A) : const Color(0xFF18181B)),
                  ),
                ),
                if (dev != null)
                  IconButton(
                    icon: _loading ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh, size: 18),
                    onPressed: _refreshItems,
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? const Center(child: Text('暂无传输记录，点击右上角发本机文件或下方输入文本', style: TextStyle(fontSize: 12, color: Color(0xFFA1A1AA))))
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, i) {
                    final it = items[i];
                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFFE4E4E7)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${it.sender} · ${it.createdAt}', style: const TextStyle(fontSize: 11, color: Color(0xFF71717A))),
                          const SizedBox(height: 6),
                          if (it.kind == 'file')
                            Row(
                              children: [
                                Expanded(
                                  child: Text('${it.fileName} (${it.sizeText ?? ''})',
                                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                                ),
                                TextButton(
                                  onPressed: it.savedToFiles ? null : () => widget.appState.saveLanFileToManager(it),
                                  child: Text(it.savedToFiles ? '已入库' : '存入文件管理', style: const TextStyle(fontSize: 12)),
                                ),
                              ],
                            )
                          else
                            Row(
                              children: [
                                Expanded(child: Text(it.text ?? '', style: const TextStyle(fontSize: 13))),
                                IconButton(
                                  icon: const Icon(Icons.copy, size: 16),
                                  onPressed: () {
                                    Clipboard.setData(ClipboardData(text: it.text ?? ''));
                                    _toast('已复制文本');
                                  },
                                ),
                              ],
                            ),
                        ],
                      ),
                    );
                  },
                ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
          decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: Color(0xFFE4E4E7)))),
          child: Row(
            children: [
              IconButton(
                onPressed: _openFileManagerPicker,
                tooltip: '从文件管理选择',
                icon: const Icon(Icons.folder_copy_outlined),
              ),
              Expanded(
                child: TextField(
                  controller: _textCtrl,
                  decoration: const InputDecoration(
                    hintText: '输入 IP、账号或命令...',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _sendText(),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(onPressed: _sendText, child: const Text('发送')),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDevicesTab() {
    final devices = widget.appState.lanDevices;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: _scanning ? null : () => _discoverDevices(),
                icon: _scanning
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.radar, size: 16),
                label: Text(_scanning ? '正在扫描...' : '扫描局域网终端'),
              ),
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              onPressed: _addManualDevice,
              icon: const Icon(Icons.add, size: 16),
              label: const Text('手动 IP'),
            ),
          ],
        ),
        if (_localLanIps.isNotEmpty || _scanStatus != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFE4E4E7)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_localLanIps.isNotEmpty)
                  Text(
                    '本机局域网 IP：${_localLanIps.join(' / ')}',
                    style: const TextStyle(fontSize: 11, color: Color(0xFF52525B)),
                  ),
                if (_scanStatus != null) ...[
                  if (_localLanIps.isNotEmpty) const SizedBox(height: 2),
                  Text(
                    _scanStatus!,
                    style: const TextStyle(fontSize: 11, color: Color(0xFF71717A)),
                  ),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 14),
        if (devices.isEmpty)
          Container(
            margin: const EdgeInsets.only(top: 12),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFE4E4E7)),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '暂无局域网终端',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Color(0xFF18181B)),
                ),
                SizedBox(height: 6),
                Text(
                  '1. 确认 Windows 端已运行 FieldKit-LAN-Hub\n'
                  '2. 手机与电脑连接同一 Wi-Fi 或同一热点（手机热点/电脑热点均可）\n'
                  '3. 若 Windows 弹出防火墙提示，请勾选允许访问专用/公用网络\n'
                  '4. 也可点击右上「手动 IP」直接粘贴电脑端显示的地址',
                  style: TextStyle(fontSize: 12, height: 1.5, color: Color(0xFF71717A)),
                ),
              ],
            ),
          )
        else
          for (int i = 0; i < devices.length; i++)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: i == widget.appState.activeLanDeviceIndex ? const Color(0xFF18181B) : const Color(0xFFE4E4E7),
                ),
              ),
              child: ListTile(
                leading: Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _onlineKeys.contains(_deviceKey(devices[i]))
                        ? const Color(0xFF10B981)
                        : const Color(0xFFD4D4D8),
                  ),
                ),
                minLeadingWidth: 16,
                title: Text(devices[i].name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                subtitle: Text(
                  '${devices[i].baseUrl}${_onlineKeys.contains(_deviceKey(devices[i])) ? ' · 在线' : ''}',
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (i == widget.appState.activeLanDeviceIndex) const Icon(Icons.check_circle, size: 18),
                    IconButton(
                      tooltip: '移除设备',
                      icon: const Icon(Icons.delete_outline, size: 18, color: Color(0xFFA1A1AA)),
                      onPressed: () {
                        _onlineKeys.remove(_deviceKey(devices[i]));
                        widget.appState.deleteLanDevice(i);
                      },
                    ),
                  ],
                ),
                onTap: () {
                  widget.appState.selectLanDevice(i);
                  setState(() => _tab = 0);
                  _refreshItems();
                },
              ),
            ),
      ],
    );
  }
}
