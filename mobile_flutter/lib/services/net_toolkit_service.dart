import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

class SubnetResult {
  final String inputIp;
  final int prefix;
  final String network;
  final String broadcast;
  final String subnetMask;
  final String wildcardMask;
  final String firstHost;
  final String lastHost;
  final int totalAddresses;
  final int usableHosts;
  final String ipClass;
  final bool isPrivate;

  const SubnetResult({
    required this.inputIp,
    required this.prefix,
    required this.network,
    required this.broadcast,
    required this.subnetMask,
    required this.wildcardMask,
    required this.firstHost,
    required this.lastHost,
    required this.totalAddresses,
    required this.usableHosts,
    required this.ipClass,
    required this.isPrivate,
  });

  String get cidr => '$network/$prefix';

  String toSummaryText() => [
        '网段: $cidr ($ipClass · ${isPrivate ? "私网" : "公网"})',
        '子网掩码: $subnetMask (反掩码 $wildcardMask)',
        '可用范围: $firstHost ~ $lastHost',
        '可用主机数: $usableHosts (总地址 $totalAddresses)',
        '广播地址: $broadcast',
      ].join('\n');
}

class PoeBudgetResult {
  final int afCount;
  final int atCount;
  final int btCount;
  final double totalWatts;
  final double switchBudgetWatts;
  final double usageRatio;
  final bool overloaded;
  final double recommendedMinWatts;

  const PoeBudgetResult({
    required this.afCount,
    required this.atCount,
    required this.btCount,
    required this.totalWatts,
    required this.switchBudgetWatts,
    required this.usageRatio,
    required this.overloaded,
    required this.recommendedMinWatts,
  });
}

class StorageCalcResult {
  final int cameras;
  final double bitrateMbps;
  final int days;
  final bool includeAudio;
  final double totalGB;
  final double totalTB;
  final double dailyGB;
  final double totalBandwidthMbps;
  final int recommended8TBDisks;

  const StorageCalcResult({
    required this.cameras,
    required this.bitrateMbps,
    required this.days,
    required this.includeAudio,
    required this.totalGB,
    required this.totalTB,
    required this.dailyGB,
    required this.totalBandwidthMbps,
    required this.recommended8TBDisks,
  });
}

class PortProbeResult {
  final String host;
  final int port;
  final bool open;
  final int? latencyMs;
  final String serviceHint;
  final String? error;

  const PortProbeResult({
    required this.host,
    required this.port,
    required this.open,
    this.latencyMs,
    required this.serviceHint,
    this.error,
  });
}

class HostProbeSummary {
  final String host;
  final int port;
  final int latencyMs;

  const HostProbeSummary({
    required this.host,
    required this.port,
    required this.latencyMs,
  });
}

class FieldTextExtraction {
  final List<String> ips;
  final List<String> vlans;
  final List<String> macs;
  final List<String> credentials;
  final List<String> todos;

  const FieldTextExtraction({
    required this.ips,
    required this.vlans,
    required this.macs,
    required this.credentials,
    required this.todos,
  });

  bool get isEmpty =>
      ips.isEmpty && vlans.isEmpty && macs.isEmpty && credentials.isEmpty && todos.isEmpty;

  String toStructuredSummary() {
    final parts = <String>[];
    if (ips.isNotEmpty) parts.add('IP/网段: ${ips.join(', ')}');
    if (vlans.isNotEmpty) parts.add('VLAN: ${vlans.join(', ')}');
    if (macs.isNotEmpty) parts.add('MAC: ${macs.join(', ')}');
    if (credentials.isNotEmpty) parts.add('账号线索: ${credentials.join(' ; ')}');
    if (todos.isNotEmpty) parts.add('识别待办:\n${todos.map((t) => '- [ ] $t').join('\n')}');
    return parts.join('\n');
  }
}

/// Pure-Dart offline engineering toolkit for subnet planning, PoE/storage calculation,
/// TCP socket probing, vendor CLI generation, and regex field-note extraction.
class NetToolkitService {
  NetToolkitService._();

  static const Map<int, String> commonPortHints = {
    22: 'SSH',
    23: 'Telnet',
    53: 'DNS',
    80: 'HTTP',
    443: 'HTTPS',
    554: 'RTSP 监控流',
    161: 'SNMP',
    3389: 'RDP 远程桌面',
    8000: '海康/设备管理',
    8080: 'HTTP 备用',
    8765: '小华电脑终端',
    37777: '大华 SDK',
  };

