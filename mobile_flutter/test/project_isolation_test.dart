import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fieldkit_toolbox/models/models.dart';
import 'package:fieldkit_toolbox/screens/home_screen.dart';
import 'package:fieldkit_toolbox/screens/photo_module_screen.dart';
import 'package:fieldkit_toolbox/services/export_service.dart';
import 'package:fieldkit_toolbox/state/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('fieldkit_isolation_test_');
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

  test('Per-project tag data isolation covers templates, trees, selection, import, and empty state', () {
    final st = AppState();
    addTearDown(st.dispose);
    expect(st.activeProject, '默认项目');

    // Configure Project A (默认项目)
    st.addTagValue(0, 'A区');
    st.addTagValue(1, '机房1');
    st.addTagValue(2, '交换机');
    expect(st.selectedTags, ['A区', '机房1', '交换机']);

    // Create Project B — must start fresh with its own independent default template
    st.addProject('项目B');
    expect(st.tagTemplates.length, 1);
    expect(st.currentTags!.name, '默认模板');
    expect(st.currentTags!.getOptionsForLevel(0, st.selectedTags), isEmpty);
    expect(st.selectedTags, ['', '', '']);

    // Mutate Project B templates, levels, and import
    st.createTagTemplate(name: 'B专用模板', levelNames: ['楼栋', '楼层']);
    st.addTagValue(0, '1号楼');
    st.addTagValue(1, '3层');
    st.addTemplateLevel('点位');
    st.addTagValue(2, '弱电井');

    final importedJson = jsonEncode({
      'name': 'B导入模板',
      'levels': [
        {'name': '站点', 'shared': false},
      ],
      'tree': [
        {'name': '北站'},
      ],
    });
    expect(st.importTagTemplateJson(importedJson), 'B导入模板');
    expect(st.selectedTags, ['北站']);
    final bTemplateCount = st.tagTemplates.length;
    expect(bTemplateCount, 3);
    expect(st.tagTemplateCountForProject('项目B'), 3);
    expect(st.tagTemplateCountForProject('默认项目'), 1);

    // Switch back to 默认项目 — completely unaffected
    st.switchProject('默认项目');
    expect(st.tagTemplates.length, 1);
    expect(st.currentTags!.name, '默认模板');
    expect(st.currentTags!.levelNames, ['区域', '子区域', '设备']);
    expect(st.selectedTags, ['A区', '机房1', '交换机']);
    expect(st.currentTags!.getOptionsForLevel(0, st.selectedTags), ['A区']);

    // Deleting ALL templates in 项目B leaves currentTags == null only for 项目B
    st.switchProject('项目B');
    for (final key in List<String>.from(st.tagTemplates.keys)) {
      st.deleteTagTemplate(key);
    }
    expect(st.tagTemplates, isEmpty);
    expect(st.activeTemplateKey, isNull);
    expect(st.currentTags, isNull);
    expect(st.selectedTags, isEmpty);
    expect(st.tagTemplateCountForProject('项目B'), 0);

    st.switchProject('默认项目');
    expect(st.currentTags, isNotNull);
    expect(st.selectedTags, ['A区', '机房1', '交换机']);
  });

  test('Per-project photo archive isolation and collision-safe photo IDs', () {
    final st = AppState();
    addTearDown(st.dispose);
    st.addTagValue(0, 'A区');
    st.addPhoto();
    st.addPhoto();
    expect(st.currentProjectPhotos.length, 2);
    expect(st.currentProjectPhotos[0].id, isNot(st.currentProjectPhotos[1].id));

    st.addProject('项目B');
    expect(st.currentProjectPhotos, isEmpty);
    expect(st.photosForProject('默认项目').length, 2);

    st.addTagValue(0, 'B区');
    st.addPhoto();
    expect(st.currentProjectPhotos.length, 1);
    expect(st.photos.length, 3);

    final bPhotoId = st.currentProjectPhotos.first.id;
    st.deletePhoto(bPhotoId);
    expect(st.currentProjectPhotos, isEmpty);
    expect(st.photosForProject('默认项目').length, 2);
  });

  test('Renaming and deleting projects preserve and isolate tags and photos', () {
    final st = AppState();
    addTearDown(st.dispose);
    st.addTagValue(0, '默认A区');
    st.addPhoto();

    st.addProject('项目B');
    st.addTagValue(0, 'B区');
    st.addPhoto();
    st.addPhoto();

    // Rename active project (项目B -> 华东一期)
    expect(st.renameProject('项目B', '华东一期'), isTrue);
    expect(st.activeProject, '华东一期');
    expect(st.selectedTags.first, 'B区');
    expect(st.currentProjectPhotos.length, 2);
    expect(st.photosForProject('项目B'), isEmpty);

    // Rename non-active project (默认项目 -> 总部)
    expect(st.renameProject('默认项目', '总部'), isTrue);
    expect(st.photosForProject('总部').length, 1);
    expect(st.photosForProject('默认项目'), isEmpty);

    // Delete active project (华东一期) -> switches to 总部 cleanly without destroying data
    expect(st.deleteProject('华东一期'), isTrue);
    expect(st.activeProject, '总部');
    expect(st.selectedTags.first, '默认A区');
    expect(st.currentProjectPhotos.length, 1);
    expect(st.photosForProject('华东一期').length, 2);
  });

  test('Persistence round-trip preserves per-project tags (including empty templates) and photos', () async {
    final st = AppState();
    addTearDown(st.dispose);
    st.addTagValue(0, '一号区');
    st.addPhoto();

    st.addProject('项目空模板');
    for (final k in List<String>.from(st.tagTemplates.keys)) {
      st.deleteTagTemplate(k);
    }
    st.addPhoto();

    st.addProject('项目C');
    st.createTagTemplate(name: 'C模板', levelNames: ['点位', '状态']);
    st.addTagValue(0, 'P1');
    st.addTagValue(1, '完成');
    st.addPhoto();
    st.addPhoto();

    await st.save();

    final reloaded = AppState();
    addTearDown(reloaded.dispose);
    await reloaded.load();

    expect(reloaded.activeProject, '项目C');
    expect(reloaded.projects, ['默认项目', '项目空模板', '项目C']);
    expect(reloaded.currentTags!.name, 'C模板');
    expect(reloaded.selectedTags, ['P1', '完成']);
    expect(reloaded.currentProjectPhotos.length, 2);

    reloaded.switchProject('项目空模板');
    expect(reloaded.tagTemplates, isEmpty);
    expect(reloaded.currentTags, isNull);
    expect(reloaded.selectedTags, isEmpty);
    expect(reloaded.currentProjectPhotos.length, 1);

    reloaded.switchProject('默认项目');
    expect(reloaded.currentTags!.name, '默认模板');
    expect(reloaded.selectedTags.first, '一号区');
    expect(reloaded.currentProjectPhotos.length, 1);
  });

  test('Legacy fieldkit_state_v2 migration preserves data without cross-project coupling', () async {
    final legacySingle = {
      'activeProject': '默认项目',
      'projects': ['默认项目'],
      'toolOrder': ['photo', 'notes', 'lan', 'files'],
      'activeTemplateKey': 'tpl_1',
      'tagTemplates': {
        'tpl_1': {
          'name': '旧模板',
          'levels': [
            {'name': '区域', 'shared': false},
            {'name': '设备', 'shared': false},
          ],
          'tree': [
            {
              'name': '老机房',
              'children': [
                {'name': '路由器'},
              ],
            },
          ],
        },
      },
      'selectedTags': ['老机房', '路由器'],
      'photos': [
        {
          'id': 'legacy-1',
          'project': null,
          'tags': ['老机房', '路由器'],
          'timestamp': '10:00',
          'dateCompact': '20261201',
          'localPath': null,
        },
      ],
    };

    SharedPreferences.setMockInitialValues({'fieldkit_state_v2': jsonEncode(legacySingle)});
    final stSingle = AppState();
    addTearDown(stSingle.dispose);
    await stSingle.load();
    expect(stSingle.currentTags!.name, '旧模板');
    expect(stSingle.selectedTags, ['老机房', '路由器']);
    expect(stSingle.currentProjectPhotos.length, 1);
    expect(stSingle.currentProjectPhotos.first.project, '默认项目');
    final migratedFile = File('${tempDir.path}/fieldkit_state.json');
    expect(await migratedFile.exists(), isTrue);
    await migratedFile.delete();

    // Multi-project legacy state migration
    final legacyMulti = {
      ...legacySingle,
      'activeProject': '二期项目',
      'projects': ['一期项目', '二期项目'],
    };
    SharedPreferences.setMockInitialValues({'fieldkit_state_v2': jsonEncode(legacyMulti)});
    final stMulti = AppState();
    addTearDown(stMulti.dispose);
    await stMulti.load();

    expect(stMulti.activeProject, '二期项目');
    expect(stMulti.currentTags!.name, '旧模板');
    expect(stMulti.selectedTags, ['老机房', '路由器']);

    // Mutate 二期项目 and ensure 一期项目 stays independent
    stMulti.addTagValue(0, '新增二期区');
    stMulti.switchProject('一期项目');
    expect(stMulti.currentTags!.name, '旧模板');
    expect(stMulti.selectedTags, ['', '']);
    expect(stMulti.currentTags!.getOptionsForLevel(0, stMulti.selectedTags), ['老机房']);

    // Newly added project after migration starts fresh
    stMulti.addProject('三期项目');
    expect(stMulti.currentTags!.name, '默认模板');
    expect(stMulti.currentTags!.getOptionsForLevel(0, stMulti.selectedTags), isEmpty);
  });

  testWidgets('HomeScreen and PhotoModuleScreen show only active project archive and tags', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final st = AppState();
    addTearDown(st.dispose);
    st.addTagValue(0, '项目A区域');
    st.addPhoto();
    st.addPhoto();

    st.addProject('项目B');
    st.createTagTemplate(name: 'B专属模板', levelNames: ['节点']);
    st.addTagValue(0, '项目B节点');
    st.addPhoto();

    // 1. HomeScreen displays active project's archive count (项目B -> 1)
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: HomeScreen(appState: st)),
      ),
    );
    expect(find.text('归档 (1)'), findsOneWidget);

    // Switch to 默认项目 -> updates to 2
    st.switchProject('默认项目');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: HomeScreen(appState: st)),
      ),
    );
    expect(find.text('归档 (2)'), findsOneWidget);

    // 2. PhotoModuleScreen Archive tab shows only active project's photos
    await tester.pumpWidget(
      MaterialApp(
        home: PhotoModuleScreen(key: const ValueKey('archive'), appState: st, initialTab: 1),
      ),
    );
    expect(find.text('归档 2'), findsOneWidget);
    expect(find.text('当前项目：默认项目'), findsOneWidget);
    expect(find.text('项目A区域'), findsNWidgets(2));
    expect(find.text('项目B节点'), findsNothing);

    // Switch to 项目B dynamically -> updates to 项目B's single photo
    st.switchProject('项目B');
    await tester.pump();
    expect(find.text('归档 1'), findsOneWidget);
    expect(find.text('当前项目：项目B'), findsOneWidget);
    expect(find.text('项目B节点'), findsOneWidget);
    expect(find.text('项目A区域'), findsNothing);

    // Empty state for new project
    st.addProject('空项目');
    await tester.pump();
    expect(find.text('当前项目「空项目」暂无已拍摄的归档照片'), findsOneWidget);

    // 3. PhotoModuleScreen Tags tab shows context bar and isolated templates without overflow
    st.switchProject('项目B');
    await tester.pumpWidget(
      MaterialApp(
        home: PhotoModuleScreen(key: const ValueKey('tags'), appState: st, initialTab: 2),
      ),
    );
    expect(find.text('当前项目：项目B'), findsOneWidget);
    expect(find.text('独立标签'), findsOneWidget);
    expect(find.text('B专属模板 (1级)'), findsOneWidget);
    expect(find.text('项目B节点'), findsWidgets);
    expect(find.text('项目A区域'), findsNothing);
    expect(tester.takeException(), isNull);

    // 4. PhotoModuleScreen Export tab shows active project count
    await tester.pumpWidget(
      MaterialApp(
        home: PhotoModuleScreen(key: const ValueKey('export'), appState: st, initialTab: 3),
      ),
    );
    expect(find.text('当前项目：项目B'), findsOneWidget);
    expect(find.text('共 1 张'), findsOneWidget);
    expect(find.text('导出 1 张归档照片 (.zip)'), findsOneWidget);
  });

  test('ExportService sanitizes project name in ZIP path and exports only provided photos', () async {
    final service = ExportService();
    final photo = PhotoItem(
      id: 'exp-1',
      project: 'A/B:C',
      tags: ['区域1'],
      timestamp: '12:00',
      dateCompact: '20261224',
    );

    final zipFile = await service.buildPhotoArchiveZip(
      projectName: 'A/B:C',
      photos: [photo],
      nestedFolders: true,
    );

    expect(zipFile.path, matches(RegExp(r'/A_B_C_目录归档_\d{8}_\d{6}\.zip$')));
    expect(await zipFile.exists(), isTrue);

    final archive = ZipDecoder().decodeBytes(await zipFile.readAsBytes());
    expect(archive.files.length, 1);
    expect(archive.files.first.name, '区域1/区域1_20261224_01.jpg');
  });
}
