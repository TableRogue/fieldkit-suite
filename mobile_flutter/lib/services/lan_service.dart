import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import '../models/models.dart';

class LanEndpoint {
  final String host;
  final int port;

  const LanEndpoint({required this.host, required this.port});
}

class _ProbeSender {
  final RawDatagramSocket socket;
  final List<InternetAddress> targets;

  const _ProbeSender({required this.socket, required this.targets});
}

/// Client matching the Go `windows_lan_hub` LAN HTTP + UDP discovery protocol.
class LanService {
  static const int defaultHttpPort = 8765;
  static const int discoverPort = 8766;
  static const int beaconPort = 8767;
  static const String discoverMagic = 'FIELDKIT_DISCOVER';

  /// Parses raw user input such as `192.168.1.100`, `192.168.1.100:9000`,
  /// `http://192.168.1.100:8765/`, or full-width Chinese punctuation variants.
  static LanEndpoint? parseEndpoint(String rawInput, {int defaultPort = defaultHttpPort}) {
    final cleaned = rawInput
        .trim()
        .replaceAll('：', ':')
        .replaceAll('。', '.')
        .replaceAll('／', '/');
    if (cleaned.isEmpty) return null;

    final safeDefaultPort = (defaultPort > 0 && defaultPort <= 65535) ? defaultPort : defaultHttpPort;
    final uri = Uri.tryParse(cleaned.contains('://') ? cleaned : 'http://$cleaned');
    if (uri == null || uri.host.trim().isEmpty) return null;

    final host = uri.host.trim();
    final port = (uri.hasPort && uri.port > 0 && uri.port <= 65535) ? uri.port : safeDefaultPort;
    return LanEndpoint(host: host, port: port);
  }

  /// Normalizes a raw IPv4 string (including IPv4-mapped IPv6 like `::ffff:192.168.1.1`).
  static String? normalizeIpv4(String? raw) {
    if (raw == null) return null;
    var s = raw.trim();
    if (s.toLowerCase().startsWith('::ffff:')) {
      s = s.substring(7);
    }
    final parts = s.split('.');
    if (parts.length != 4) return null;
    final octets = <int>[];
    for (final p in parts) {
      final v = int.tryParse(p);
      if (v == null || v < 0 || v > 255) return null;
      octets.add(v);
    }
    return '${octets[0]}.${octets[1]}.${octets[2]}.${octets[3]}';
  }

  /// Returns true if [ip] is an RFC1918 private LAN IPv4 address.
  static bool isPrivateLanIpv4(String ip) {
    final norm = normalizeIpv4(ip);
    if (norm == null) return false;
    final parts = norm.split('.').map(int.parse).toList();
    if (parts[0] == 192 && parts[1] == 168) return true;
    if (parts[0] == 10) return true;
    if (parts[0] == 172 && parts[1] >= 16 && parts[1] <= 31) return true;
    return false;
  }

  static bool isIgnoredInterfaceName(String name) {
    final lower = name.trim().toLowerCase();
    if (lower.isEmpty || lower == 'lo') return true;
    const prefixes = [
      'rmnet',
      'ccmni',
      'pdp_ip',
      'clat',
      'v4-rmnet',
      'tun',
      'utun',
      'ppp',
      'wg',
      'dummy',
      'ipsec',
      'awdl',
      'llw',
      'anpi',
    ];
    for (final p in prefixes) {
      if (lower.startsWith(p)) return true;
    }
    const keywords = [
      'tailscale',
      'zerotier',
      'wireguard',
      'vethernet',
      'vmware',
      'vmnet',
      'virtualbox',
      'docker',
      'clash',
      'mihomo',
      'sing-box',
      'meta',
    ];
    for (final kw in keywords) {
      if (lower.contains(kw)) return true;
    }
    return false;
  }

  /// Computes UDP broadcast targets for a given local IPv4 address.
  static List<String> buildBroadcastTargets(String localIp) {
    final norm = normalizeIpv4(localIp);
    if (norm == null) return const ['255.255.255.255'];
    final parts = norm.split('.').map(int.parse).toList();
    final targets = <String>{};
    if (parts[0] == 172 && parts[1] == 20 && parts[2] == 10) {
      // iOS Personal Hotspot uses a /28 subnet (172.20.10.0 - 172.20.10.15)
      targets.add('172.20.10.15');
    }
    targets.add('${parts[0]}.${parts[1]}.${parts[2]}.255');
    targets.add('255.255.255.255');
    return targets.toList();
  }

