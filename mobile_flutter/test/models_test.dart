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

  test('TagTemplate N-level JSON round-trip and legacy 4-level import', () {
    // 1. Dynamic 3-level template round-trip
    final tpl = TagTemplate(
      name: '门禁考勤',
      levels: [
        TagLevel(name: '楼宇', options: ['一号楼']),
        TagLevel(name: '通道', linkedToParent: true, optionsByParent: {'一号楼': ['东门闸机']}),
        TagLevel(name: '状态', options: ['联调通过']),
      ],
    );
    final raw = tpl.toPrettyJson();
    final parsed = TagTemplate.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    expect(parsed.name, '门禁考勤');
    expect(parsed.levelCount, 3);
    expect(parsed.getOptionsForLevel(1, ['一号楼', '', '']), ['东门闸机']);

    // 2. Legacy 4-level JSON import compatibility
    final legacy = TagTemplate.fromJson({
      'name': '旧版模板',
      'levels': ['区域', '点位', '设备', '状态'],
      'l1': ['A区'],
      'l2ByL1': {'A区': ['01柜']},
      'l3': ['交换机'],
      'l4': ['完成'],
    });
    expect(legacy.levelCount, 4);
    expect(legacy.levelItems[1].linkedToParent, isTrue);
    expect(legacy.getOptionsForLevel(1, ['A区', '', '', '']), ['01柜']);
  });

  test('PhotoItem flat filename and nested folder path for arbitrary tag counts', () {
    final p = PhotoItem(
      id: 'p1',
      project: '测试项目',
      tags: ['A栋', '机柜', '验收'],
      timestamp: '14:20',
      dateCompact: '20261217',
    );
    expect(p.buildFilename(0), 'A栋_机柜_验收_20261217_01.jpg');
    expect(p.buildNestedPath(0), 'A栋/机柜/验收/20261217_01.jpg');

    final untagged = PhotoItem(
      id: 'p2',
      project: '默认项目',
      tags: ['', ''],
      timestamp: '14:21',
      dateCompact: '20261217',
    );
    expect(untagged.buildFilename(0), '未分类_20261217_01.jpg');
    expect(untagged.buildNestedPath(0), '未分类/20261217_01.jpg');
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

  test('AppState dynamic N-level tags, project CRUD, and clean initial state', () {
    final st = AppState();
    expect(st.projects, ['默认项目']);
    expect(st.notes, isEmpty);
    expect(st.files, isEmpty);
    expect(st.lanDevices, isEmpty);
    expect(st.photos, isEmpty);
    expect(st.cameraAspectRatio, 'full');

    // Project add / rename / delete
    st.addProject('新工地');
    expect(st.projects, ['默认项目', '新工地']);
    expect(st.renameProject('新工地', '一期改造'), isTrue);
    expect(st.deleteProject('默认项目'), isTrue);
    expect(st.projects, ['一期改造']);
    expect(st.deleteProject('一期改造'), isFalse);

    // Custom level count: create 2-level template, add 3rd level, rename, delete
    st.createTagTemplate(name: '精简双级', levelNames: ['楼栋', '状态']);
    expect(st.currentTags!.levelCount, 2);
    expect(st.selectedTags.length, 2);

    expect(st.addTagValue(0, 'A栋'), isTrue);
    expect(st.addTagValue(1, '验收'), isTrue);
    expect(st.selectedTags, ['A栋', '验收']);

    expect(st.addTemplateLevel('编号'), isTrue);
    expect(st.currentTags!.levelCount, 3);
    expect(st.selectedTags.length, 3);
    expect(st.renameTemplateLevel(2, '机柜号'), isTrue);
    expect(st.currentTags!.levelItems[2].name, '机柜号');

    expect(st.deleteTemplateLevel(1), isTrue);
    expect(st.currentTags!.levelCount, 2);
    expect(st.currentTags!.levelNames, ['楼栋', '机柜号']);

    // Delete all templates cleanly
    for (final k in List<String>.from(st.tagTemplates.keys)) {
      st.deleteTagTemplate(k);
    }
    expect(st.tagTemplates, isEmpty);
    expect(st.currentTags, isNull);
  });

  test('saveAndCropPhotoInIsolate runs cleanly in isolate without capture errors', () async {
    final tempDir = await Directory.systemTemp.createTemp('fieldkit_crop_test_');
    try {
      final rawPath = '${tempDir.path}/raw.jpg';
      final fullPath = '${tempDir.path}/full.jpg';
      final squarePath = '${tempDir.path}/square.jpg';

      final sample = img.Image(width: 400, height: 300);
      await File(rawPath).writeAsBytes(img.encodeJpg(sample, quality: 90));

      // Full copy (no crop)
      await saveAndCropPhotoInIsolate(rawPath: rawPath, destPath: fullPath, targetAspectRatio: null);
      final fullImg = img.decodeImage(await File(fullPath).readAsBytes())!;
      expect(fullImg.width, 400);
      expect(fullImg.height, 300);

      // 1:1 center crop
      await saveAndCropPhotoInIsolate(rawPath: rawPath, destPath: squarePath, targetAspectRatio: 1.0);
      final sqImg = img.decodeImage(await File(squarePath).readAsBytes())!;
      expect(sqImg.width, 300);
      expect(sqImg.height, 300);
    } finally {
      await tempDir.delete(recursive: true);
    }
  });
}