  static const List<String> vendors = ['huawei', 'h3c', 'ruijie', 'cisco'];

  static String vendorLabel(String v) {
    switch (v) {
      case 'huawei':
        return '华为 VRP';
      case 'h3c':
        return '华三 Comware';
      case 'ruijie':
        return '锐捷 RGOS';
      case 'cisco':
        return '思科 IOS';
      default:
        return v;
    }
  }

  static const Map<String, String> cliTemplates = {
    'vlan_batch': '批量创建 VLAN',
    'trunk_port': '上联 Trunk 放行',
    'dhcp_pool': 'DHCP 地址池',
    'ssh_init': '启用 SSH 安全登录',
    'static_route': '默认/静态路由',
  };

  static int? _ipv4ToInt(String raw) {
    final parts = raw.trim().split('.');
    if (parts.length != 4) return null;
    int value = 0;
    for (final p in parts) {
      final octet = int.tryParse(p);
      if (octet == null || octet < 0 || octet > 255) return null;
      value = (value << 8) | octet;
    }
    return value & 0xFFFFFFFF;
  }

  static String _intToIpv4(int val) {
    return '${(val >> 24) & 0xFF}.${(val >> 16) & 0xFF}.${(val >> 8) & 0xFF}.${val & 0xFF}';
  }

  static bool _isPrivate(int ipInt) {
    final a = (ipInt >> 24) & 0xFF;
    final b = (ipInt >> 16) & 0xFF;
    if (a == 10) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
    return false;
  }

  static String _classify(int ipInt) {
    final a = (ipInt >> 24) & 0xFF;
    if (a < 128) return 'A 类';
    if (a < 192) return 'B 类';
    if (a < 224) return 'C 类';
    if (a < 240) return 'D 类 (组播)';
    return 'E 类 (保留)';
  }

  /// Calculates IPv4 CIDR subnet boundaries and host counts.
  static SubnetResult? calculateSubnet(String ipInput, int prefix) {
    final ipInt = _ipv4ToInt(ipInput);
    if (ipInt == null) return null;
    final p = prefix.clamp(0, 32);
    final mask = p == 0 ? 0 : ((0xFFFFFFFF << (32 - p)) & 0xFFFFFFFF);
    final wildcard = (~mask) & 0xFFFFFFFF;
    final network = ipInt & mask;
    final broadcast = network | wildcard;
    final total = p == 0 ? 4294967296 : (1 << (32 - p));

    int usable;
    int first;
    int last;
    if (p == 32) {
      usable = 1;
      first = network;
      last = network;
    } else if (p == 31) {
      usable = 2;
      first = network;
      last = broadcast;
    } else {
      usable = math.max(0, total - 2);
      first = (network + 1) & 0xFFFFFFFF;
      last = (broadcast - 1) & 0xFFFFFFFF;
    }

    return SubnetResult(
      inputIp: _intToIpv4(ipInt),
      prefix: p,
      network: _intToIpv4(network),
      broadcast: _intToIpv4(broadcast),
      subnetMask: _intToIpv4(mask),
      wildcardMask: _intToIpv4(wildcard),
      firstHost: _intToIpv4(first),
      lastHost: _intToIpv4(last),
      totalAddresses: total,
      usableHosts: usable,
      ipClass: _classify(ipInt),
      isPrivate: _isPrivate(ipInt),
    );
  }

  /// Splits a subnet into smaller child subnets (capped at 16 returned entries for readability).
  static List<SubnetResult> splitSubnet(String ipInput, int prefix, int targetPrefix) {
    final base = calculateSubnet(ipInput, prefix);
    if (base == null) return const [];
    final src = prefix.clamp(0, 30);
    final dst = targetPrefix.clamp(src + 1, 32);
    final count = math.min(16, 1 << (dst - src));
    final blockSize = 1 << (32 - dst);
    final baseNet = _ipv4ToInt(base.network)!;
    final results = <SubnetResult>[];
    for (int i = 0; i < count; i++) {
      final childIp = _intToIpv4((baseNet + i * blockSize) & 0xFFFFFFFF);
      final r = calculateSubnet(childIp, dst);
      if (r != null) results.add(r);
    }
    return results;
  }