  /// Generates prioritized host IP candidates to probe on the same LAN subnet as [localIp].
  static List<String> buildSubnetProbeCandidates(String localIp) {
    final norm = normalizeIpv4(localIp);
    if (norm == null || !isPrivateLanIpv4(norm)) return const [];
    final parts = norm.split('.').map(int.parse).toList();
    final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
    final selfHost = parts[3];

    // iOS Personal Hotspot (/28): only .1 .. .14 are valid hosts
    if (parts[0] == 172 && parts[1] == 20 && parts[2] == 10) {
      return [
        for (int h = 1; h <= 14; h++)
          if (h != selfHost) '$prefix.$h',
      ];
    }

    final result = <String>[];
    final seen = <int>{selfHost};
    void addHost(int h) {
      if (h < 1 || h > 254 || !seen.add(h)) return;
      result.add('$prefix.$h');
    }

    // 1. Gateway (.1) first — hits Windows Mobile Hotspot (192.168.137.1) and router hosts immediately
    addHost(1);

    // 2. Spiral outward around our own IP — DHCP peers are frequently assigned nearby addresses
    for (int delta = 1; delta <= 254; delta++) {
      addHost(selfHost - delta);
      addHost(selfHost + delta);
    }
    return result;
  }

  /// Parses a UDP discovery reply or proactive beacon datagram.
  /// Prefers the actual UDP source IP over JSON `ip` to avoid unreachable virtual NIC IPs.
  static LanDevice? parseDiscoveryDatagram(List<int> data, InternetAddress senderAddress) {
    try {
      final decoded = jsonDecode(utf8.decode(data));
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);

      final rawName = map['deviceName']?.toString().trim() ?? '';
      final rawPort = (map['port'] as num?)?.toInt();
      if (rawName.isEmpty && rawPort == null) return null;

      final port = (rawPort != null && rawPort > 0 && rawPort <= 65535) ? rawPort : defaultHttpPort;
      final senderIp = normalizeIpv4(senderAddress.address);
      final payloadIp = normalizeIpv4(map['ip']?.toString());

      String? ip;
      if (senderIp != null && senderIp != '0.0.0.0') {
        ip = senderIp;
      } else if (payloadIp != null && payloadIp != '0.0.0.0') {
        ip = payloadIp;
      }
      if (ip == null) return null;

      return LanDevice(
        name: rawName.isNotEmpty ? rawName : 'Windows 终端',
        ip: ip,
        port: port,
      );
    } catch (_) {
      return null;
    }
  }

  /// Enumerates active non-loopback, non-VPN, private LAN IPv4 addresses on this phone.
  Future<List<String>> getLocalLanAddresses() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        includeLinkLocal: false,
        type: InternetAddressType.IPv4,
      );
      final preferred = <String>[];
      final secondary = <String>[];
      final seen = <String>{};

      for (final iface in interfaces) {
        if (isIgnoredInterfaceName(iface.name)) continue;
        final lower = iface.name.toLowerCase();
        final isWifiOrHotspot = lower.contains('wlan') ||
            lower.contains('wifi') ||
            lower.contains('en0') ||
            lower.contains('ap') ||
            lower.contains('bridge') ||
            lower.contains('eth') ||
            lower.contains('rndis') ||
            lower.contains('usb');

        for (final addr in iface.addresses) {
          final ip = normalizeIpv4(addr.address);
          if (ip == null || !isPrivateLanIpv4(ip) || !seen.add(ip)) continue;
          if (isWifiOrHotspot) {
            preferred.add(ip);
          } else {
            secondary.add(ip);
          }
        }
      }
      return [...preferred, ...secondary];
    } catch (_) {
      return const [];
    }
  }

  /// Discovers Windows LAN Hub terminals using 4 complementary strategies:
  /// 1) Immediate HTTP verification of previously saved devices
  /// 2) Multi-interface staggered UDP broadcast probes (:8766)
  /// 3) Passive listening for proactive Windows UDP beacons (:8767)
  /// 4) Parallel TCP/HTTP subnet scan fallback when UDP broadcast is blocked (iOS, hotspots, strict APs)
  Future<List<LanDevice>> discoverDevices({
    Duration timeout = const Duration(seconds: 3),
    List<LanDevice> knownDevices = const [],
    int defaultPort = defaultHttpPort,
    bool enableSubnetScan = true,
    int discoverPortOverride = discoverPort,
    int beaconPortOverride = beaconPort,
    List<String>? extraProbeTargets,
    void Function(LanDevice device)? onDeviceFound,
    void Function(String status)? onStatusChanged,
  }) async {
    final Map<String, LanDevice> found = {};
    int udpFoundCount = 0;

    void recordDevice(LanDevice dev, {required bool fromUdp}) {
      final key = '${dev.ip}:${dev.port}';
      final isNew = !found.containsKey(key);
      found[key] = dev;
      if (fromUdp) {
        udpFoundCount++;
      }
      if (isNew) {
        onDeviceFound?.call(dev);
      }
    }

    final localIps = await getLocalLanAddresses();
    onStatusChanged?.call(
      localIps.isEmpty ? '正在广播探测局域网终端...' : '正在通过 ${localIps.first} 探测局域网终端...',
    );

    final List<RawDatagramSocket> sockets = [];
    final List<StreamSubscription<RawSocketEvent>> subs = [];
    final List<_ProbeSender> probeSenders = [];
    final List<Future<void>> knownProbes = [];

    void attachSocket(RawDatagramSocket sock) {
      sockets.add(sock);
      final sub = sock.listen(
        (event) {
          if (event != RawSocketEvent.read) return;
          while (true) {
            final dg = sock.receive();
            if (dg == null) break;
            final dev = parseDiscoveryDatagram(dg.data, dg.address);
            if (dev != null) {
              recordDevice(dev, fromUdp: true);
            }
          }
        },
        onError: (_) {},
      );
      subs.add(sub);
    }

    // Strategy 1: Quickly verify any known/saved devices in parallel
    final seenKnown = <String>{};
    for (final known in knownDevices) {
      final ep = parseEndpoint(known.ip, defaultPort: known.port);
      if (ep == null) continue;
      final key = '${ep.host}:${ep.port}';
      if (!seenKnown.add(key)) continue;
      knownProbes.add(
        pingDevice(ep.host, port: ep.port, timeout: const Duration(milliseconds: 1200)).then((dev) {
          if (dev != null) {
            recordDevice(dev, fromUdp: false);
          }
        }),
      );
    }

    try {
      // Strategy 2: Bind UDP sockets on anyIPv4 + each local LAN interface
      try {
        final anySock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0, reuseAddress: true);
        anySock.broadcastEnabled = true;
        attachSocket(anySock);
        final targetSet = <String>{'255.255.255.255'};
        for (final ip in localIps) {
          targetSet.addAll(buildBroadcastTargets(ip));
        }
        if (extraProbeTargets != null) {
          targetSet.addAll(extraProbeTargets);
        }
        probeSenders.add(
          _ProbeSender(
            socket: anySock,
            targets: targetSet.map(InternetAddress.new).toList(),
          ),
        );
      } catch (_) {}

      for (final localIp in localIps) {
        try {
          final nicSock = await RawDatagramSocket.bind(InternetAddress(localIp), 0, reuseAddress: true);
          nicSock.broadcastEnabled = true;
          attachSocket(nicSock);
          final targetSet = <String>{...buildBroadcastTargets(localIp)};
          if (extraProbeTargets != null) {
            targetSet.addAll(extraProbeTargets);
          }
          probeSenders.add(
            _ProbeSender(
              socket: nicSock,
              targets: targetSet.map(InternetAddress.new).toList(),
            ),
          );
        } catch (_) {}
      }

      // Strategy 3: Passive listener for proactive Windows UDP beacons (:8767)
      if (beaconPortOverride > 0) {
        try {
          final beaconSock = await RawDatagramSocket.bind(
            InternetAddress.anyIPv4,
            beaconPortOverride,
            reuseAddress: true,
          );
          beaconSock.broadcastEnabled = true;
          attachSocket(beaconSock);
        } catch (_) {}
      }

      final probeBytes = utf8.encode(discoverMagic);
      void sendProbeBurst() {
        for (final sender in probeSenders) {
          for (final target in sender.targets) {
            try {
              sender.socket.send(probeBytes, target, discoverPortOverride);
            } catch (_) {}
          }
        }
      }

      final sw = Stopwatch()..start();
      sendProbeBurst();

      final initialWait = timeout < const Duration(milliseconds: 420)
          ? timeout
          : const Duration(milliseconds: 420);
      await Future.delayed(initialWait);
      sendProbeBurst();

      // Strategy 4: Fall back to fast parallel TCP + HTTP subnet probing if UDP produced no response
      Future<void>? subnetTask;
      if (enableSubnetScan && udpFoundCount == 0 && localIps.isNotEmpty) {
        onStatusChanged?.call('未收到 UDP 广播响应，正在深度扫描局域网网段...');
        final portsToScan = <int>{defaultPort};
        for (final d in knownDevices) {
          if (d.port > 0 && d.port <= 65535) {
            portsToScan.add(d.port);
          }
        }
        subnetTask = _scanSubnetsHttp(
          localIps: localIps.take(3).toList(),
          ports: portsToScan.toList(),
          skipKeys: found.keys.toSet(),
          onFound: (dev) => recordDevice(dev, fromUdp: false),
        );
      }

      final targetWindowMs = udpFoundCount > 0
          ? (timeout.inMilliseconds < 1100 ? timeout.inMilliseconds : 1100)
          : (timeout.inMilliseconds < 1700 ? timeout.inMilliseconds : 1700);

      for (final mark in const [850, 1300]) {
        if (mark >= targetWindowMs) break;
        final waitMs = mark - sw.elapsedMilliseconds;
        if (waitMs > 0) {
          await Future.delayed(Duration(milliseconds: waitMs));
        }
        sendProbeBurst();
      }

      final tailMs = targetWindowMs - sw.elapsedMilliseconds;
      if (tailMs > 0) {
        await Future.delayed(Duration(milliseconds: tailMs));
      }

      if (knownProbes.isNotEmpty) {
        await Future.wait(knownProbes);
      }
      if (subnetTask != null) {
        await subnetTask;
      }
    } finally {
      for (final sub in subs) {
        try {
          await sub.cancel();
        } catch (_) {}
      }
      for (final sock in sockets) {
        try {
          sock.close();
        } catch (_) {}
      }
    }

    return found.values.toList();
  }

  Future<void> _scanSubnetsHttp({
    required List<String> localIps,
    required List<int> ports,
    required Set<String> skipKeys,
    required void Function(LanDevice device) onFound,
    Duration maxDuration = const Duration(seconds: 4),
  }) async {
    final queue = <LanEndpoint>[];
    final queued = <String>{...skipKeys};

    for (final localIp in localIps) {
      final hosts = buildSubnetProbeCandidates(localIp);
      for (final port in ports) {
        for (final host in hosts) {
          final key = '$host:$port';
          if (queued.add(key)) {
            queue.add(LanEndpoint(host: host, port: port));
          }
        }
      }
    }
    if (queue.isEmpty) return;

    final client = http.Client();
    final sw = Stopwatch()..start();
    int cursor = 0;
    const maxWorkers = 56;
    final workerCount = queue.length < maxWorkers ? queue.length : maxWorkers;

    Future<void> worker() async {
      while (true) {
        if (sw.elapsed >= maxDuration) return;
        final idx = cursor++;
        if (idx >= queue.length) return;
        final ep = queue[idx];

        Socket? tcpSock;
        bool open = false;
        try {
          tcpSock = await Socket.connect(
            ep.host,
            ep.port,
            timeout: const Duration(milliseconds: 380),
          );
          open = true;
        } catch (_) {
          open = false;
        } finally {
          tcpSock?.destroy();
        }

        if (!open) continue;

        final dev = await pingDevice(
          ep.host,
          port: ep.port,
          timeout: const Duration(milliseconds: 1200),
          client: client,
        );
        if (dev != null) {
          onFound(dev);
        }
      }
    }

    try {
      await Future.wait(List.generate(workerCount, (_) => worker()));
    } finally {
      client.close();
    }
  }

  Future<LanDevice?> pingDevice(
    String ip, {
    int port = defaultHttpPort,
    Duration timeout = const Duration(seconds: 3),
    http.Client? client,
  }) async {
    final ep = parseEndpoint(ip, defaultPort: port);
    if (ep == null) return null;

    final ownClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      final res = await httpClient
          .get(Uri.parse('http://${ep.host}:${ep.port}/api/info'))
          .timeout(timeout);
      if (res.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(res.bodyBytes));
        if (decoded is! Map) return null;
        final map = Map<String, dynamic>.from(decoded);
        final rawName = map['deviceName']?.toString().trim() ?? '';
        final rawVersion = map['version']?.toString().trim() ?? '';
        if (rawName.isEmpty && rawVersion.isEmpty) return null;

        // Always keep the actually reachable host & port rather than letting a server virtual NIC IP overwrite it.
        return LanDevice(
          name: rawName.isNotEmpty ? rawName : 'Windows 终端',
          ip: ep.host,
          port: ep.port,
        );
      }
    } catch (_) {
    } finally {
      if (ownClient) {
        httpClient.close();
      }
    }
    return null;
  }

  Future<List<LanTransferItem>> fetchItems(LanDevice device) async {
    final res = await http
        .get(Uri.parse('${device.baseUrl}/api/items'))
        .timeout(const Duration(seconds: 5));
    if (res.statusCode != 200) {
      throw HttpException('读取记录失败 (${res.statusCode})');
    }
    final map = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final list = (map['items'] as List?) ?? [];
    return list.map((e) => LanTransferItem.fromJson(Map<String, dynamic>.from(e as Map))).toList();
  }

  Future<LanTransferItem> sendText(LanDevice device, {required String sender, required String text}) async {
    final res = await http
        .post(
          Uri.parse('${device.baseUrl}/api/text'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'sender': sender, 'text': text}),
        )
        .timeout(const Duration(seconds: 5));
    if (res.statusCode != 201 && res.statusCode != 200) {
      throw HttpException('发送失败 (${res.statusCode})');
    }
    return LanTransferItem.fromJson(jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>);
  }

  Future<LanTransferItem> uploadFile(
    LanDevice device, {
    required File file,
    required String sender,
    String project = '',
    String version = '',
    String? fileNameOverride,
    void Function(int sent, int total)? onProgress,
  }) async {
    final totalBytes = await file.length();
    final filename = (fileNameOverride != null && fileNameOverride.trim().isNotEmpty)
        ? fileNameOverride.trim()
        : file.path.split(Platform.pathSeparator).last;

    int sentBytes = 0;
    final rawStream = file.openRead();
    final countingStream = http.ByteStream(
      rawStream.transform(
        StreamTransformer<List<int>, List<int>>.fromHandlers(
          handleData: (chunk, sink) {
            sentBytes += chunk.length;
            onProgress?.call(sentBytes.clamp(0, totalBytes), totalBytes);
            sink.add(chunk);
          },
        ),
      ),
    );

    final req = http.MultipartRequest('POST', Uri.parse('${device.baseUrl}/api/upload'))
      ..fields['sender'] = sender
      ..fields['project'] = project
      ..fields['version'] = version
      ..files.add(
        http.MultipartFile(
          'file',
          countingStream,
          totalBytes,
          filename: filename,
        ),
      );

    final streamed = await req.send().timeout(const Duration(minutes: 10));
    final body = await streamed.stream.bytesToString();
    if (streamed.statusCode != 201 && streamed.statusCode != 200) {
      throw HttpException('上传失败 (${streamed.statusCode})');
    }
    return LanTransferItem.fromJson(jsonDecode(body) as Map<String, dynamic>);
  }

  Future<File> downloadFile(
    LanDevice device, {
    required String itemId,
    required File targetFile,
    void Function(int received, int total)? onProgress,
  }) async {
    final client = http.Client();
    IOSink? sink;
    try {
      final req = http.Request('GET', Uri.parse(downloadUrl(device, itemId)));
      final res = await client.send(req).timeout(const Duration(minutes: 10));
      if (res.statusCode != 200) {
        throw HttpException('下载失败 (${res.statusCode})');
      }
      final total = res.contentLength ?? -1;
      int received = 0;
      await targetFile.parent.create(recursive: true);
      sink = targetFile.openWrite();
      await for (final chunk in res.stream) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      return targetFile;
    } catch (_) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await targetFile.exists()) await targetFile.delete();
      } catch (_) {}
      rethrow;
    } finally {
      client.close();
    }
  }

  Future<void> deleteItem(LanDevice device, String itemId) async {
    final res = await http
        .delete(Uri.parse('${device.baseUrl}/api/items/$itemId'))
        .timeout(const Duration(seconds: 5));
    if (res.statusCode != 200 && res.statusCode != 204 && res.statusCode != 404) {
      throw HttpException('删除失败 (${res.statusCode})');
    }
  }

  /// Subscribes to the Windows LAN Hub SSE `/api/events` stream for real-time updates.
  LanSseConnection subscribeEvents(
    LanDevice device, {
    required void Function() onUpdate,
    void Function()? onConnected,
    void Function()? onDisconnected,
  }) {
    final conn = LanSseConnection._(
      device: device,
      onUpdate: onUpdate,
      onConnected: onConnected,
      onDisconnected: onDisconnected,
    );
    conn._start();
    return conn;
  }

  String downloadUrl(LanDevice device, String itemId) => '${device.baseUrl}/api/download/$itemId';

  /// Syncs an active project snapshot to the Windows Command Center (`/api/snapshot`).
  Future<Map<String, dynamic>> pushProjectSnapshot(LanDevice device, Map<String, dynamic> snapshot) async {
    final res = await http
        .post(
          Uri.parse('${device.baseUrl}/api/snapshot'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode(snapshot),
        )
        .timeout(const Duration(seconds: 6));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('同步项目快照失败 (HTTP ${res.statusCode})');
    }
    return Map<String, dynamic>.from(jsonDecode(res.body) as Map);
  }

  /// Fetches collaborative dispatch tasks from Windows Command Center (`/api/tasks`).
  Future<List<Map<String, dynamic>>> fetchSiteTasks(LanDevice device) async {
    final res = await http
        .get(Uri.parse('${device.baseUrl}/api/tasks'))
        .timeout(const Duration(seconds: 5));
    if (res.statusCode != 200) {
      throw Exception('获取协同任务失败 (HTTP ${res.statusCode})');
    }
    final decoded = jsonDecode(res.body) as Map<String, dynamic>;
    final raw = decoded['tasks'];
    if (raw is! List) return const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  /// Creates a new PC <-> Mobile collaborative task on Windows Command Center.
  Future<Map<String, dynamic>> createSiteTask(
    LanDevice device, {
    required String title,
    String project = '',
    String priority = 'normal',
  }) async {
    final res = await http
        .post(
          Uri.parse('${device.baseUrl}/api/tasks'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({
            'title': title.trim(),
            'project': project.trim(),
            'priority': priority,
            'source': 'mobile',
          }),
        )
        .timeout(const Duration(seconds: 5));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('创建协同任务失败 (HTTP ${res.statusCode})');
    }
    return Map<String, dynamic>.from(jsonDecode(res.body) as Map);
  }

  /// Toggles completion status of a collaborative task (`/api/tasks/{id}/toggle`).
  Future<void> toggleSiteTask(LanDevice device, String id) async {
    final res = await http
        .post(Uri.parse('${device.baseUrl}/api/tasks/$id/toggle'))
        .timeout(const Duration(seconds: 5));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('更新任务状态失败 (HTTP ${res.statusCode})');
    }
  }
}

