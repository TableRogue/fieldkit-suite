import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:fieldkit_toolbox/models/models.dart';

void main() {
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
      project: '智慧园区三期',
      tags: ['核心机房', '01列机柜', '机柜布线', '验收完成'],
      timestamp: '14:20',
      dateCompact: '20261217',
    );
    expect(p.buildFilename(0), '核心机房_01列机柜_机柜布线_验收完成_20261217_01.jpg');
    expect(p.buildNestedPath(0), '核心机房/01列机柜/机柜布线/验收完成/20261217_01.jpg');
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
}
