import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fieldkit_toolbox/models/models.dart';
import 'package:fieldkit_toolbox/screens/blueprint_screen.dart';
import 'package:fieldkit_toolbox/screens/copilot_screen.dart';
import 'package:fieldkit_toolbox/screens/dashboard_screen.dart';
import 'package:fieldkit_toolbox/screens/home_screen.dart';
import 'package:fieldkit_toolbox/screens/inspection_screen.dart';
import 'package:fieldkit_toolbox/screens/net_toolkit_screen.dart';
import 'package:fieldkit_toolbox/screens/photo_annotate_screen.dart';
import 'package:fieldkit_toolbox/services/net_toolkit_service.dart';
import 'package:fieldkit_toolbox/services/report_generator_service.dart';
import 'package:fieldkit_toolbox/state/app_state.dart';
import 'package:fieldkit_toolbox/theme/sketch_theme.dart';
import 'package:fieldkit_toolbox/widgets/sketch_widgets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('NetToolkitService', () {
    test('CIDR subnet calculation and splitting', () {
      final res = NetToolkitService.calculateSubnet('10.10.20.11', 24)!;
      expect(res.network, '10.10.20.0');
      expect(res.broadcast, '10.10.20.255');
      expect(res.subnetMask, '255.255.255.0');
      expect(res.wildcardMask, '0.0.0.255');
      expect(res.firstHost, '10.10.20.1');
      expect(res.lastHost, '10.10.20.254');
      expect(res.usableHosts, 254);
      expect(res.isPrivate, isTrue);

      final splits = NetToolkitService.splitSubnet('10.10.20.0', 24, 26);
      expect(splits.length, 4);
      expect(splits.first.cidr, '10.10.20.0/26');
      expect(splits.last.cidr, '10.10.20.192/26');
    });

    test('PoE budget and CCTV storage calculations', () {
      final poeOk = NetToolkitService.calculatePoeBudget(
        afCount: 4,
        atCount: 2,
        btCount: 0,
        switchBudgetWatts: 240,
      );
      expect(poeOk.totalWatts, closeTo(121.6, 0.01));
      expect(poeOk.overloaded, isFalse);

      final poeOver = NetToolkitService.calculatePoeBudget(
        afCount: 0,
        atCount: 0,
        btCount: 4,
        switchBudgetWatts: 180,
      );
      expect(poeOver.overloaded, isTrue);
      expect(poeOver.recommendedMinWatts, greaterThanOrEqualTo(288));

      final storage = NetToolkitService.calculateVideoStorage(
        cameras: 16,
        bitrateMbps: 4,
        days: 30,
        includeAudio: true,
      );
      expect(storage.totalTB, greaterThan(15.0));
      expect(storage.recommended8TBDisks, greaterThanOrEqualTo(2));
    });

    test('CLI snippet generator and offline field text extraction', () {
      final hw = NetToolkitService.generateCliSnippet(
        vendor: 'huawei',
        template: 'vlan_batch',
        params: {'vlans': '10 20 30'},
      );
      expect(hw, contains('vlan batch 10 20 30'));

      final cisco = NetToolkitService.generateCliSnippet(
        vendor: 'cisco',
        template: 'ssh_init',
        params: {'user': 'netops'},
      );
      expect(cisco, contains('ip ssh version 2'));
      expect(cisco, contains('netops'));

      final extracted = NetToolkitService.parseFieldText(
        'CORE: 10.10.0.1/24 VLAN 10 MAC 4C1F-CC92-8A10\n账号: admin / Pass#123\n待办: 明日复核桥架接地',
      );
      expect(extracted.ips, contains('10.10.0.1/24'));
      expect(extracted.vlans, contains('VLAN 10'));
      expect(extracted.macs, contains('4C1F-CC92-8A10'));
      expect(extracted.credentials, contains('admin / Pass#123'));
      expect(extracted.todos, isNotEmpty);
    });

    test('Real loopback TCP socket probe measures open port', () async {
      final srv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => srv.close());
      final res = await NetToolkitService.probeTcpPort('127.0.0.1', srv.port);
      expect(res.open, isTrue);
      expect(res.latencyMs, isNotNull);
    });
  });

  group('AppState Future Vision & ReportGeneratorService', () {
    test('Vision CRUD, project isolation, rename/purge, backup round-trip, and legacy toolOrder migration', () {
      final st = AppState();
      st.addProject('园区A');
      final core = st.addBlueprintPin(x: 0.5, y: 0.5, label: '核心', category: 'switch');
      st.addBlueprintPin(x: 0.2, y: 0.3, label: '摄像头', category: 'camera', uplinkPinId: core.id);
      st.addRackUnit(startU: 40, heightU: 2, name: 'S5735', powerWatts: 180);
      final chk = st.addInspectionItem(phase: '环境', title: '接地电阻');
      st.cycleInspectionStatus(chk.id);
      expect(chk.status, 'pass');
      final def = st.addDefect(title: '标签脱落', severity: 'high');
      st.advanceDefectStatus(def.id);
      expect(def.status, 'in_progress');
      st.saveSignature(
        signerName: '王工',
        signerRole: '监理',
        strokes: [
          [
            [0.1, 0.2],
            [0.8, 0.6],
          ],
        ],
      );
      st.updatePaperStyle(SketchPaperStyle.grid);

      // Verify project isolation
      st.addProject('园区B');
      expect(st.currentBlueprint.pins, isEmpty);
      expect(st.currentRackUnits, isEmpty);
      expect(st.currentInspectionItems, isEmpty);
      expect(st.currentDefects, isEmpty);
      expect(st.currentSignature, isNull);

      // Rename 园区A -> 园区A二期 migrates all vision records
      expect(st.renameProject('园区A', '园区A二期'), isTrue);
      st.switchProject('园区A二期');
      expect(st.currentBlueprint.pins.length, 2);
      expect(st.currentRackUnits.length, 1);
      expect(st.currentInspectionItems.length, 1);
      expect(st.currentDefects.length, 1);
      expect(st.currentSignature?.signerName, '王工');

      // Delete & purge
      expect(st.deleteProject('园区A二期', deleteData: true), isTrue);
      expect(st.archivedProjectNames, isNot(contains('园区A二期')));

      // Legacy v0.1.4 4-tool backup migration
      final legacyPayload = jsonEncode({
        'format': 'fieldkit_backup_v1',
        'state': {
          'projects': ['默认项目'],
          'activeProject': '默认项目',
          'toolOrder': ['notes', 'photo', 'files', 'lan'],
        },
      });
      st.importFullBackupJson(legacyPayload);
      expect(st.toolOrder.sublist(0, 4), ['notes', 'photo', 'files', 'lan']);
      expect(st.toolOrder.toSet(), AppState.allToolIds.toSet());
    });

    test('loadFutureDemoScenario, snapshot payload, and HTML/Markdown reports with SVG signature', () {
      final st = AppState();
      st.loadFutureDemoScenario();
      final summary = st.projectHealthSummary();
      expect(summary.photoCount, 6);
      expect(summary.pinCount, 6);
      expect(summary.rackUnitsCount, 7);
      expect(summary.signed, isTrue);

      final snap = st.buildProjectSnapshotPayload();
      expect(snap['project'], '智慧园区三期 · 未来示范工程');
      expect((snap['blueprint'] as Map)['pins'], hasLength(6));

      final md = ReportGeneratorService.generateDeliveryMarkdown(st);
      expect(md, contains('智慧园区三期'));
      expect(md, contains('CORE-SW-01'));

      final html = ReportGeneratorService.generateDeliveryHtml(st);
      expect(html, contains('<svg'));
      expect(html, contains('张总监'));
      expect(html, contains('#FAF6EE'));
    });
  });

  testWidgets('All Future Vision screens render without RenderFlex overflow at 360x800', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final st = AppState();
    st.loadFutureDemoScenario();
    final samplePhoto = st.currentProjectPhotos.first;

    final screens = <Widget>[
      Scaffold(body: HomeScreen(appState: st)),
      Scaffold(body: DashboardScreen(appState: st)),
      BlueprintScreen(appState: st, initialTab: 0),
      BlueprintScreen(appState: st, initialTab: 1),
      InspectionScreen(appState: st, initialTab: 0),
      InspectionScreen(appState: st, initialTab: 1),
      InspectionScreen(appState: st, initialTab: 2),
      NetToolkitScreen(appState: st, initialTab: 0),
      NetToolkitScreen(appState: st, initialTab: 1),
      NetToolkitScreen(appState: st, initialTab: 2),
      NetToolkitScreen(appState: st, initialTab: 3),
      Scaffold(body: CopilotScreen(appState: st)),
      PhotoAnnotateScreen(appState: st, photo: samplePhoto),
    ];

    for (int i = 0; i < screens.length; i++) {
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey('vision_screen_$i'),
          theme: buildSketchThemeData(),
          home: screens[i],
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull, reason: 'Screen index $i threw an exception or overflow');
    }

    // Verify clean photo model still renders cleanly on annotate fallback canvas
    final emptyPhoto = PhotoItem(id: 'x', project: 'P', tags: [], timestamp: '10:00', dateCompact: '20261227');
    await tester.pumpWidget(MaterialApp(theme: buildSketchThemeData(), home: PhotoAnnotateScreen(appState: st, photo: emptyPhoto)));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