class LanSseConnection {
  final LanDevice device;
  final void Function() onUpdate;
  final void Function()? onConnected;
  final void Function()? onDisconnected;

  http.Client? _client;
  StreamSubscription<String>? _sub;
  bool _closed = false;

  LanSseConnection._({
    required this.device,
    required this.onUpdate,
    this.onConnected,
    this.onDisconnected,
  });

  Future<void> _start() async {
    final client = http.Client();
    _client = client;
    try {
      final req = http.Request('GET', Uri.parse('${device.baseUrl}/api/events'))
        ..headers['Accept'] = 'text/event-stream';
      final res = await client.send(req).timeout(const Duration(seconds: 6));
      if (_closed) {
        client.close();
        return;
      }
      if (res.statusCode != 200) {
        _handleDisconnect();
        return;
      }
      onConnected?.call();
      _sub = res.stream.transform(utf8.decoder).transform(const LineSplitter()).listen(
        (line) {
          if (_closed) return;
          if (line.startsWith('data:')) {
            final payload = line.substring(5).trim();
            if (payload == 'update') {
              onUpdate();
            }
          }
        },
        onError: (_) => _handleDisconnect(),
        onDone: _handleDisconnect,
        cancelOnError: true,
      );
    } catch (_) {
      _handleDisconnect();
    }
  }

  void _handleDisconnect() {
    if (_closed) return;
    close(notify: false);
    onDisconnected?.call();
  }

  void close({bool notify = false}) {
    if (_closed) return;
    _closed = true;
    _sub?.cancel();
    _sub = null;
    _client?.close();
    _client = null;
    if (notify) onDisconnected?.call();
  }
}

