import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import '../models/models.dart';

/// Client matching the Go `windows_lan_hub` LAN HTTP + UDP discovery protocol.
class LanService {
  static const int discoverPort = 8766;
  static const String discoverMagic = 'FIELDKIT_DISCOVER';

  Future<List<LanDevice>> discoverDevices({Duration timeout = const Duration(seconds: 2)}) async {
    final Map<String, LanDevice> found = {};
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;
      final sub = socket.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = socket?.receive();
          if (dg == null) return;
          try {
            final map = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
            final ip = map['ip']?.toString() ?? dg.address.address;
            final port = (map['port'] as num?)?.toInt() ?? 8765;
            final name = map['deviceName']?.toString() ?? 'Windows 终端';
            found['$ip:$port'] = LanDevice(name: name, ip: ip, port: port);
          } catch (_) {}
        }
      });

      socket.send(utf8.encode(discoverMagic), InternetAddress('255.255.255.255'), discoverPort);
      await Future.delayed(timeout);
      await sub.cancel();
    } catch (_) {
      // Broadcast may be unavailable in emulator/restricted networks; manual IP entry remains available.
    } finally {
      socket?.close();
    }
    return found.values.toList();
  }

  Future<LanDevice?> pingDevice(String ip, {int port = 8765}) async {
    try {
      final res = await http
          .get(Uri.parse('http://$ip:$port/api/info'))
          .timeout(const Duration(seconds: 3));
      if (res.statusCode == 200) {
        final map = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        return LanDevice(
          name: map['deviceName']?.toString() ?? 'Windows 终端',
          ip: map['ip']?.toString() ?? ip,
          port: (map['port'] as num?)?.toInt() ?? port,
        );
      }
    } catch (_) {}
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
  }) async {
    final req = http.MultipartRequest('POST', Uri.parse('${device.baseUrl}/api/upload'))
      ..fields['sender'] = sender
      ..fields['project'] = project
      ..fields['version'] = version
      ..files.add(await http.MultipartFile.fromPath('file', file.path));

    final streamed = await req.send().timeout(const Duration(seconds: 60));
    final body = await streamed.stream.bytesToString();
    if (streamed.statusCode != 201 && streamed.statusCode != 200) {
      throw HttpException('上传失败 (${streamed.statusCode})');
    }
    return LanTransferItem.fromJson(jsonDecode(body) as Map<String, dynamic>);
  }

  String downloadUrl(LanDevice device, String itemId) => '${device.baseUrl}/api/download/$itemId';
}