  /// Calculates IEEE 802.3af/at/bt PoE power budget.
  static PoeBudgetResult calculatePoeBudget({
    required int afCount,
    required int atCount,
    required int btCount,
    required double switchBudgetWatts,
  }) {
    final af = math.max(0, afCount);
    final at = math.max(0, atCount);
    final bt = math.max(0, btCount);
    // Standard maximum PSE allocations: af=15.4W, at=30.0W, bt=60.0W (Type 3)
    final total = af * 15.4 + at * 30.0 + bt * 60.0;
    final budget = math.max(1.0, switchBudgetWatts);
    return PoeBudgetResult(
      afCount: af,
      atCount: at,
      btCount: bt,
      totalWatts: total,
      switchBudgetWatts: budget,
      usageRatio: total / budget,
      overloaded: total > budget,
      recommendedMinWatts: (total * 1.2).ceilToDouble(),
    );
  }

  /// Estimates CCTV NVR storage usage and recommended 8TB surveillance drives (10% filesystem overhead).
  static StorageCalcResult calculateVideoStorage({
    required int cameras,
    required double bitrateMbps,
    required int days,
    bool includeAudio = false,
  }) {
    final cams = math.max(1, cameras);
    final rate = math.max(0.2, bitrateMbps) + (includeAudio ? 0.128 : 0.0);
    final d = math.max(1, days);
    final totalBw = cams * rate;
    // bytes per second * 86400s / 1e9 * 1.05 overhead (using decimal GB for HDD marketing match)
    final dailyGB = (totalBw * 1000000.0 / 8.0) * 86400.0 / 1000000000.0 * 1.05;
    final totalGB = dailyGB * d;
    final totalTB = totalGB / 1000.0;
    const usablePer8TB = 7.2; // 8TB formatted ≈ 7.27TiB
    final disks = math.max(1, (totalTB / usablePer8TB).ceil());
    return StorageCalcResult(
      cameras: cams,
      bitrateMbps: bitrateMbps,
      days: d,
      includeAudio: includeAudio,
      totalGB: totalGB,
      totalTB: totalTB,
      dailyGB: dailyGB,
      totalBandwidthMbps: totalBw,
      recommended8TBDisks: disks,
    );
  }

  /// Performs a real TCP socket connection probe with latency measurement.
  static Future<PortProbeResult> probeTcpPort(
    String host,
    int port, {
    Duration timeout = const Duration(milliseconds: 1200),
  }) async {
    final cleanHost = host.trim();
    final hint = commonPortHints[port] ?? 'TCP/$port';
    if (cleanHost.isEmpty || port <= 0 || port > 65535) {
      return PortProbeResult(host: cleanHost, port: port, open: false, serviceHint: hint, error: '地址或端口无效');
    }
    final sw = Stopwatch()..start();
    Socket? sock;
    try {
      sock = await Socket.connect(cleanHost, port, timeout: timeout);
      sw.stop();
      return PortProbeResult(
        host: cleanHost,
        port: port,
        open: true,
        latencyMs: sw.elapsedMilliseconds,
        serviceHint: hint,
      );
    } on SocketException catch (e) {
      sw.stop();
      return PortProbeResult(
        host: cleanHost,
        port: port,
        open: false,
        serviceHint: hint,
        error: e.message.isEmpty ? '连接被拒绝' : e.message,
      );
    } on TimeoutException {
      sw.stop();
      return PortProbeResult(
        host: cleanHost,
        port: port,
        open: false,
        serviceHint: hint,
        error: '连接超时',
      );
    } catch (e) {
      sw.stop();
      return PortProbeResult(
        host: cleanHost,
        port: port,
        open: false,
        serviceHint: hint,
        error: e.toString(),
      );
    } finally {
      sock?.destroy();
    }
  }

  static Future<List<PortProbeResult>> probePorts(
    String host,
    List<int> ports, {
    Duration timeout = const Duration(milliseconds: 1200),
  }) async {
    final uniquePorts = ports.where((p) => p > 0 && p <= 65535).toSet().toList()..sort();
    return Future.wait(uniquePorts.map((p) => probeTcpPort(host, p, timeout: timeout)));
  }

