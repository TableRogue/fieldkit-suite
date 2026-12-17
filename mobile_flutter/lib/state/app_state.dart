import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/models.dart';

class AppState extends ChangeNotifier {
  static const _storageKey = 'fieldkit_state_v1';

  String activeProject = '智慧园区三期';
  List<String> projects = ['智慧园区三期', 'A栋机房改造', '市医院弱电二期'];
  List<String> toolOrder = ['photo', 'notes', 'lan', 'files'];

  // Tool 1: Photo Archiving & Tag Templates
  String activeTemplateKey = 'campus';
  Map<String, TagTemplate> tagTemplates = {
    'campus': TagTemplate(
      name: '弱电安防',
      levels: ['区域', '点位', '设备', '状态'],
      l1: ['核心机房', 'A栋', 'B栋'],
      l2ByL1: {
        '核心机房': ['01列机柜', '02列机柜', 'UPS间'],
        'A栋': ['3F弱电间', '东侧走廊', '1F消控室'],
        'B栋': ['1F大堂', '2F配电井', '屋面桥架'],
      },
      l3: ['机柜布线', '核心交换机', '光纤跳线', '半球监控', '配线架'],
      l4: ['施工前', '施工中', '整改后', '验收完成'],
    ),
    'datacenter': TagTemplate(
      name: '机房巡检',
      levels: ['分区', '机柜', '部位', '结论'],
      l1: ['A区微模块', 'B区托管区', '配电室'],
      l2ByL1: {
        'A区微模块': ['A01机柜', 'A02机柜', '列头柜'],
        'B区托管区': ['B05机柜', 'B06机柜'],
        '配电室': ['1号UPS', '市电进线柜'],
      },
      l3: ['正面面板', '背面理线', '接地端子', '标签粘贴', 'PDU供电'],
      l4: ['正常', '待整改', '已复核'],
    ),
  };

  late TagTemplate currentTags = tagTemplates['campus']!.deepCopy();
  List<String> selectedTags = ['核心机房', '01列机柜', '机柜布线', '验收完成'];
  bool watermarkEnabled = true;
  bool gridEnabled = false;
  List<PhotoItem> photos = [];

  // Tool 2: Notes
  List<NoteItem> notes = [
    NoteItem(
      id: 'n-1',
      title: '核心交换机管理地址',
      body: '192.168.10.1 / VLAN100 上联口 Gi0/24',
      pinned: true,
      updatedAt: '今天 14:20',
    ),
    NoteItem(
      id: 'n-2',
      title: '补打 B栋 2F 配电井标签',
      body: '带 12mm 白底黑字标签纸',
      isTodo: true,
      done: false,
      updatedAt: '今天 15:10',
    ),
  ];

  // Tool 3: LAN
  List<LanDevice> lanDevices = [
    const LanDevice(name: 'Windows 实施终端', ip: '192.168.1.100', port: 8765),
  ];
  int activeLanDeviceIndex = 0;
  List<LanTransferItem> lanItems = [];

  // Tool 4: File & Git-like Version Management
  List<ManagedFile> files = [
    ManagedFile(
      id: 'f-0',
      project: '全局',
      isGlobal: true,
      name: '交换机通用开局命令速查.txt',
      ext: 'TXT',
      currentVersion: 'v1.2',
      versions: [
        FileVersion(ver: 'v1.2', time: '12-17 10:15', size: '18 KB', note: '补充华为 S5735 堆叠与 SSH 加固命令'),
        FileVersion(ver: 'v1.1', time: '12-10 16:40', size: '15 KB', note: '新增 H3C VLAN 批量划分脚本'),
        FileVersion(ver: 'v1.0', time: '11-28 09:00', size: '11 KB', note: '初始通用版本'),
      ],
    ),
    ManagedFile(
      id: 'f-1',
      project: '智慧园区三期',
      isGlobal: false,
      name: '核心机房_点位与IP分配表.xlsx',
      ext: 'XLSX',
      currentVersion: 'v2.1',
      versions: [
        FileVersion(ver: 'v2.1', time: '12-17 15:30', size: '142 KB', note: '核对 01/02 列机柜管理口 IP'),
        FileVersion(ver: 'v2.0', time: '12-16 18:10', size: '138 KB', note: '新增 B 栋弱电间 24 个监控点位'),
        FileVersion(ver: 'v1.0', time: '12-12 11:00', size: '96 KB', note: '初版规划表'),
      ],
    ),
  ];

