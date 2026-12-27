import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams, XFile;

import '../models/models.dart';
import '../services/file_storage_service.dart';
import '../services/lan_service.dart';
import '../services/native_bridge.dart';
import '../state/app_state.dart';
import '../theme/sketch_theme.dart';
import '../widgets/sketch_widgets.dart';
import 'files_screen.dart';
import 'qr_scan_screen.dart';

class LanScreen extends StatefulWidget {
  final AppState appState;
  final int initialTab; // 0: 收发, 1: 设备
  final bool autoPickLocalFile;

  const LanScreen({
    super.key,
    required this.appState,
    this.initialTab = 0,
    this.autoPickLocalFile = false,
  });

  @override
  State<LanScreen> createState() => _LanScreenState();
}

class _LanScreenState extends State<LanScreen> {
  final LanService _lan = LanService();
  final TextEditingController _textCtrl = TextEditingController();
  late int _tab = widget.initialTab;
  bool _loading = false;
  bool _sendingText = false;
  bool _scanning = false;
  bool _hasScanned = false;
  bool _promptingPin = false;
  String? _scanStatus;
  List<String> _localLanIps = const [];
  final Set<String> _onlineKeys = {};
  final Map<String, bool> _managedExistsCache = {};

  String? _transferLabel;
  double? _transferProgress;
  final Set<String> _busyItemIds = {};
  final Set<String> _deletingItemIds = {};

  LanSseConnection? _sseConn;
  Timer? _sseReconnectTimer;
  String? _sseConnectedKey;
  bool _sseOnline = false;