  static Future<List<HostProbeSummary>> quickScanSubnet(
    String subnetPrefix, {
    int port = 80,
    int startHost = 1,
    int endHost = 32,
    Duration timeout = const Duration(milliseconds: 450),
  }) async {
    final parts = subnetPrefix.trim().split('.');
    if (parts.length < 3) return const [];
    final prefix3 = '${parts[0]}.${parts[1]}.${parts[2]}';
    final s = startHost.clamp(1, 254);
    final e = endHost.clamp(s, 254);
    final found = <HostProbeSummary>[];
    final futures = <Future<void>>[];
    for (int h = s; h <= e; h++) {
      final ip = '$prefix3.$h';
      futures.add(() async {
        final res = await probeTcpPort(ip, port, timeout: timeout);
        if (res.open) {
          found.add(HostProbeSummary(host: ip, port: port, latencyMs: res.latencyMs ?? 0));
        }
      }());
    }
    await Future.wait(futures);
    found.sort((a, b) => a.host.compareTo(b.host));
    return found;
  }

  /// Generates copy-ready switch/router CLI configuration snippets across major vendors.
  static String generateCliSnippet({
    required String vendor,
    required String template,
    required Map<String, String> params,
  }) {
    final vlans = (params['vlans']?.trim().isNotEmpty == true ? params['vlans']!.trim() : '10 20 30');
    final vlanComma = vlans.replaceAll(RegExp(r'\s+'), ',');
    final iface = (params['interface']?.trim().isNotEmpty == true ? params['interface']!.trim() : 'GigabitEthernet0/0/1');
    final pool = (params['pool']?.trim().isNotEmpty == true ? params['pool']!.trim() : 'VLAN10_POOL');
    final network = (params['network']?.trim().isNotEmpty == true ? params['network']!.trim() : '192.168.10.0');
    final mask = (params['mask']?.trim().isNotEmpty == true ? params['mask']!.trim() : '255.255.255.0');
    final gateway = (params['gateway']?.trim().isNotEmpty == true ? params['gateway']!.trim() : '192.168.10.1');
    final user = (params['user']?.trim().isNotEmpty == true ? params['user']!.trim() : 'ops_admin');
    final nexthop = (params['nexthop']?.trim().isNotEmpty == true ? params['nexthop']!.trim() : '10.0.0.254');

    switch (template) {
      case 'vlan_batch':
        switch (vendor) {
          case 'huawei':
            return 'system-view\nvlan batch $vlans\nreturn\nsave';
          case 'h3c':
            return 'system-view\nvlan $vlans\nreturn\nsave force';
          case 'ruijie':
            return 'configure terminal\nvlan range $vlanComma\nend\nwrite';
          default:
            return 'configure terminal\nvlan $vlanComma\nexit\nend\nwrite memory';
        }
      case 'trunk_port':
        switch (vendor) {
          case 'huawei':
            return 'system-view\ninterface $iface\n port link-type trunk\n port trunk allow-pass vlan $vlans\n description Uplink_Trunk\nreturn\nsave';
          case 'h3c':
            return 'system-view\ninterface $iface\n port link-type trunk\n port trunk permit vlan $vlans\n description Uplink_Trunk\nreturn\nsave force';
          case 'ruijie':
            return 'configure terminal\ninterface $iface\n switchport mode trunk\n switchport trunk allowed vlan add $vlanComma\n description Uplink_Trunk\nend\nwrite';
          default:
            return 'configure terminal\ninterface $iface\n switchport trunk encapsulation dot1q\n switchport mode trunk\n switchport trunk allowed vlan $vlanComma\n description Uplink_Trunk\nend\nwrite memory';
        }
      case 'dhcp_pool':
        switch (vendor) {
          case 'huawei':
            return 'system-view\ndhcp enable\nip pool $pool\n gateway-list $gateway\n network $network mask $mask\n dns-list 223.5.5.5 119.29.29.29\n lease day 1\nreturn\nsave';
          case 'h3c':
            return 'system-view\ndhcp enable\ndhcp server ip-pool $pool\n gateway-list $gateway\n network $network mask $mask\n dns-list 223.5.5.5\nreturn\nsave force';
          case 'ruijie':
            return 'configure terminal\nservice dhcp\nip dhcp pool $pool\n network $network $mask\n default-router $gateway\n dns-server 223.5.5.5\nend\nwrite';
          default:
            return 'configure terminal\nip dhcp pool $pool\n network $network $mask\n default-router $gateway\n dns-server 223.5.5.5\nend\nwrite memory';
        }
      case 'ssh_init':
        switch (vendor) {
          case 'huawei':
            return 'system-view\nrsa local-key-pair create\naaa\n local-user $user password irreversible-cipher <STRONG_PASS>\n local-user $user privilege level 15\n local-user $user service-type ssh\nquit\nstelnet server enable\nuser-interface vty 0 4\n authentication-mode aaa\n protocol inbound ssh\nreturn\nsave';
          case 'h3c':
            return 'system-view\npublic-key local create rsa\nssh server enable\nlocal-user $user class manage\n password simple <STRONG_PASS>\n service-type ssh\n authorization-attribute user-role network-admin\nline vty 0 4\n authentication-mode scheme\n protocol inbound ssh\nreturn\nsave force';
          case 'ruijie':
            return 'configure terminal\nenable service ssh-server\nusername $user privilege 15 secret <STRONG_PASS>\nline vty 0 4\n login local\n transport input ssh\nend\nwrite';
          default:
            return 'configure terminal\nip domain-name fieldkit.local\ncrypto key generate rsa modulus 2048\nip ssh version 2\nusername $user privilege 15 secret <STRONG_PASS>\nline vty 0 4\n login local\n transport input ssh\nend\nwrite memory';
        }
      case 'static_route':
      default:
        switch (vendor) {
          case 'huawei':
          case 'h3c':
            return 'system-view\nip route-static 0.0.0.0 0.0.0.0 $nexthop\nreturn\nsave';
          case 'ruijie':
          default:
            return 'configure terminal\nip route 0.0.0.0 0.0.0.0 $nexthop\nend\nwrite memory';
        }
    }
  }

