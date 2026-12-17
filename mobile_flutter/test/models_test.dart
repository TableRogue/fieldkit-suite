import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fieldkit_toolbox/models/models.dart';
import 'package:fieldkit_toolbox/state/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('TagTemplate JSON export and import round-trip', () {
    final tpl = TagTemplate(
      name: '门禁考勤',
      levels: ['楼宇', '通道', '部件', '状态'],
      l1: ['一号楼'],
      l2ByL1: {'一号楼': ['东门闸机']},
      l3: ['人脸终端'],
      l4: ['联调通过'],
    );
    final raw = tpl.toPrettyJson();
    final parsed = TagTemplate.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    expect(parsed.name, '门禁考勤');
    expect(parsed.getL2Options('一号楼'), ['东门闸机']);
    expect(parsed.levels.length, 4);
  });

  test('PhotoItem flat filename and nested folder path', () {
    final p = PhotoItem(
      id: 'p1',
      project: '测试项目',
      tags: ['核心机房', '01列机柜', '机柜布线', '验收完成'],
      timestamp: '14:20',
      dateCompact: '20261217',
    );
    expect(p.buildFilename(0), '核心机房_01列机柜_机柜布线_验收完成_20261217_01.jpg');
    expect(p.buildNestedPath(0), '核心机房/01列机柜/机柜布线/验收完成/20261217_01.jpg');

    final untagged = PhotoItem(
      id: 'p2',
      project: '默认项目',
      tags: ['', '', '', ''],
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
        FileVersion(ver: 'v1.1', time: '12-17 10:00', size: '12 KB', note: '新增华为堆叠配置'),
      ],
    );
    expect(f.matchesQuery('交换机'), isTrue);
    expect(f.matchesQuery('txt'), isTrue);
    expect(f.matchesQuery('华为堆叠'), isTrue);
    expect(f.matchesQuery('全局'), isTrue);
    expect(f.matchesQuery('不存在的关键词'), isFalse);
  });

  test('AppState starts clean without sample data and supports full CRUD', () {
    final st = AppState();
    expect(st.projects, ['默认项目']);
    expect(st.notes, isEmpty);
    expect(st.files, isEmpty);
    expect(st.lanDevices, isEmpty);
    expect(st.photos, isEmpty);
    expect(st.currentTags?.l1, isEmpty);

    // Project add / rename / delete
    st.addProject('新工地');
    expect(st.projects, ['默认项目', '新工地']);
    expect(st.activeProject, '新工地');
    expect(st.renameProject('新工地', '一期改造'), isTrue);
    expect(st.activeProject, '一期改造');
    expect(st.deleteProject('默认项目'), isTrue);
    expect(st.projects, ['一期改造']);
    expect(st.deleteProject('一期改造'), isFalse); // keep at least one project

    // Tag add / delete
    expect(st.addTagValue(0, 'A区'), isTrue);
    expect(st.addTagValue(1, '01柜'), isTrue);
    expect(st.selectedTags[0], 'A区');
    expect(st.selectedTags[1], '01柜');
    st.deleteTagValue(1, '01柜');
    expect(st.currentTags!.getL2Options('A区'), isEmpty);
    expect(st.selectedTags[1], '');
    st.deleteTagValue(0, 'A区');
    expect(st.currentTags!.l1, isEmpty);
    expect(st.selectedTags[0], '');

    // Tag template create & delete (including deleting all templates)
    final defaultKey = st.activeTemplateKey!;
    st.createTagTemplate(name: '巡检模板', levels: ['楼栋', '机柜', '部位', '结果']);
    expect(st.tagTemplates.length, 2);
    st.deleteTagTemplate(defaultKey);
    expect(st.tagTemplates.length, 1);
    st.deleteTagTemplate(st.activeTemplateKey!);
    expect(st.tagTemplates, isEmpty);
    expect(st.currentTags, isNull);

    // Camera aspect ratio
    st.setCameraAspectRatio('16:9');
    expect(st.cameraAspectRatio, '16:9');
  });
}
