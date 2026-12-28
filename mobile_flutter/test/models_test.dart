import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fieldkit_toolbox/models/models.dart';
import 'package:fieldkit_toolbox/services/photo_crop_service.dart';
import 'package:fieldkit_toolbox/state/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('True tree tag isolation: sibling and same-name branches stay strictly separated', () {
    final st = AppState();
    addTearDown(st.dispose);
    st.createTagTemplate(name: '设备照片归档', levelNames: ['区域', '子区域', '设备']);

    // Build branch: 卧室 -> 阳台 -> [烟灰缸, 黑包]
    expect(st.addTagValue(0, '卧室'), isTrue);
    expect(st.addTagValue(1, '阳台'), isTrue);
    expect(st.addTagValue(2, '烟灰缸'), isTrue);
    expect(st.addTagValue(2, '黑包'), isTrue);

    // Build sibling branch: 卧室 -> 床铺 -> [被子]
    expect(st.addTagValue(1, '床铺'), isTrue);
    // Immediately after creating/selecting 床铺, 设备 options must be empty (NOT 阳台's devices!)
    expect(st.currentTags!.getOptionsForLevel(2, st.selectedTags), isEmpty);
    expect(st.selectedTags[2], '');

    expect(st.addTagValue(2, '被子'), isTrue);
    expect(st.currentTags!.getOptionsForLevel(2, st.selectedTags), ['被子']);

    // Switch back to 阳台 -> only 阳台's devices appear
    st.selectTag(1, '阳台');
    expect(st.currentTags!.getOptionsForLevel(2, st.selectedTags), ['烟灰缸', '黑包']);

    // Switch to 床铺 -> only 床铺's devices appear
    st.selectTag(1, '床铺');
    expect(st.currentTags!.getOptionsForLevel(2, st.selectedTags), ['被子']);

    // Same-name child under different root: 客厅 -> 阳台 -> [花盆] must NOT collide with 卧室 -> 阳台
    expect(st.addTagValue(0, '客厅'), isTrue);
    expect(st.currentTags!.getOptionsForLevel(1, st.selectedTags), isEmpty);
    expect(st.addTagValue(1, '阳台'), isTrue);
    expect(st.currentTags!.getOptionsForLevel(2, st.selectedTags), isEmpty);
    expect(st.addTagValue(2, '花盆'), isTrue);

    // Verify full tree path selection jumps cleanly
    st.selectTreePath(['卧室', '阳台']);
    expect(st.selectedTags, ['卧室', '阳台', '烟灰缸']);
    expect(st.currentTags!.getOptionsForLevel(2, st.selectedTags), ['烟灰缸', '黑包']);

    // Deleting 卧室 -> 阳台 removes its subtree without touching 客厅 -> 阳台 or 卧室 -> 床铺
    st.deleteTagValue(1, '阳台');
    expect(st.currentTags!.getOptionsForLevel(1, st.selectedTags), ['床铺']);
    expect(st.selectedTags, ['卧室', '床铺', '被子']);

    st.selectTreePath(['客厅', '阳台']);
    expect(st.currentTags!.getOptionsForLevel(2, st.selectedTags), ['花盆']);
  });

  test('TagTemplate tree JSON round-trip and legacy schema migrations', () {
    final tpl = TagTemplate(
      name: '巡检树',
      levels: [
        TagLevel(name: '楼宇'),
        TagLevel(name: '房间'),
        TagLevel(name: '状态', shared: true, sharedOptions: ['正常', '待整改']),
      ],
      tree: [
        TagNode(
          name: '一号楼',
          children: [TagNode(name: '机房A'), TagNode(name: '机房B')],
        ),
      ],
    );
    final raw = tpl.toPrettyJson();
    final parsed = TagTemplate.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    expect(parsed.name, '巡检树');
    expect(parsed.levelCount, 3);
    expect(parsed.getOptionsForLevel(1, ['一号楼', '', '']), ['机房A', '机房B']);
    expect(parsed.getOptionsForLevel(2, ['一号楼', '机房B', '']), ['正常', '待整改']);

    // Legacy v1.0.0 4-level JSON import compatibility
    final legacy = TagTemplate.fromJson({
      'name': '旧版模板',
      'levels': ['区域', '点位', '设备', '状态'],
      'l1': ['A区'],
      'l2ByL1': {'A区': ['01柜']},
      'l3': ['交换机'],
      'l4': ['完成'],
    });
    expect(legacy.levelCount, 4);
    expect(legacy.getOptionsForLevel(0, ['', '', '', '']), ['A区']);
    expect(legacy.getOptionsForLevel(1, ['A区', '', '', '']), ['01柜']);
    expect(legacy.getOptionsForLevel(2, ['A区', '01柜', '', '']), ['交换机']);

    // v1.0.3 flat N-level JSON migration
    final v103 = TagTemplate.fromJson({
      'name': '过渡模板',
      'levels': [
        {'name': '区域', 'options': ['卧室'], 'linkedToParent': false},
        {'name': '子区域', 'options': ['阳台', '床铺'], 'linkedToParent': false},
        {'name': '设备', 'options': ['烟灰缸'], 'linkedToParent': false},
      ],
    });
    expect(v103.levelCount, 3);
    expect(v103.levelItems[1].shared, isFalse);
    expect(v103.getOptionsForLevel(1, ['卧室', '', '']), ['阳台', '床铺']);
    expect(v103.getOptionsForLevel(2, ['卧室', '阳台', '']), ['烟灰缸']);
    expect(v103.getOptionsForLevel(2, ['卧室', '床铺', '']), isEmpty);
  });

  test('Tree level deletion promotes children and shared toggle preserves tags', () {
    final st = AppState();
    addTearDown(st.dispose);
    st.createTagTemplate(name: '测试树', levelNames: ['区域', '子区域', '设备']);
    st.addTagValue(0, '卧室');
    st.addTagValue(1, '床铺');
    st.addTagValue(2, '被子');

    // Toggle level 2 (设备) to shared -> preserves 被子 and makes it shared
    st.toggleTemplateLevelShared(2, true);
    expect(st.currentTags!.levelItems[2].shared, isTrue);
    expect(st.currentTags!.getOptionsForLevel(2, st.selectedTags), ['被子']);

    // Toggle back to tree mode -> attaches 被子 back into tree under 卧室 / 床铺
    st.toggleTemplateLevelShared(2, false);
    expect(st.currentTags!.levelItems[2].shared, isFalse);
    expect(st.currentTags!.getOptionsForLevel(2, ['卧室', '床铺', '']), ['被子']);

    // Delete middle level (子区域) -> promotes 被子 directly under 卧室
    expect(st.deleteTemplateLevel(1), isTrue);
    expect(st.currentTags!.levelNames, ['区域', '设备']);
    expect(st.currentTags!.getOptionsForLevel(1, ['卧室', '']), ['被子']);
  });

  test('PhotoItem flat filename and nested folder path for arbitrary tag counts', () {
    final p = PhotoItem(
      id: 'p1',
      project: '测试项目',
      tags: ['卧室', '床铺', '被子'],
      timestamp: '14:20',
      dateCompact: '20261217',
    );
    expect(p.buildFilename(0), '卧室_床铺_被子_20261217_01.jpg');
    expect(p.buildNestedPath(0), '卧室/床铺/被子/卧室_床铺_被子_20261217_01.jpg');

    final untagged = PhotoItem(
      id: 'p2',
      project: '默认项目',
      tags: ['', ''],
      timestamp: '14:21',
      dateCompact: '20261217',
    );
    expect(untagged.buildFilename(0), '未分类_20261217_01.jpg');
    expect(untagged.buildNestedPath(0), '未分类/未分类_20261217_01.jpg');
  });

  test('ManagedFile live search matches name, ext, global, and version note', () {
    final f = ManagedFile(
      id: 'f1',
      project: '全局',
      isGlobal: true,
      name: '交换机开局命令.txt',
      ext: 'TXT',
      currentVersion: 'v1.1',
      versions: [
        FileVersion(ver: 'v1.1', time: '12-17 10:00', size: '12 KB', note: '新增堆叠配置'),
      ],
    );
    expect(f.matchesQuery('交换机'), isTrue);
    expect(f.matchesQuery('txt'), isTrue);
    expect(f.matchesQuery('堆叠'), isTrue);
    expect(f.matchesQuery('全局'), isTrue);
    expect(f.matchesQuery('不存在的关键词'), isFalse);
  });

  test('AppState starts clean without sample data and supports project CRUD', () {
    final st = AppState();
    addTearDown(st.dispose);
    expect(st.projects, ['默认项目']);
    expect(st.notes, isEmpty);
    expect(st.files, isEmpty);
    expect(st.lanDevices, isEmpty);
    expect(st.photos, isEmpty);
    expect(st.cameraAspectRatio, 'full');

    st.addProject('新工地');
    expect(st.projects, ['默认项目', '新工地']);
    expect(st.renameProject('新工地', '一期改造'), isTrue);
    expect(st.deleteProject('默认项目'), isTrue);
    expect(st.projects, ['一期改造']);
    expect(st.deleteProject('一期改造'), isFalse);
  });

  test('AppState addLanDevice and deleteLanDevice preserve activeLanDeviceIndex accurately', () {
    final st = AppState();
    addTearDown(st.dispose);
    st.addLanDevice(const LanDevice(name: 'PC-A', ip: '192.168.1.10', port: 8765), select: true);
    expect(st.activeLanDevice?.name, 'PC-A');

    // Adding a second device without selecting must keep PC-A active
    st.addLanDevice(const LanDevice(name: 'PC-B', ip: '192.168.1.20', port: 8765), select: false);
    expect(st.lanDevices.length, 2);
    expect(st.activeLanDevice?.name, 'PC-A');

    // Deleting an item before the active index must keep PC-A active
    st.deleteLanDevice(0);
    expect(st.lanDevices.length, 1);
    expect(st.activeLanDevice?.name, 'PC-A');
  });

  test('saveAndCropPhotoInIsolate runs cleanly in isolate without capture errors', () async {
    final tempDir = await Directory.systemTemp.createTemp('fieldkit_crop_test_');
    try {
      final rawPath = '${tempDir.path}/raw.jpg';
      final fullPath = '${tempDir.path}/full.jpg';
      final squarePath = '${tempDir.path}/square.jpg';

      final sample = img.Image(width: 400, height: 300);
      await File(rawPath).writeAsBytes(img.encodeJpg(sample, quality: 90));

      await saveAndCropPhotoInIsolate(rawPath: rawPath, destPath: fullPath, targetAspectRatio: null);
      final fullImg = img.decodeImage(await File(fullPath).readAsBytes())!;
      expect(fullImg.width, 400);
      expect(fullImg.height, 300);

      await saveAndCropPhotoInIsolate(rawPath: rawPath, destPath: squarePath, targetAspectRatio: 1.0);
      final sqImg = img.decodeImage(await File(squarePath).readAsBytes())!;
      expect(sqImg.width, 300);
      expect(sqImg.height, 300);

      // Fast atomic move
      final movedPath = '${tempDir.path}/moved.jpg';
      await moveCapturedFileFast(rawPath: rawPath, destPath: movedPath);
      expect(await File(rawPath).exists(), isFalse);
      expect(await File(movedPath).exists(), isTrue);

      // Atomic in-place crop in isolate
      final didCrop = await cropPhotoInPlaceInIsolate(filePath: movedPath, targetAspectRatio: 1.0);
      expect(didCrop, isTrue);
      expect(await File('$movedPath.crop.tmp').exists(), isFalse);
      final inPlaceImg = img.decodeImage(await File(movedPath).readAsBytes())!;
      expect(inPlaceImg.width, 300);
      expect(inPlaceImg.height, 300);

      // Re-running with same ratio should be a no-op
      final didCropAgain = await cropPhotoInPlaceInIsolate(filePath: movedPath, targetAspectRatio: 1.0);
      expect(didCropAgain, isFalse);
    } finally {
      await tempDir.delete(recursive: true);
    }
  });
}