  /// Offline heuristic extractor for IPv4/CIDR, VLAN IDs, MAC addresses, credentials, and todo lines.
  static FieldTextExtraction parseFieldText(String raw) {
    final ips = <String>[];
    final ipRegex = RegExp(r'\b(?:\d{1,3}\.){3}\d{1,3}(?:/\d{1,2})?\b');
    for (final m in ipRegex.allMatches(raw)) {
      final candidate = m.group(0)!;
      final ipOnly = candidate.split('/').first;
      if (_ipv4ToInt(ipOnly) != null && !ips.contains(candidate)) {
        ips.add(candidate);
      }
    }

    final vlans = <String>[];
    final vlanRegex = RegExp(r'(?:vlan|VLAN)\s*[:=]?\s*(\d{1,4})');
    for (final m in vlanRegex.allMatches(raw)) {
      final v = 'VLAN ${m.group(1)}';
      if (!vlans.contains(v)) vlans.add(v);
    }

    final macs = <String>[];
    final macRegex = RegExp(r'\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b|\b(?:[0-9A-Fa-f]{4}-){2}[0-9A-Fa-f]{4}\b');
    for (final m in macRegex.allMatches(raw)) {
      final v = m.group(0)!.toUpperCase();
      if (!macs.contains(v)) macs.add(v);
    }

    final credentials = <String>[];
    final credRegex = RegExp(r'(?:账号|用户|user(?:name)?|admin)\s*[:：=]?\s*([A-Za-z0-9._-]+)\s*[/\s,;，；]+\s*([^\s,;，；]+)', caseSensitive: false);
    for (final m in credRegex.allMatches(raw)) {
      final hint = '${m.group(1)} / ${m.group(2)}';
      if (!credentials.contains(hint)) credentials.add(hint);
    }

    final todos = <String>[];
    final todoMarkers = RegExp(r'^(?:待办|TODO|todo|需|记得|复核|补齐|整改|确认|检查|明日|明天)');
    for (final line in raw.split('\n')) {
      final clean = line.trim().replaceFirst(RegExp(r'^[-*•\[\] ]+'), '');
      if (clean.length < 3) continue;
      if (todoMarkers.hasMatch(clean) || line.contains('[ ]') || clean.contains('待整改') || clean.contains('待确认')) {
        if (!todos.contains(clean)) todos.add(clean);
      }
    }

    return FieldTextExtraction(
      ips: ips,
      vlans: vlans,
      macs: macs,
      credentials: credentials,
      todos: todos,
    );
  }
}
