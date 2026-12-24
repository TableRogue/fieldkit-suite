import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fieldkit_toolbox/models/models.dart';
import 'package:fieldkit_toolbox/services/lan_service.dart';

void main() {
  test('parseEndpoint handles bare IP, host:port, full URL, and Chinese punctuation', () {
    final p1 = LanService.parseEndpoint('192.168.1.100');
    expect(p1, isNotNull);
    expect(p1!.host, '192.168.1.100');
    expect(p1.port, 8765);

    final p2 = LanService.parseEndpoint('192.168.1.100:9090');
    expect(p2!.host, '192.168.1.100');
    expect(p2.port, 9090);

    final p3 = LanService.parseEndpoint('http://192.168.211.199:8765/');
    expect(p3!.host, '192.168.211.199');
    expect(p3.port, 8765);

    final p4 = LanService.parseEndpoint(' 192。168。10。5：8888 ');
    expect(p4!.host, '192.168.10.5');
    expect(p4.port, 8888);

    expect(LanService.parseEndpoint(''), isNull);
    expect(LanService.parseEndpoint('   '), isNull);
  });

  test('broadcast targets and subnet probe candidates prioritize gateway and nearby hosts', () {
    expect(
      LanService.buildBroadcastTargets('192.168.211.50'),
      containsAll(['192.168.211.255', '255.255.255.255']),
    );
    expect(
      LanService.buildBroadcastTargets('172.20.10.3'),
      containsAll(['172.20.10.15', '172.20.10.255', '255.255.255.255']),
    );

    final hotspotCandidates = LanService.buildSubnetProbeCandidates('172.20.10.2');
    expect(hotspotCandidates.length, 13);
    expect(hotspotCandidates.contains('172.20.10.1'), isTrue);
    expect(hotspotCandidates.contains('172.20.10.2'), isFalse);
    expect(hotspotCandidates.contains('172.20.10.15'), isFalse);

    final lanCandidates = LanService.buildSubnetProbeCandidates('192.168.137.42');
    expect(lanCandidates.length, 253);
    expect(lanCandidates.first, '192.168.137.1');
    expect(lanCandidates.contains('192.168.137.42'), isFalse);
    expect(lanCandidates.indexOf('192.168.137.41'), lessThan(5));

    expect(LanService.buildSubnetProbeCandidates('8.8.8.8'), isEmpty);
    expect(LanService.buildSubnetProbeCandidates('169.254.1.2'), isEmpty);
  });

  test('parseDiscoveryDatagram prefers real UDP sender IP over virtual NIC payload IP', () {
    final payload = utf8.encode(
      jsonEncode({
        'deviceName': '工勘终端-PC',
        'ip': '172.23.64.1',
        'port': 8765,
        'version': '0.1.1',
      }),
    );
    final dev = LanService.parseDiscoveryDatagram(
      payload,
      InternetAddress('192.168.211.199'),
    );
    expect(dev, isNotNull);
    expect(dev!.name, '工勘终端-PC');
    expect(dev.ip, '192.168.211.199');
    expect(dev.port, 8765);
  });

  test('pingDevice keeps reachable IP even if server advertises another IP and rejects non-hub JSON', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      if (req.uri.path == '/api/info') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode({
            'deviceName': '现场电脑',
            'ip': '172.23.64.1',
            'port': server.port,
            'version': '0.1.1',
          }),
        );
      } else {
        req.response.statusCode = HttpStatus.notFound;
      }
      await req.response.close();
    });

    final bogusServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    bogusServer.listen((req) async {
      req.response.headers.contentType = ContentType.json;
      req.response.write('{"hello":"world"}');
      await req.response.close();
    });

    try {
      final lan = LanService();
      final dev = await lan.pingDevice('http://127.0.0.1:${server.port}');
      expect(dev, isNotNull);
      expect(dev!.name, '现场电脑');
      expect(dev.ip, '127.0.0.1');
      expect(dev.port, server.port);

      final bogus = await lan.pingDevice('127.0.0.1', port: bogusServer.port);
      expect(bogus, isNull);
    } finally {
      await server.close(force: true);
      await bogusServer.close(force: true);
    }
  });

  test('discoverDevices finds devices via UDP probe and known-device HTTP fallback', () async {
    final udpResponder = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final sub = udpResponder.listen((event) {
      if (event != RawSocketEvent.read) return;
      while (true) {
        final dg = udpResponder.receive();
        if (dg == null) break;
        final text = utf8.decode(dg.data).trim();
        if (text == LanService.discoverMagic) {
          final reply = utf8.encode(
            jsonEncode({
              'deviceName': 'UDP-测试终端',
              'ip': '172.23.64.1',
              'port': 8765,
              'version': '0.1.1',
            }),
          );
          udpResponder.send(reply, dg.address, dg.port);
        }
      }
    });

    final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    httpServer.listen((req) async {
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'deviceName': 'HTTP-已知终端',
          'ip': '172.23.64.1',
          'port': httpServer.port,
          'version': '0.1.1',
        }),
      );
      await req.response.close();
    });

    try {
      final lan = LanService();
      final foundLive = <LanDevice>[];
      final results = await lan.discoverDevices(
        timeout: const Duration(milliseconds: 600),
        discoverPortOverride: udpResponder.port,
        beaconPortOverride: 0,
        enableSubnetScan: false,
        extraProbeTargets: const ['127.0.0.1'],
        knownDevices: [
          LanDevice(name: '旧名称', ip: '127.0.0.1', port: httpServer.port),
        ],
        onDeviceFound: foundLive.add,
      );

      expect(results.any((d) => d.name == 'UDP-测试终端' && d.ip == '127.0.0.1' && d.port == 8765), isTrue);
      expect(results.any((d) => d.name == 'HTTP-已知终端' && d.ip == '127.0.0.1' && d.port == httpServer.port), isTrue);
      expect(foundLive.length, results.length);
    } finally {
      await sub.cancel();
      udpResponder.close();
      await httpServer.close(force: true);
    }
  });
}