  LanDevice get activeLanDevice =>
      lanDevices.isNotEmpty ? lanDevices[activeLanDeviceIndex.clamp(0, lanDevices.length - 1)] : const LanDevice(name: '未连接', ip: '192.168.1.100');

  String _nowStamp() {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    return '${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} $hh:$mm';
  }

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw == null || raw.isEmpty) return;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['activeProject'] is String) activeProject = data['activeProject'] as String;
      if (data['projects'] is List) {
        final list = (data['projects'] as List).map((e) => e.toString()).toList();
        if (list.isNotEmpty) projects = list;
      }
      if (data['toolOrder'] is List) {
        final list = (data['toolOrder'] as List).map((e) => e.toString()).toList();
        if (list.length == 4) toolOrder = list;
      }
      if (data['notes'] is List) {
        notes = (data['notes'] as List).map((e) => NoteItem.fromJson(Map<String, dynamic>.from(e as Map))).toList();
      }
      if (data['files'] is List) {
        files = (data['files'] as List).map((e) => ManagedFile.fromJson(Map<String, dynamic>.from(e as Map))).toList();
      }
      if (data['photos'] is List) {
        photos = (data['photos'] as List).map((e) => PhotoItem.fromJson(Map<String, dynamic>.from(e as Map))).toList();
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = jsonEncode({
        'activeProject': activeProject,
        'projects': projects,
        'toolOrder': toolOrder,
        'notes': notes.map((n) => n.toJson()).toList(),
        'files': files.map((f) => f.toJson()).toList(),
        'photos': photos.map((p) => p.toJson()).toList(),
      });
      await prefs.setString(_storageKey, payload);
    } catch (_) {}
  }

  void switchProject(String name) {
    activeProject = name;
    notifyListeners();
    save();
  }

  void addProject(String name) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    if (!projects.contains(clean)) projects.add(clean);
    activeProject = clean;
    notifyListeners();
    save();
  }

  void reorderTools(int oldIndex, int newIndex) {
    if (newIndex > oldIndex) newIndex -= 1;
    final item = toolOrder.removeAt(oldIndex);
    toolOrder.insert(newIndex, item);
    notifyListeners();
    save();
  }

  // --- Photo & Tag Actions ---
  void selectTag(int level, String value) {
    selectedTags[level] = value;
    if (level == 0) {
      final validL2 = currentTags.getL2Options(value);
      if (!validL2.contains(selectedTags[1])) {
        selectedTags[1] = validL2.first;
      }
    }
    notifyListeners();
  }

  void addTagValue(int level, String value) {
    final v = value.trim();
    if (v.isEmpty) return;
    if (level == 0) {
      if (!currentTags.l1.contains(v)) {
        currentTags.l1.add(v);
        currentTags.l2ByL1[v] = ['默认点位'];
      }
      selectTag(0, v);
    } else if (level == 1) {
      final parent = selectedTags[0];
      currentTags.l2ByL1.putIfAbsent(parent, () => []);
      if (!currentTags.l2ByL1[parent]!.contains(v)) currentTags.l2ByL1[parent]!.add(v);
      selectTag(1, v);
    } else if (level == 2) {
      if (!currentTags.l3.contains(v)) currentTags.l3.add(v);
      selectTag(2, v);
    } else {
      if (!currentTags.l4.contains(v)) currentTags.l4.add(v);
      selectTag(3, v);
    }
    notifyListeners();
  }

  void switchTagTemplate(String key) {
    final tpl = tagTemplates[key];
    if (tpl == null) return;
    activeTemplateKey = key;
    currentTags = tpl.deepCopy();
    selectedTags = [
      currentTags.l1.first,
      currentTags.getL2Options(currentTags.l1.first).first,
      currentTags.l3.first,
      currentTags.l4.first,
    ];
    notifyListeners();
  }

  String importTagTemplateJson(String rawJson) {
    final parsed = jsonDecode(rawJson) as Map<String, dynamic>;
    final tpl = TagTemplate.fromJson(parsed);
    final key = 'custom_${DateTime.now().millisecondsSinceEpoch}';
    tagTemplates[key] = tpl.deepCopy();
    activeTemplateKey = key;
    currentTags = tpl.deepCopy();
    selectedTags = [
      currentTags.l1.first,
      currentTags.getL2Options(currentTags.l1.first).first,
      currentTags.l3.first,
      currentTags.l4.first,
    ];
    notifyListeners();
    return tpl.name;
  }

  void addPhoto({String? localPath}) {
    final now = DateTime.now();
    final dateCompact =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final hhmm = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    photos.insert(
      0,
      PhotoItem(
        id: 'p-${now.millisecondsSinceEpoch}',
        project: activeProject,
        tags: List<String>.from(selectedTags),
        timestamp: hhmm,
        dateCompact: dateCompact,
        localPath: localPath,
      ),
    );
    notifyListeners();
    save();
  }

  // --- Notes Actions ---
  void addNote({required String title, required String body, bool isTodo = false}) {
    notes.insert(
      0,
      NoteItem(
        id: 'n-${DateTime.now().millisecondsSinceEpoch}',
        title: title.trim(),
        body: body.trim(),
        isTodo: isTodo,
        updatedAt: _nowStamp(),
      ),
    );
    notifyListeners();
    save();
  }

  void toggleNoteDone(String id) {
    final n = notes.firstWhere((e) => e.id == id);
    n.done = !n.done;
    notifyListeners();
    save();
  }

  void toggleNotePin(String id) {
    final n = notes.firstWhere((e) => e.id == id);
    n.pinned = !n.pinned;
    notifyListeners();
    save();
  }

  void deleteNote(String id) {
    notes.removeWhere((e) => e.id == id);
    notifyListeners();
    save();
  }

  // --- File & Git Version Actions ---
  ManagedFile addManagedFile({
    required String name,
    required String project,
    bool isGlobal = false,
    String version = 'v1.0',
    String size = '120 KB',
    String note = '初始版本',
    String? localPath,
  }) {
    final parts = name.split('.');
    final ext = parts.length > 1 ? parts.last.toUpperCase() : 'FILE';
    final item = ManagedFile(
      id: 'f-${DateTime.now().millisecondsSinceEpoch}',
      project: project,
      isGlobal: isGlobal,
      name: name,
      ext: ext.length > 4 ? ext.substring(0, 4) : ext,
      currentVersion: version,
      versions: [
        FileVersion(ver: version, time: _nowStamp(), size: size, note: note, localPath: localPath),
      ],
    );
    files.insert(0, item);
    notifyListeners();
    save();
    return item;
  }

  void commitNewVersion(String fileId, {required String ver, required String note, String size = '150 KB', String? localPath}) {
    final f = files.firstWhere((e) => e.id == fileId);
    f.versions.insert(
      0,
      FileVersion(ver: ver, time: _nowStamp(), size: size, note: note, localPath: localPath),
    );
    f.currentVersion = ver;
    notifyListeners();
    save();
  }

  void checkoutVersion(String fileId, String ver) {
    final f = files.firstWhere((e) => e.id == fileId);
    f.currentVersion = ver;
    notifyListeners();
    save();
  }

  void toggleFileGlobal(String fileId) {
    final f = files.firstWhere((e) => e.id == fileId);
    f.isGlobal = !f.isGlobal;
    notifyListeners();
    save();
  }

  void deleteFileVersion(String fileId, String ver) {
    final f = files.firstWhere((e) => e.id == fileId);
    if (f.versions.length <= 1) return;
    f.versions.removeWhere((v) => v.ver == ver);
    if (f.currentVersion == ver) {
      f.currentVersion = f.versions.first.ver;
    }
    notifyListeners();
    save();
  }

  void deleteManagedFile(String fileId) {
    files.removeWhere((e) => e.id == fileId);
    notifyListeners();
    save();
  }

  void saveLanFileToManager(LanTransferItem item) {
    final fileName = item.fileName ?? '未命名文件';
    final existingIdx = files.indexWhere((f) => f.name == fileName);
    if (existingIdx >= 0) {
      final f = files[existingIdx];
      final nextVer = 'v1.${f.versions.length}';
      commitNewVersion(
        f.id,
        ver: nextVer,
        note: '局域网接收自 ${item.sender}',
        size: item.sizeText ?? '未知',
      );
    } else {
      addManagedFile(
        name: fileName,
        project: (item.project != null && item.project!.isNotEmpty) ? item.project! : activeProject,
        version: (item.version != null && item.version!.isNotEmpty) ? item.version! : 'v1.0',
        size: item.sizeText ?? '未知',
        note: '局域网接收自 ${item.sender}',
      );
    }
    item.savedToFiles = true;
    notifyListeners();
  }
}