  @override
  void initState() {
    super.initState();
    _loadLocalLanIps();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (_tab == 1) {
        _discoverDevices(autoTriggered: true);
      } else if (widget.appState.activeLanDevice != null) {
        _connectSseForActiveDevice();
        await _refreshItems(silent: true);
        if (widget.autoPickLocalFile && mounted) {
          _pickAndSendLocalFile();
        }
      } else if (widget.autoPickLocalFile) {
        _requireDevice();
      }
    });
  }

  @override
  void dispose() {
    _disconnectSse();
    _textCtrl.dispose();
    super.dispose();
  }

  void _disconnectSse() {
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = null;
    _sseConn?.close();
    _sseConn = null;
    _sseConnectedKey = null;
    _sseOnline = false;
  }

  void _connectSseForActiveDevice() {
    final dev = widget.appState.activeLanDevice;
    if (dev == null) {
      _disconnectSse();
      return;
    }
    final key = _deviceKey(dev);
    if (_sseConn != null && _sseConnectedKey == key) return;

    _disconnectSse();
    _sseConnectedKey = key;
    _sseConn = _lan.subscribeEvents(
      dev,
      onConnected: () {
        if (!mounted) return;
        setState(() {
          _sseOnline = true;
          _onlineKeys.add(key);
        });
      },
      onUpdate: () {
        if (!mounted) return;
        _refreshItems(silent: true);
      },
      onAuthError: () {
        if (!mounted) return;
        _disconnectSse();
        _promptPinForDevice(dev);
      },
      onDisconnected: () {
        if (!mounted) return;
        setState(() => _sseOnline = false);
        _sseConn = null;
        _sseReconnectTimer?.cancel();
        _sseReconnectTimer = Timer(const Duration(seconds: 3), () {
          if (mounted && _tab == 0 && widget.appState.activeLanDevice != null) {
            _sseConnectedKey = null;
            _connectSseForActiveDevice();
          }
        });
      },
    );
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

  Future<bool> _promptPinForDevice(LanDevice dev) async {
    if (_promptingPin || !mounted) return false;
    _promptingPin = true;
    final pinCtrl = TextEditingController(text: dev.pin);
    try {
      final newPin = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('输入局域网配对码', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '「${dev.name}」已开启配对码保护，请输入 Windows 端显示的 PIN：',
                style: const TextStyle(fontSize: 12.5, color: SketchColors.muted),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pinCtrl,
                autofocus: true,
                textInputAction: TextInputAction.done,
                onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
                decoration: const InputDecoration(
                  labelText: '配对码 (PIN)',
                  hintText: '例如 4829',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: SketchColors.lan),
              onPressed: () => Navigator.pop(ctx, pinCtrl.text.trim()),
              child: const Text('验证并保存'),
            ),
          ],
        ),
      );
      if (newPin == null || newPin.isEmpty || !mounted) return false;
      final idx = widget.appState.lanDevices.indexWhere(
        (d) => d.ip == dev.ip && d.port == dev.port,
      );
      if (idx >= 0) {
        widget.appState.updateLanDevicePin(idx, newPin);
      }
      _sseConnectedKey = null;
      _connectSseForActiveDevice();
      unawaited(_refreshItems(silent: true));
      return true;
    } finally {
      pinCtrl.dispose();
      _promptingPin = false;
    }
  }

  Future<void> _refreshItems({bool silent = false}) async {
    final dev = silent ? widget.appState.activeLanDevice : _requireDevice();
    if (dev == null) return;
    if (!silent && mounted) setState(() => _loading = true);
    try {
      final list = await _lan.fetchItems(dev);
      widget.appState.setLanItems(list);
      if (mounted) {
        setState(() => _onlineKeys.add(_deviceKey(dev)));
      }
    } on LanAuthException {
      if (mounted) await _promptPinForDevice(dev);
    } catch (_) {
      if (!silent && mounted) {
        _toast('连接终端失败，请确认同一 Wi-Fi 且 Windows 端已启动');
      }
    } finally {
      if (!silent && mounted) setState(() => _loading = false);
    }
  }

  Future<void> _sendText() async {
    if (_sendingText) return;
    final text = _textCtrl.text.trim();
    if (text.isEmpty) return;
    final dev = _requireDevice();
    if (dev == null) return;
    setState(() => _sendingText = true);
    try {
      final item = await _lan.sendText(
        dev,
        sender: widget.appState.deviceName,
        senderId: widget.appState.deviceId,
        text: text,
      );
      _textCtrl.clear();
      widget.appState.prependLanItem(item);
    } on LanAuthException {
      if (mounted) await _promptPinForDevice(dev);
    } catch (_) {
      if (mounted) _toast('发送失败：无法连接到 ${dev.baseUrl}');
    } finally {
      if (mounted) setState(() => _sendingText = false);
    }
  }

  Future<void> _pickAndSendLocalFile() async {
    final dev = _requireDevice();
    if (dev == null) return;
    final pickedList = await FilePicker.pickFiles();
    if (pickedList.isEmpty || !mounted) return;

    int okCount = 0;
    int failCount = 0;
    try {
      for (int i = 0; i < pickedList.length; i++) {
        final picked = pickedList[i];
        if (picked.path == null) continue;
        final file = File(picked.path!);
        if (!await file.exists()) continue;

        if (mounted) {
          setState(() {
            _transferLabel = '正在上传 (${i + 1}/${pickedList.length})：${picked.name}';
            _transferProgress = 0.0;
          });
        }
        try {
          final item = await _lan.uploadFile(
            dev,
            file: file,
            sender: widget.appState.deviceName,
            senderId: widget.appState.deviceId,
            project: widget.appState.activeProject,
            fileNameOverride: picked.name,
            onProgress: (sent, total) {
              if (!mounted) return;
              setState(() {
                _transferProgress = total > 0 ? (sent / total).clamp(0.0, 1.0) : null;
              });
            },
          );
          widget.appState.prependLanItem(item);
          okCount++;
        } on LanAuthException {
          if (mounted) await _promptPinForDevice(dev);
          break;
        } catch (_) {
          failCount++;
        }
      }
      if (!mounted) return;
      if (failCount == 0 && okCount > 0) {
        _toast(okCount == 1 ? '已发送：${pickedList.first.name}' : '已发送 $okCount 个文件');
      } else if (failCount > 0) {
        _toast('上传完成：成功 $okCount 个，失败 $failCount 个');
      }
    } finally {
      if (mounted) {
        setState(() {
          _transferLabel = null;
          _transferProgress = null;
        });
      }
    }
  }

  Future<File?> _downloadLanItemFile(LanDevice dev, LanTransferItem item) async {
    if (_busyItemIds.contains(item.id)) return null;
    final name = item.fileName ?? '未命名文件';
    setState(() {
      _busyItemIds.add(item.id);
      _transferLabel = '正在下载：$name';
      _transferProgress = 0.0;
    });
    try {
      final dst = await FileStorageService.createLanDownloadFile(name);
      final saved = await _lan.downloadFile(
        dev,
        itemId: item.id,
        targetFile: dst,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _transferProgress = total > 0 ? (received / total).clamp(0.0, 1.0) : null;
          });
        },
      );
      return saved;
    } on LanAuthException {
      if (mounted) await _promptPinForDevice(dev);
      return null;
    } catch (_) {
      if (mounted) _toast('下载失败：请检查与 Windows 端的连接');
      return null;
    } finally {
      if (mounted) {
        setState(() {
          _busyItemIds.remove(item.id);
          _transferLabel = null;
          _transferProgress = null;
        });
      }
    }
  }

  Future<void> _downloadAndSaveToManager(LanDevice dev, LanTransferItem item) async {
    final downloaded = await _downloadLanItemFile(dev, item);
    if (downloaded == null || !mounted) return;
    final len = await downloaded.length();
    widget.appState.saveLanFileToManager(
      item,
      localPath: downloaded.path,
      sizeText: FileStorageService.formatBytes(len),
    );
    if (mounted) _toast('已下载并存入文件管理：${item.fileName}');
  }

  Future<void> _downloadAndOpen(LanDevice dev, LanTransferItem item) async {
    final downloaded = await _downloadLanItemFile(dev, item);
    if (downloaded == null || !mounted) return;
    final opened = await NativeBridge.openFile(downloaded.path);
    if (!opened && mounted) {
      await SharePlus.instance.share(
        ShareParams(files: [XFile(downloaded.path)], text: item.fileName ?? '局域网文件'),
      );
    }
  }

  Future<void> _confirmDeleteLanItem(LanDevice dev, LanTransferItem item) async {
    if (_deletingItemIds.contains(item.id)) return;
    final label = item.kind == 'file' ? (item.fileName ?? '该文件') : '该条文本记录';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除传输记录', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: Text('确认从 Windows 终端删除「$label」？'),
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
    if (ok != true || !mounted) return;
    setState(() => _deletingItemIds.add(item.id));
    try {
      await _lan.deleteItem(dev, item.id);
      widget.appState.removeLanItem(item.id);
      if (mounted) _toast('已删除记录');
    } on LanAuthException {
      if (mounted) await _promptPinForDevice(dev);
    } catch (_) {
      if (mounted) _toast('删除失败：请检查与 Windows 端的连接');
    } finally {
      if (mounted) setState(() => _deletingItemIds.remove(item.id));
    }
  }

  Future<void> _openFileManagerPicker() async {
    final dev = _requireDevice();
    if (dev == null) return;
    _managedExistsCache.clear();
    for (final f in widget.appState.files) {
      final path = f.headVersion.localPath;
      if (path != null && path.isNotEmpty) {
        try {
          _managedExistsCache[path] = await File(path).exists();
        } catch (_) {
          _managedExistsCache[path] = false;
        }
      }
    }
    if (!mounted) return;

    String query = '';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SketchColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final filtered = widget.appState.files.where((f) => f.matchesQuery(query)).toList();
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(18, 16, 18, MediaQuery.of(ctx).viewInsets.bottom + 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '从文件管理选择发送至「${dev.name}」',
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: SketchColors.ink),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search, size: 18, color: SketchColors.muted),
                      hintText: '搜索文件名、格式或项目...',
                      isDense: true,
                    ),
                    onChanged: (v) => setModalState(() => query = v),
                  ),
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 260),
                    child: filtered.isEmpty
                        ? const Center(child: Padding(padding: EdgeInsets.all(20), child: Text('暂无可用文件', style: TextStyle(color: SketchColors.muted))))
                        : ListView.separated(
                            shrinkWrap: true,
                            itemCount: filtered.length,
                            separatorBuilder: (_, __) => const SizedBox(height: 8),
                            itemBuilder: (_, i) {
                              final f = filtered[i];
                              final head = f.headVersion;
                              final exists = head.localPath != null && (_managedExistsCache[head.localPath!] ?? false);
                              return SketchCard(
                                radius: 13,
                                borderColor: exists ? SketchColors.softLine : SketchColors.danger.withValues(alpha: 0.4),
                                child: ListTile(
                                  dense: true,
                                  title: Text(f.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                                  subtitle: Text(
                                    '${f.isGlobal ? '全局 · ' : ''}${f.project} · ${f.currentVersion} · ${head.size}${exists ? '' : ' · 实体缺失'}',
                                    style: TextStyle(fontSize: 11, color: exists ? SketchColors.muted : SketchColors.danger),
                                  ),
                                  trailing: Text(
                                    exists ? '发送' : '缺失',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: exists ? SketchColors.lan : SketchColors.danger,
                                    ),
                                  ),
                                  onTap: () async {
                                    Navigator.pop(ctx);
                                    if (!exists) {
                                      _toast('该记录未绑定本地实体文件，请先导入文件');
                                      return;
                                    }
                                    setState(() {
                                      _transferLabel = '正在上传：${f.name}';
                                      _transferProgress = 0.0;
                                    });
                                    try {
                                      final sent = await _lan.uploadFile(
                                        dev,
                                        file: File(head.localPath!),
                                        sender: widget.appState.deviceName,
                                        senderId: widget.appState.deviceId,
                                        project: f.project,
                                        version: f.currentVersion,
                                        fileNameOverride: f.name,
                                        onProgress: (sentBytes, total) {
                                          if (!mounted) return;
                                          setState(() {
                                            _transferProgress = total > 0 ? (sentBytes / total).clamp(0.0, 1.0) : null;
                                          });
                                        },
                                      );
                                      widget.appState.prependLanItem(sent);
                                      if (mounted) _toast('已发送 ${f.name} (${f.currentVersion})');
                                    } on LanAuthException {
                                      if (mounted) await _promptPinForDevice(dev);
                                    } catch (_) {
                                      if (mounted) _toast('发送失败：请检查 Windows 终端连接');
                                    } finally {
                                      if (mounted) {
                                        setState(() {
                                          _transferLabel = null;
                                          _transferProgress = null;
                                        });
                                      }
                                    }
                                  },
                                ),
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
            ),
          );
        },
      ),
    );
  }

  Future<void> _scanQrAndConnect() async {
    final scanned = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScanScreen()),
    );
    if (scanned == null || scanned.trim().isEmpty || !mounted) return;
    final endpoint = LanService.parseEndpoint(scanned, defaultPort: widget.appState.lanDefaultPort);
    if (endpoint == null) {
      _toast('未识别到有效的局域网地址：$scanned');
      return;
    }

    final pingRes = await _lan.pingDeviceDetailed(
      endpoint.host,
      port: endpoint.port,
      pin: endpoint.pin ?? '',
    );
    if (!mounted) return;
    final dev = pingRes.device ??
        LanDevice(
          name: 'Windows 终端 (${endpoint.host})',
          ip: endpoint.host,
          port: endpoint.port,
          pin: endpoint.pin ?? '',
        );
    widget.appState.addLanDevice(dev, select: true);
    if (pingRes.device != null) {
      setState(() => _onlineKeys.add(_deviceKey(dev)));
    }
    setState(() => _tab = 0);
    if (pingRes.authRequired && dev.pin.isEmpty) {
      await _promptPinForDevice(dev);
    } else {
      _connectSseForActiveDevice();
      await _refreshItems();
    }
    if (mounted) {
      _toast(pingRes.device != null ? '扫码已连接 ${dev.name}' : '已添加扫码地址（暂未连通，请确认同一 Wi-Fi）');
    }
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
      defaultPort: widget.appState.lanDefaultPort,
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

    _onlineKeys
      ..clear()
      ..addAll(found.map(_deviceKey));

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
        found.isEmpty ? '未扫描到终端，请检查网络或使用「扫码连接 / 手动 IP」' : '发现 ${found.length} 台在线局域网终端',
      );
    }
  }

  String? _subnetPrefixHint() {
    if (_localLanIps.isEmpty) return null;
    final parts = _localLanIps.first.split('.');
    if (parts.length != 4) return null;
    return '${parts[0]}.${parts[1]}.${parts[2]}.';
  }

  Future<void> _addManualDevice() async {
    final ipCtrl = TextEditingController();
    final portCtrl = TextEditingController(text: '${widget.appState.lanDefaultPort}');
    final pinCtrl = TextEditingController();
    final prefix = _subnetPrefixHint();
    bool probing = false;
    String? dialogError;

    final result = await showDialog<LanDevice?>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          Future<void> submit() async {
            if (probing) return;
            final rawIp = ipCtrl.text.trim();
            if (rawIp.isEmpty) return;
            final defaultPort = int.tryParse(portCtrl.text.trim()) ?? widget.appState.lanDefaultPort;
            final endpoint = LanService.parseEndpoint(rawIp, defaultPort: defaultPort);
            if (endpoint == null) {
              setDialogState(() => dialogError = '地址格式无效，请输入如 192.168.1.100');
              return;
            }
            final effectivePin = pinCtrl.text.trim().isNotEmpty ? pinCtrl.text.trim() : (endpoint.pin ?? '');
            if (endpoint.pin != null && pinCtrl.text.trim().isEmpty) {
              pinCtrl.text = endpoint.pin!;
            }
            setDialogState(() {
              probing = true;
              dialogError = null;
            });
            final pingRes = await _lan.pingDeviceDetailed(
              endpoint.host,
              port: endpoint.port,
              pin: effectivePin,
            );
            if (!ctx.mounted) return;
            if (pingRes.authRequired && effectivePin.isEmpty) {
              setDialogState(() {
                probing = false;
                dialogError = '该终端已开启配对码保护，请输入 Windows 端显示的 PIN';
              });
              return;
            }
            final dev = pingRes.device ??
                LanDevice(
                  name: 'Windows 终端 (${endpoint.host})',
                  ip: endpoint.host,
                  port: endpoint.port,
                  pin: effectivePin,
                );
            widget.appState.addLanDevice(dev, select: true);
            if (pingRes.device != null && mounted) {
              setState(() => _onlineKeys.add(_deviceKey(dev)));
            }
            Navigator.pop(ctx, pingRes.device != null ? dev : null);
            if (mounted) {
              _toast(pingRes.device != null ? '已连通 ${dev.name}' : '已添加终端地址（暂未连通，请确认 Windows 端已启动且防火墙已放行）');
            }
          }

          return AlertDialog(
            title: const Text('手动连接 Windows 终端', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: ipCtrl,
                    autofocus: true,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.next,
                    onChanged: (v) {
                      final parsed = LanService.parseEndpoint(v, defaultPort: widget.appState.lanDefaultPort);
                      if (parsed?.pin != null && pinCtrl.text.trim().isEmpty) {
                        pinCtrl.text = parsed!.pin!;
                      }
                      if (dialogError != null) setDialogState(() => dialogError = null);
                    },
                    decoration: const InputDecoration(
                      labelText: '局域网 IP 或完整地址',
                      hintText: '如 192.168.1.100 或含 ?pin= 的地址',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      ActionChip(
                        avatar: const Icon(Icons.content_paste, size: 14, color: SketchColors.lan),
                        label: const Text('粘贴地址', style: TextStyle(fontSize: 12)),
                        onPressed: () async {
                          final clip = await Clipboard.getData(Clipboard.kTextPlain);
                          final text = clip?.text?.trim() ?? '';
                          if (text.isNotEmpty) {
                            ipCtrl.text = text;
                            ipCtrl.selection = TextSelection.collapsed(offset: text.length);
                            final parsed = LanService.parseEndpoint(text, defaultPort: widget.appState.lanDefaultPort);
                            if (parsed?.pin != null) {
                              pinCtrl.text = parsed!.pin!;
                            }
                          }
                        },
                      ),
                      if (prefix != null)
                        ActionChip(
                          avatar: const Icon(Icons.lan_outlined, size: 14, color: SketchColors.lan),
                          label: Text('填入 $prefix', style: const TextStyle(fontSize: 12)),
                          onPressed: () {
                            ipCtrl.text = prefix;
                            ipCtrl.selection = TextSelection.collapsed(offset: prefix.length);
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: portCtrl,
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: '端口（完整地址含端口时自动覆盖）'),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: pinCtrl,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => submit(),
                    onChanged: (_) {
                      if (dialogError != null) setDialogState(() => dialogError = null);
                    },
                    decoration: const InputDecoration(
                      labelText: '配对码 PIN（可选，终端启用鉴权时必填）',
                      hintText: '查看 Windows 端窗口显示的 4 位配对码',
                    ),
                  ),
                  if (dialogError != null) ...[
                    const SizedBox(height: 8),
                    Text(dialogError!, style: const TextStyle(fontSize: 12, color: SketchColors.danger)),
                  ],
                  if (probing) ...[
                    const SizedBox(height: 12),
                    const Row(
                      children: [
                        NestedSquareLoader(size: 18, strokeWidth: 2.0),
                        SizedBox(width: 10),
                        Text('正在测试连接...', style: TextStyle(fontSize: 12, color: SketchColors.muted)),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: probing ? null : () => Navigator.pop(ctx), child: const Text('取消')),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: SketchColors.lan),
                onPressed: probing ? null : submit,
                child: Text(probing ? '连接中...' : '连接'),
              ),
            ],
          );
        },
      ),
    );
    ipCtrl.dispose();
    portCtrl.dispose();
    pinCtrl.dispose();

    if (result != null && mounted) {
      setState(() => _tab = 0);
      _connectSseForActiveDevice();
      _refreshItems();
    }
  }

  Future<void> _confirmDeleteDevice(int index, LanDevice dev) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('移除终端设备', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: Text('确认移除「${dev.name} (${dev.baseUrl})」？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SketchColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      _onlineKeys.remove(_deviceKey(dev));
      widget.appState.deleteLanDevice(index);
      _disconnectSse();
      if (widget.appState.activeLanDevice != null && _tab == 0) {
        _connectSseForActiveDevice();
      }
      _toast('已移除终端');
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
                const SizedBox(width: 8),
                _tabPill(1, '设备'),
              ],
            ),
            centerTitle: true,
            actions: [
              IconButton(
                icon: const Icon(Icons.upload_file_outlined, color: SketchColors.lan),
                tooltip: '从本机选择文件（支持多选）',
                onPressed: _pickAndSendLocalFile,
              ),
            ],
          ),
          body: SketchPaperBackground(
            child: _tab == 0 ? _buildTransferTab(dev) : _buildDevicesTab(),
          ),
        );
      },
    );
  }

  Widget _tabPill(int idx, String label) {
    final active = _tab == idx;
    return Material(
      color: active ? SketchColors.lan : SketchColors.surface,
      borderRadius: BorderRadius.circular(999),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () {
          setState(() => _tab = idx);
          if (idx == 1 && !_hasScanned && !_scanning && widget.appState.lanDevices.isEmpty) {
            _discoverDevices(autoTriggered: true);
          } else if (idx == 0 && widget.appState.activeLanDevice != null) {
            _connectSseForActiveDevice();
            _refreshItems(silent: true);
          }
        },
        child: Container(
          constraints: const BoxConstraints(minHeight: 36),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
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

  Widget _buildTransferTab(LanDevice? dev) {
    final items = widget.appState.lanItems;
    final devOnline = dev != null && (_sseOnline || _onlineKeys.contains(_deviceKey(dev)));

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: SketchCard(
            radius: 14,
            accentStripeColor: dev == null
                ? SketchColors.softLine
                : (devOnline ? SketchColors.photo : SketchColors.warning),
            onTap: () => setState(() => _tab = 1),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: dev == null
                        ? SketchColors.softLine
                        : (devOnline ? SketchColors.photo : SketchColors.warning),
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        dev == null ? '未添加终端，点击前往「设备」扫描或输入 IP' : '${dev.name} · ${devOnline ? '实时在线' : '点击切换或重连'}',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: dev == null ? SketchColors.muted : SketchColors.ink,
                        ),
                      ),
                      if (dev != null)
                        Text(
                          '${dev.baseUrl}${dev.pin.isNotEmpty ? ' · 已配对' : ''}',
                          style: const TextStyle(fontSize: 11, color: SketchColors.muted, fontFamily: 'monospace'),
                        ),
                    ],
                  ),
                ),
                if (dev != null)
                  IconButton(
                    tooltip: '刷新收发记录',
                    icon: _loading
                        ? const NestedSquareLoader(size: 18, strokeWidth: 2.0)
                        : const Icon(Icons.refresh, size: 20, color: SketchColors.lan),
                    onPressed: _loading ? null : _refreshItems,
                  ),
              ],
            ),
          ),
        ),

        if (_transferLabel != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: SketchLoadingBanner(
              label: _transferLabel!,
              progress: _transferProgress,
              accentColor: SketchColors.lan,
              fillColor: SketchColors.lanSoft,
            ),
          ),

        Expanded(
          child: RefreshIndicator(
            color: SketchColors.lan,
            backgroundColor: SketchColors.surface,
            onRefresh: () => _refreshItems(),
            child: items.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: const [
                      SizedBox(height: 60),
                      SketchEmptyState(
                        icon: Icons.wifi_tethering_rounded,
                        color: SketchColors.lan,
                        fillColor: SketchColors.lanSoft,
                        message: '暂无传输记录\n下拉可刷新，点击右上角发本机文件或下方输入文本',
                      ),
                    ],
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: items.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 11),
                    itemBuilder: (context, i) {
                      final it = items[i];
                      final isSelf = (it.senderId != null && it.senderId!.isNotEmpty)
                          ? it.senderId == widget.appState.deviceId
                          : it.sender == widget.appState.deviceName;
                      final isSaved = it.savedToFiles || widget.appState.isLanItemSaved(it.id);
                      final isBusy = _busyItemIds.contains(it.id);
                      final isDeleting = _deletingItemIds.contains(it.id);

                      return SketchCard(
                        color: SketchColors.surface,
                        borderColor: isSelf ? SketchColors.lan : SketchColors.stroke,
                        accentStripeColor: isSelf ? SketchColors.lan : SketchColors.notes,
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: isSelf ? SketchColors.lan : SketchColors.notesSoft,
                                    borderRadius: BorderRadius.circular(5),
                                    border: isSelf ? null : Border.all(color: SketchColors.notes, width: 1.0),
                                  ),
                                  child: Text(
                                    isSelf ? '本机发出' : '远端发来',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: isSelf ? Colors.white : SketchColors.notes,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 7),
                                Expanded(
                                  child: Text(
                                    '${it.sender} · ${it.createdAt}',
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 11.5, color: SketchColors.muted),
                                  ),
                                ),
                                if (dev != null)
                                  IconButton(
                                    tooltip: '删除记录',
                                    visualDensity: VisualDensity.compact,
                                    icon: isDeleting
                                        ? const NestedSquareLoader(
                                            size: 16,
                                            outerColor: SketchColors.danger,
                                            innerColor: SketchColors.notes,
                                            strokeWidth: 1.8,
                                          )
                                        : const Icon(Icons.delete_outline, size: 18, color: SketchColors.muted),
                                    onPressed: isDeleting ? null : () => _confirmDeleteLanItem(dev, it),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            if (it.kind == 'file') ...[
                              Text(
                                '${it.fileName ?? '未命名文件'} ${it.sizeText != null ? '(${it.sizeText})' : ''}',
                                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: SketchColors.ink),
                              ),
                              if ((it.project?.isNotEmpty ?? false) || (it.version?.isNotEmpty ?? false)) ...[
                                const SizedBox(height: 2),
                                Text(
                                  [it.project, it.version].where((s) => s != null && s.isNotEmpty).join(' · '),
                                  style: const TextStyle(fontSize: 11.5, color: SketchColors.muted),
                                ),
                              ],
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                children: [
                                  if (dev != null)
                                    OutlinedButton.icon(
                                      onPressed: isBusy ? null : () => _downloadAndOpen(dev, it),
                                      icon: isBusy
                                          ? const NestedSquareLoader(size: 14, strokeWidth: 1.7)
                                          : const Icon(Icons.open_in_new_rounded, size: 16, color: SketchColors.lan),
                                      label: const Text('下载 / 打开', style: TextStyle(fontSize: 12)),
                                    ),
                                  if (dev != null)
                                    FilledButton.tonalIcon(
                                      style: FilledButton.styleFrom(
                                        backgroundColor: isSaved ? SketchColors.photoSoft : SketchColors.lanSoft,
                                        foregroundColor: isSaved ? SketchColors.photo : SketchColors.lan,
                                      ),
                                      onPressed: (isSaved || isBusy) ? null : () => _downloadAndSaveToManager(dev, it),
                                      icon: Icon(isSaved ? Icons.check : Icons.folder_copy_outlined, size: 16),
                                      label: Text(isSaved ? '已下载入库' : '下载存入文件管理', style: const TextStyle(fontSize: 12)),
                                    ),
                                ],
                              ),
                            ] else
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: SelectableText(
                                      it.text ?? '',
                                      style: const TextStyle(
                                        fontSize: 13,
                                        height: 1.48,
                                        fontFamily: 'monospace',
                                        color: SketchColors.ink,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '复制文本',
                                    icon: const Icon(Icons.copy, size: 18, color: SketchColors.lan),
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
        ),

        Container(
          decoration: const BoxDecoration(
            color: SketchColors.surface,
            border: Border(top: BorderSide(color: SketchColors.stroke, width: 1.4)),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 12, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    onPressed: _openFileManagerPicker,
                    tooltip: '从文件管理选择发送',
                    icon: const Icon(Icons.folder_copy_outlined, color: SketchColors.files),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _textCtrl,
                      minLines: 1,
                      maxLines: 5,
                      keyboardType: TextInputType.multiline,
                      decoration: const InputDecoration(
                        hintText: '输入 IP、账号或多行命令...',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _sendingText ? null : _sendText,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(64, 44),
                      backgroundColor: SketchColors.lan,
                    ),
                    child: _sendingText
                        ? const NestedSquareLoader(
                            size: 18,
                            outerColor: Colors.white,
                            innerColor: SketchColors.notesSoft,
                            strokeWidth: 1.9,
                          )
                        : const Text('发送'),
                  ),
                ],
              ),
            ),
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
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 44),
                backgroundColor: SketchColors.lan,
              ),
              onPressed: _scanning ? null : () => _discoverDevices(),
              icon: _scanning
                  ? const NestedSquareLoader(
                      size: 16,
                      outerColor: Colors.white,
                      innerColor: SketchColors.notesSoft,
                      strokeWidth: 1.8,
                    )
                  : const Icon(Icons.radar, size: 18),
              label: Text(_scanning ? '正在扫描...' : '扫描局域网终端'),
            ),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 44),
                backgroundColor: SketchColors.notesSoft,
                foregroundColor: SketchColors.notes,
              ),
              onPressed: _scanQrAndConnect,
              icon: const Icon(Icons.qr_code_scanner, size: 18),
              label: const Text('扫码连接'),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
              onPressed: _addManualDevice,
              icon: const Icon(Icons.add, size: 18, color: SketchColors.lan),
              label: const Text('手动 IP'),
            ),
          ],
        ),
        if (_localLanIps.isNotEmpty) ...[
          const SizedBox(height: 10),
          SketchCard(
            radius: 12,
            borderColor: SketchColors.softLine,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                const Icon(Icons.wifi_rounded, size: 16, color: SketchColors.lan),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '本机局域网 IP：${_localLanIps.join(' / ')}',
                    style: const TextStyle(fontSize: 12, color: SketchColors.ink, fontFamily: 'monospace'),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (_scanStatus != null) ...[
          const SizedBox(height: 10),
          SketchLoadingBanner(
            label: _scanStatus!,
            accentColor: SketchColors.lan,
            fillColor: SketchColors.lanSoft,
          ),
        ],
        const SizedBox(height: 14),
        if (devices.isEmpty)
          SketchCard(
            margin: const EdgeInsets.only(top: 6),
            accentStripeColor: SketchColors.lan,
            padding: const EdgeInsets.all(16),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '暂无局域网终端',
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: SketchColors.ink),
                ),
                SizedBox(height: 6),
                Text(
                  '1. 确认 Windows 端已运行「小华实施」局域网终端\n'
                  '2. 手机与电脑连接同一 Wi-Fi 或同一热点（手机热点/电脑热点均可）\n'
                  '3. 若 Windows 弹出防火墙提示，请勾选允许访问专用/公用网络\n'
                  '4. 推荐点击「扫码连接」直接扫描电脑端二维码（自动带入配对码 PIN），或用「手动 IP」连接',
                  style: TextStyle(fontSize: 12, height: 1.65, color: SketchColors.muted),
                ),
              ],
            ),
          )
        else
          for (int i = 0; i < devices.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: SketchCard(
                borderColor: i == widget.appState.activeLanDeviceIndex ? SketchColors.lan : SketchColors.stroke,
                accentStripeColor: _onlineKeys.contains(_deviceKey(devices[i]))
                    ? SketchColors.photo
                    : SketchColors.softLine,
                child: ListTile(
                  leading: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _onlineKeys.contains(_deviceKey(devices[i]))
                          ? SketchColors.photo
                          : SketchColors.softLine,
                    ),
                  ),
                  minLeadingWidth: 16,
                  title: Text(devices[i].name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                  subtitle: Text(
                    '${devices[i].baseUrl}${devices[i].pin.isNotEmpty ? ' · 已配对' : ''}${_onlineKeys.contains(_deviceKey(devices[i])) ? ' · 在线' : ''}',
                    style: const TextStyle(fontSize: 12, color: SketchColors.muted, fontFamily: 'monospace'),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (i == widget.appState.activeLanDeviceIndex)
                        const Icon(Icons.check_circle, size: 18, color: SketchColors.lan),
                      IconButton(
                        tooltip: '移除设备',
                        icon: const Icon(Icons.delete_outline, size: 20, color: SketchColors.muted),
                        onPressed: () => _confirmDeleteDevice(i, devices[i]),
                      ),
                    ],
                  ),
                  onTap: () {
                    widget.appState.selectLanDevice(i);
                    setState(() => _tab = 0);
                    _connectSseForActiveDevice();
                    _refreshItems();
                  },
                ),
              ),
            ),
      ],
    );
  }
}
