import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fieldkit_toolbox/models/models.dart';
import 'package:fieldkit_toolbox/screens/files_screen.dart';
import 'package:fieldkit_toolbox/screens/home_screen.dart';
import 'package:fieldkit_toolbox/screens/notes_screen.dart';
import 'package:fieldkit_toolbox/screens/photo_module_screen.dart';
import 'package:fieldkit_toolbox/screens/settings_screen.dart';
import 'package:fieldkit_toolbox/services/export_service.dart';
import 'package:fieldkit_toolbox/services/file_storage_service.dart';
import 'package:fieldkit_toolbox/services/lan_service.dart';
import 'package:fieldkit_toolbox/services/photo_crop_service.dart';
import 'package:fieldkit_toolbox/state/app_state.dart';
import 'package:fieldkit_toolbox/theme/sketch_theme.dart';
import 'package:fieldkit_toolbox/widgets/sketch_widgets.dart';

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('fieldkit_usability_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (MethodCall call) async {
      if (call.method == 'getApplicationDocumentsDirectory') {
        return tempDir.path;
      }
      return null;
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('Watermark badge renders CJK text and burns into cropped JPEG in isolate', () async {
    final photoPath = '${tempDir.path}/sample_wm.jpg';
    final solid = img.Image(width: 400, height: 300);
    img.fill(solid, color: img.ColorRgb8(240, 240, 240));
    await File(photoPath).writeAsBytes(img.encodeJpg(solid, quality: 92));

    final overlay = await renderWatermarkBadgeRgba(
      lines: ['1楼机房 · 核心柜', '华东一期 · 2026-12-27 10:30', '张三 · 实施组'],
    );
    expect(overlay, isNotNull);
    expect(overlay!.width, greaterThan(20));
    expect(overlay.height, greaterThan(20));

    final updated = await processPhotoInPlaceInIsolate(
      filePath: photoPath,
      targetAspectRatio: 1.0,
      watermarkOverlay: overlay,
      jpegQuality: 90,
    );
    expect(updated, isTrue);

    final decoded = img.decodeImage(await File(photoPath).readAsBytes())!;
    expect(decoded.width, 300);
    expect(decoded.height, 300);

    // Top-right remains bright (~240), while bottom-left contains dark translucent watermark badge
    final topRight = decoded.getPixel(280, 15);
    final bottomLeft = decoded.getPixel(30, 270);
    expect(topRight.r, greaterThan(200));
    expect(bottomLeft.r, lessThan(160));
  });

  test('PhotoItem stabilizes seqNo across inserts/deletes and sanitizes unsafe tag characters', () async {
    final st = AppState();
    addTearDown(st.dispose);
    st.addTagValue(0, 'A/B:1*区');
    final p1 = st.addPhoto();
    final p2 = st.addPhoto();
    final p3 = st.addPhoto();

    expect(p1.seqNo, 1);
    expect(p2.seqNo, 2);
    expect(p3.seqNo, 3);
    expect(p1.buildFilename(99), 'A_B_1_区_${p1.dateCompact}_01.jpg');
    expect(p1.buildNestedPath(99), 'A_B_1_区/A_B_1_区_${p1.dateCompact}_01.jpg');

    // Deleting middle photo keeps p1=01 and p3=03 unchanged
    st.deletePhoto(p2.id);
    expect(st.currentProjectPhotos.firstWhere((e) => e.id == p1.id).buildFilename(0), endsWith('_01.jpg'));
    expect(st.currentProjectPhotos.firstWhere((e) => e.id == p3.id).buildFilename(0), endsWith('_03.jpg'));

    // Isolate ZIP export deduplicates colliding filenames cleanly
    final exportSvc = ExportService();
    final dupA = PhotoItem(id: 'a', project: 'P', tags: ['机房'], timestamp: '10:00', dateCompact: '20261227', seqNo: 1);
    final dupB = PhotoItem(id: 'b', project: 'P', tags: ['机房'], timestamp: '10:01', dateCompact: '20261227', seqNo: 1);
    final zipFile = await exportSvc.buildPhotoArchiveZip(
      projectName: '测试项目',
      photos: [dupA, dupB],
      nestedFolders: false,
    );
    final archive = ZipDecoder().decodeBytes(await zipFile.readAsBytes());
    expect(archive.files.map((e) => e.name).toSet(), {'机房_20261227_01.jpg', '机房_20261227_01_2.jpg'});
  });

  test('Tag renaming preserves subtree, batch add works, photo tags editable, and archived projects recoverable/purgeable', () {
    final st = AppState();
    addTearDown(st.dispose);
    st.addTagValuesBatch(0, ['1楼', '2楼']);
    st.selectTag(0, '1楼');
    st.addTagValue(1, '弱电间');
    st.addTagValue(2, '核心交换机');

    // Rename root tag 1楼 -> 一层 without losing subtree
    expect(st.renameTagValue(0, '1楼', '一层'), isTrue);
    expect(st.selectedTags[0], '一层');
    expect(st.currentTags!.getOptionsForLevel(1, st.selectedTags), ['弱电间']);
    expect(st.currentTags!.getOptionsForLevel(2, st.selectedTags), ['核心交换机']);

    // Rename template
    expect(st.renameTagTemplate(st.activeTemplateKey!, '弱电巡检模板'), isTrue);
    expect(st.currentTags!.name, '弱电巡检模板');

    // Edit photo tags after shooting
    final photo = st.addPhoto();
    expect(st.updatePhotoTags(photo.id, ['二层', '机房B', '路由器']), isTrue);
    expect(st.currentProjectPhotos.first.tags, ['二层', '机房B', '路由器']);

    // Remove project preserving data -> appears in archivedProjectNames -> restore -> purge
    st.addProject('临时项目');
    st.addPhoto();
    expect(st.deleteProject('临时项目'), isTrue);
    expect(st.archivedProjectNames, contains('临时项目'));

    st.restoreArchivedProject('临时项目');
    expect(st.projects, contains('临时项目'));
    expect(st.currentProjectPhotos.length, 1);

    expect(st.deleteProject('临时项目', deleteData: true), isTrue);
    expect(st.archivedProjectNames, isNot(contains('临时项目')));
    expect(st.photosForProject('临时项目'), isEmpty);
  });

  test('Notes editing, project filtering, delete & undo restore, and settings backup/restore round-trip', () async {
    final st = AppState();
    addTearDown(st.dispose);
    final n = st.addNote(title: '初始标题', body: '10.0.0.1', isTodo: true);
    expect(n.project, '默认项目');

    expect(st.updateNote(n.id, title: '机房网关', body: '10.0.0.254', isTodo: true, project: '默认项目'), isTrue);
    expect(st.notes.first.title, '机房网关');
    expect(st.notes.first.matchesQuery('254'), isTrue);

    final removed = st.deleteNote(n.id);
    expect(removed, isNotNull);
    expect(st.notes, isEmpty);
    st.restoreNote(removed!);
    expect(st.notes.length, 1);

    // Settings + full backup round-trip
    st.updateSettings(
      deviceName: '工勘手机-07',
      lanDefaultPort: 9000,
      photoJpegQuality: 95,
      watermarkShowTime: false,
      watermarkCustomText: '项目二部',
    );
    final backupJson = st.exportFullBackupJson();

    final restored = AppState();
    addTearDown(restored.dispose);
    restored.importFullBackupJson(backupJson);
    expect(restored.deviceName, '工勘手机-07');
    expect(restored.lanDefaultPort, 9000);
    expect(restored.photoJpegQuality, 95);
    expect(restored.watermarkShowTime, isFalse);
    expect(restored.watermarkCustomText, '项目二部');
    expect(restored.notes.length, 1);
    await restored.flushPendingSave();
  });

  test('File management copies to persistent storage, prevents duplicate versions, and supports LAN upload/download/SSE/delete', () async {
    final st = AppState();
    addTearDown(st.dispose);

    // Persistent copy & version duplicate guard
    final src = File('${tempDir.path}/temp_picked.txt');
    await src.writeAsString('switch config v1');
    final persisted = await FileStorageService.copyToManagedStorage(src, '核心配置.txt');
    expect(persisted.path, contains('fieldkit_files'));
    expect(await persisted.exists(), isTrue);

    final managed = st.addManagedFile(
      name: '核心配置.txt',
      project: '默认项目',
      size: '16 B',
      localPath: persisted.path,
    );
    expect(st.commitNewVersion(managed.id, ver: 'v1.0', note: '重复应被拦截'), isFalse);
    expect(st.commitNewVersion(managed.id, ver: 'v1.1', note: '新增VLAN', localPath: persisted.path), isTrue);
    expect(st.updateManagedFile(managed.id, name: '核心交换机配置.cfg', project: '默认项目'), isTrue);
    expect(st.files.first.ext, 'CFG');
    expect(st.updateFileVersionNote(managed.id, 'v1.1', '更新后的备注'), isTrue);
    expect(st.files.first.headVersion.note, '更新后的备注');

    // Mock LAN Hub server supporting upload, download, delete, and SSE
    final uploadedStore = <String, List<int>>{};
    final sseSinkCompleter = Completer<HttpResponse>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      if (req.uri.path == '/api/upload' && req.method == 'POST') {
        final rawBody = await req.fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk));
        uploadedStore['item-1'] = utf8.encode('real downloaded payload');
        req.response.statusCode = HttpStatus.created;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'id': 'item-1',
          'kind': 'file',
          'sender': '工勘手机',
          'fileName': '核心交换机配置.cfg',
          'sizeText': '${rawBody.length} B',
          'project': '默认项目',
          'version': 'v1.1',
          'createdAt': '10:00:00',
        }));
        await req.response.close();
      } else if (req.uri.path == '/api/download/item-1' && req.method == 'GET') {
        final data = uploadedStore['item-1']!;
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = data.length;
        req.response.add(data);
        await req.response.close();
      } else if (req.uri.path == '/api/items/item-1' && req.method == 'DELETE') {
        uploadedStore.remove('item-1');
        req.response.statusCode = HttpStatus.ok;
        req.response.write('{"status":"deleted"}');
        await req.response.close();
      } else if (req.uri.path == '/api/events' && req.method == 'GET') {
        req.response.bufferOutput = false;
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set('Content-Type', 'text/event-stream');
        req.response.headers.set('Cache-Control', 'no-cache');
        req.response.write('data: connected\n\n');
        await req.response.flush();
        if (!sseSinkCompleter.isCompleted) sseSinkCompleter.complete(req.response);
      } else {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      }
    });

    try {
      await HttpOverrides.runZoned(() async {
        final lan = LanService();
        final dev = LanDevice(name: 'Mock-PC', ip: '127.0.0.1', port: server.port);

        // 1. Upload with progress
        int lastSent = 0;
        final item = await lan.uploadFile(
          dev,
          file: persisted,
          sender: '工勘手机',
          project: '默认项目',
          version: 'v1.1',
          onProgress: (sent, total) => lastSent = sent,
        );
        expect(item.id, 'item-1');
        expect(lastSent, greaterThan(0));

        // 2. Real streaming download + saveLanFileToManager preserves localPath and saved state across refreshes
        final dlFile = await FileStorageService.createLanDownloadFile('核心交换机配置.cfg');
        int dlBytes = 0;
        final savedFile = await lan.downloadFile(
          dev,
          itemId: 'item-1',
          targetFile: dlFile,
          onProgress: (r, t) => dlBytes = r,
        );
        expect(await savedFile.readAsString(), 'real downloaded payload');
        expect(dlBytes, 'real downloaded payload'.length);

        st.saveLanFileToManager(item, localPath: savedFile.path, sizeText: '23 B');
        expect(st.isLanItemSaved('item-1'), isTrue);
        // Fresh item list from server keeps savedToFiles == true!
        st.setLanItems([
          LanTransferItem(id: 'item-1', kind: 'file', sender: 'Mock-PC', fileName: '核心交换机配置.cfg', createdAt: '10:00'),
        ]);
        expect(st.lanItems.first.savedToFiles, isTrue);

        // 3. Live SSE subscription receives connected + update
        final connected = Completer<void>();
        final updated = Completer<void>();
        final sse = lan.subscribeEvents(
          dev,
          onConnected: () {
            if (!connected.isCompleted) connected.complete();
          },
          onUpdate: () {
            if (!updated.isCompleted) updated.complete();
          },
        );
        await connected.future.timeout(const Duration(seconds: 3), onTimeout: () => fail('SSE connected timed out'));
        final sseResp = await sseSinkCompleter.future.timeout(const Duration(seconds: 3), onTimeout: () => fail('SSE server sink timed out'));
        sseResp.write('data: update\n\n');
        await sseResp.flush();
        await updated.future.timeout(const Duration(seconds: 3), onTimeout: () => fail('SSE update timed out'));
        sse.close();
        await sseResp.close();

        // 4. Delete remote item
        await lan.deleteItem(dev, 'item-1');
        expect(uploadedStore.containsKey('item-1'), isFalse);
      }, createHttpClient: (ctx) => _RealHttpOverrides().createHttpClient(ctx));
    } finally {
      await server.close(force: true);
    }
  });

  testWidgets('UI usability fixes: Home overflow guard, Notes edit/confirm, Files actions, Settings controls, Archive views', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final st = AppState();
    addTearDown(st.dispose);
    st.addProject('2026年华东超大型数据中心二期机房弱电智能化综合布线改造工程总包项目');
    st.addNote(title: '机房账号', body: 'admin / FieldKit#2026', isTodo: true);
    st.addPhoto(tagsOverride: ['一楼', '核心机房']);

    // 1. HomeScreen handles very long project name without RenderFlex overflow and shows 小华实施 brand
    await tester.pumpWidget(MaterialApp(theme: buildSketchThemeData(), home: Scaffold(body: HomeScreen(appState: st))));
    expect(find.text('小华实施 · 现场手记'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 2. NotesScreen opens edit sheet on tap and shows delete confirmation dialog
    await tester.pumpWidget(MaterialApp(theme: buildSketchThemeData(), home: NotesScreen(appState: st)));
    expect(find.text('机房账号'), findsOneWidget);
    await tester.tap(find.text('机房账号'));
    await tester.pumpAndSettle();
    expect(find.text('编辑便签'), findsOneWidget);
    Navigator.of(tester.element(find.text('编辑便签'))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('删除便签'));
    await tester.pumpAndSettle();
    expect(find.text('删除便签'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(st.notes.length, 1);

    // 3. SettingsScreen renders interactive controls and Loader 4 during storage scan without overflow
    await tester.pumpWidget(MaterialApp(theme: buildSketchThemeData(), home: Scaffold(body: SettingsScreen(appState: st))));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('小华实施'), findsWidgets);
    expect(find.text('本机设备名称'), findsOneWidget);
    expect(find.text('局域网默认端口'), findsOneWidget);
    expect(find.text('JPEG 压缩画质'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 4. PhotoModuleScreen archive view switcher (list / grid / tree) and Export LAN buttons
    await tester.pumpWidget(MaterialApp(theme: buildSketchThemeData(), home: PhotoModuleScreen(appState: st, initialTab: 1)));
    expect(find.text('列表'), findsOneWidget);
    expect(find.text('网格'), findsOneWidget);
    expect(find.text('目录'), findsOneWidget);
    await tester.tap(find.text('目录'));
    await tester.pumpAndSettle();
    expect(find.text('一楼 / 核心机房'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(MaterialApp(theme: buildSketchThemeData(), home: PhotoModuleScreen(key: const ValueKey('exp2'), appState: st, initialTab: 3)));
    expect(find.text('打包并通过局域网发送至电脑'), findsOneWidget);
    expect(find.text('打包并存入文件管理'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 5. FilesScreen detail screen shows LAN send, separate Open/Share buttons, and delete confirmation
    final managed = st.addManagedFile(name: '拓扑图.pdf', project: st.activeProject, size: '240 KB');
    await tester.pumpWidget(MaterialApp(theme: buildSketchThemeData(), home: FileVersionDetailScreen(appState: st, fileId: managed.id)));
    expect(find.text('局域网发送 HEAD'), findsOneWidget);
    expect(find.text('打开'), findsOneWidget);
    expect(find.text('分享'), findsOneWidget);
    await tester.tap(find.byTooltip('删除文件'));
    await tester.pumpAndSettle();
    expect(find.text('删除文件'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(st.files.length, 1);
  });

  testWidgets('Theme A Warm Sketchbook components and NestedSquareLoader animate cleanly', (tester) async {
    final theme = buildSketchThemeData();
    expect(theme.scaffoldBackgroundColor, SketchColors.paper);

    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: const Scaffold(
          body: SketchPaperBackground(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CompanyLogoBadge(size: 48),
                  SizedBox(height: 12),
                  NestedSquareLoader(size: 32),
                  SizedBox(height: 12),
                  SketchLoadingBanner(label: '正在同步现场数据...', progress: 0.65),
                  SizedBox(height: 12),
                  SketchCard(
                    accentStripeColor: SketchColors.photo,
                    child: ListTile(title: Text('彩铅素描卡片')),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    // Advance several frames to verify continuous NestedSquareLoader CustomPainter animation
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 1100));

    expect(find.text('正在同步现场数据...'), findsOneWidget);
    expect(find.text('65%'), findsOneWidget);
    expect(find.text('彩铅素描卡片'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
