import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/models.dart';

class AppState extends ChangeNotifier {
  static const _storageKey = 'fieldkit_state_v2';

  String activeProject = '默认项目';
  List<String> projects = ['默认项目'];
  List<String> toolOrder = ['photo', 'notes', 'lan', 'files'];

  // Tool 1: Photo Archiving & Tag Templates (clean initial state without sample data)
  String? activeTemplateKey = 'default';
  Map<String, TagTemplate> tagTemplates = {
    'default': TagTemplate(
      name: '默认模板',
      levels: ['区域', '点位', '设备', '状态'],
      l1: [],
      l2ByL1: {},
      l3: [],
      l4: [],
    ),
  };

  TagTemplate? get currentTags => activeTemplateKey != null ? tagTemplates[activeTemplateKey] : null;

  List<String> selectedTags = ['', '', '', ''];
  bool watermarkEnabled = true;
  bool gridEnabled = false;
  String cameraAspectRatio = '4:3'; // '4:3' | '16:9' | '1:1' | 'full'
  List<PhotoItem> photos = [];

  // Tool 2: Notes
  List<NoteItem> notes = [];

  // Tool 3: LAN
  List<LanDevice> lanDevices = [];
  int activeLanDeviceIndex = 0;
  List<LanTransferItem> lanItems = [];

  // Tool 4: File & Git-like Version Management
  List<ManagedFile> files = [];

  LanDevice? get activeLanDevice =>
      lanDevices.isNotEmpty ? lanDevices[activeLanDeviceIndex.clamp(0, lanDevices.length - 1)] : null;

  String _nowStamp() {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    return '${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} $hh:$mm';
  }

  void _syncSelectedTagsWithCurrentTemplate({bool autoPickFirst = false}) {
    final tpl = currentTags;
    if (tpl == null) {
      selectedTags = ['', '', '', ''];
      return;
    }
    if (selectedTags.length != 4) {
      selectedTags = ['', '', '', ''];
    }

    if (selectedTags[0].isNotEmpty && !tpl.l1.contains(selectedTags[0])) {
      selectedTags[0] = '';
    }
    if (autoPickFirst && selectedTags[0].isEmpty && tpl.l1.isNotEmpty) {
      selectedTags[0] = tpl.l1.first;
    }

    final validL2 = tpl.getL2Options(selectedTags[0]);
    if (selectedTags[1].isNotEmpty && !validL2.contains(selectedTags[1])) {
      selectedTags[1] = '';
    }
    if (autoPickFirst && selectedTags[1].isEmpty && validL2.isNotEmpty) {
      selectedTags[1] = validL2.first;
    }

    if (selectedTags[2].isNotEmpty && !tpl.l3.contains(selectedTags[2])) {
      selectedTags[2] = '';
    }
    if (autoPickFirst && selectedTags[2].isEmpty && tpl.l3.isNotEmpty) {
      selectedTags[2] = tpl.l3.first;
    }

    if (selectedTags[3].isNotEmpty && !tpl.l4.contains(selectedTags[3])) {
      selectedTags[3] = '';
    }
    if (autoPickFirst && selectedTags[3].isEmpty && tpl.l4.isNotEmpty) {
      selectedTags[3] = tpl.l4.first;
    }
  }

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw == null || raw.isEmpty) return;
      final data = jsonDecode(raw) as Map<String, dynamic>;

      if (data['projects'] is List) {
        final list = (data['projects'] as List).map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
        if (list.isNotEmpty) projects = list;
      }
      if (data['activeProject'] is String && projects.contains(data['activeProject'])) {
        activeProject = data['activeProject'] as String;
      } else {
        activeProject = projects.first;
      }

      if (data['toolOrder'] is List) {
        final list = (data['toolOrder'] as List).map((e) => e.toString()).toList();
        if (list.length == 4) toolOrder = list;
      }

      if (data['tagTemplates'] is Map) {
        final rawMap = Map<String, dynamic>.from(data['tagTemplates'] as Map);
        final parsed = <String, TagTemplate>{};
        for (final entry in rawMap.entries) {
          if (entry.value is Map) {
            try {
              parsed[entry.key] = TagTemplate.fromJson(Map<String, dynamic>.from(entry.value as Map));
            } catch (_) {}
          }
        }
        tagTemplates = parsed;
      }

      if (data.containsKey('activeTemplateKey')) {
        final key = data['activeTemplateKey']?.toString();
        activeTemplateKey = (key != null && tagTemplates.containsKey(key))
            ? key
            : (tagTemplates.isNotEmpty ? tagTemplates.keys.first : null);
      } else if (activeTemplateKey != null && !tagTemplates.containsKey(activeTemplateKey)) {
        activeTemplateKey = tagTemplates.isNotEmpty ? tagTemplates.keys.first : null;
      }

      if (data['selectedTags'] is List) {
        final list = (data['selectedTags'] as List).map((e) => e.toString()).toList();
        if (list.length == 4) selectedTags = list;
      }
      _syncSelectedTagsWithCurrentTemplate();

      if (data['watermarkEnabled'] is bool) watermarkEnabled = data['watermarkEnabled'] as bool;
      if (data['gridEnabled'] is bool) gridEnabled = data['gridEnabled'] as bool;
      if (data['cameraAspectRatio'] is String) {
        final r = data['cameraAspectRatio'] as String;
        if (const ['4:3', '16:9', '1:1', 'full'].contains(r)) {
          cameraAspectRatio = r;
        }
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
      if (data['lanDevices'] is List) {
        lanDevices = (data['lanDevices'] as List)
            .map((e) => LanDevice.fromJson(Map<String, dynamic>.from(e as Map)))
            .where((d) => d.ip.isNotEmpty)
            .toList();
      }
      if (data['activeLanDeviceIndex'] is num) {
        activeLanDeviceIndex = (data['activeLanDeviceIndex'] as num).toInt();
        if (lanDevices.isEmpty) {
          activeLanDeviceIndex = 0;
        } else {
          activeLanDeviceIndex = activeLanDeviceIndex.clamp(0, lanDevices.length - 1);
        }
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
        'activeTemplateKey': activeTemplateKey,
        'tagTemplates': tagTemplates.map((k, v) => MapEntry(k, v.toJson())),
        'selectedTags': selectedTags,
        'watermarkEnabled': watermarkEnabled,
        'gridEnabled': gridEnabled,
        'cameraAspectRatio': cameraAspectRatio,
        'notes': notes.map((n) => n.toJson()).toList(),
        'files': files.map((f) => f.toJson()).toList(),
        'photos': photos.map((p) => p.toJson()).toList(),
        'lanDevices': lanDevices.map((d) => d.toJson()).toList(),
        'activeLanDeviceIndex': activeLanDeviceIndex,
      });
      await prefs.setString(_storageKey, payload);
    } catch (_) {}
  }

  // --- Project Actions ---
  void switchProject(String name) {
    if (!projects.contains(name)) return;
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

  bool renameProject(String oldName, String newName) {
    final clean = newName.trim();
    if (clean.isEmpty || clean == oldName || projects.contains(clean)) return false;
    final idx = projects.indexOf(oldName);
    if (idx < 0) return false;
    projects[idx] = clean;
    if (activeProject == oldName) {
      activeProject = clean;
    }
    for (final f in files) {
      if (f.project == oldName) f.project = clean;
    }
    for (int i = 0; i < photos.length; i++) {
      if (photos[i].project == oldName) {
        photos[i] = photos[i].copyWith(project: clean);
      }
    }
    notifyListeners();
    save();
    return true;
  }

  bool deleteProject(String name) {
    if (projects.length <= 1) return false;
    final removed = projects.remove(name);
    if (!removed) return false;
    if (activeProject == name) {
      activeProject = projects.first;
    }
    notifyListeners();
    save();
    return true;
  }

  void reorderTools(int oldIndex, int newIndex) {
    if (newIndex > oldIndex) newIndex -= 1;
    final item = toolOrder.removeAt(oldIndex);
    toolOrder.insert(newIndex, item);
    notifyListeners();
    save();
  }

  // --- Camera Display Settings ---
  void setCameraAspectRatio(String ratio) {
    if (!const ['4:3', '16:9', '1:1', 'full'].contains(ratio)) return;
    cameraAspectRatio = ratio;
    notifyListeners();
    save();
  }

  void toggleGrid() {
    gridEnabled = !gridEnabled;
    notifyListeners();
    save();
  }

  void toggleWatermark() {
    watermarkEnabled = !watermarkEnabled;
    notifyListeners();
    save();
  }

  // --- Photo & Tag Actions ---
  void selectTag(int level, String value) {
    final tpl = currentTags;
    if (tpl == null || level < 0 || level > 3) return;
    if (selectedTags[level] == value) {
      // Allow deselecting active tag
      selectedTags[level] = '';
      if (level == 0) selectedTags[1] = '';
    } else {
      selectedTags[level] = value;
      if (level == 0) {
        final validL2 = tpl.getL2Options(value);
        if (!validL2.contains(selectedTags[1])) {
          selectedTags[1] = validL2.isNotEmpty ? validL2.first : '';
        }
      }
    }
    notifyListeners();
    save();
  }

  bool addTagValue(int level, String value) {
    final tpl = currentTags;
    final v = value.trim();
    if (tpl == null || v.isEmpty || level < 0 || level > 3) return false;

    if (level == 0) {
      if (!tpl.l1.contains(v)) {
        tpl.l1.add(v);
        tpl.l2ByL1.putIfAbsent(v, () => []);
      }
      selectedTags[0] = v;
      final validL2 = tpl.getL2Options(v);
      if (!validL2.contains(selectedTags[1])) {
        selectedTags[1] = validL2.isNotEmpty ? validL2.first : '';
      }
    } else if (level == 1) {
      final parent = selectedTags[0];
      if (parent.isEmpty) return false;
      tpl.l2ByL1.putIfAbsent(parent, () => []);
      if (!tpl.l2ByL1[parent]!.contains(v)) tpl.l2ByL1[parent]!.add(v);
      selectedTags[1] = v;
    } else if (level == 2) {
      if (!tpl.l3.contains(v)) tpl.l3.add(v);
      selectedTags[2] = v;
    } else {
      if (!tpl.l4.contains(v)) tpl.l4.add(v);
      selectedTags[3] = v;
    }
    notifyListeners();
    save();
    return true;
  }

  void deleteTagValue(int level, String value) {
    final tpl = currentTags;
    if (tpl == null || level < 0 || level > 3) return;

    if (level == 0) {
      tpl.l1.remove(value);
      tpl.l2ByL1.remove(value);
      if (selectedTags[0] == value) {
        selectedTags[0] = tpl.l1.isNotEmpty ? tpl.l1.first : '';
        final validL2 = tpl.getL2Options(selectedTags[0]);
        selectedTags[1] = validL2.isNotEmpty ? validL2.first : '';
      }
    } else if (level == 1) {
      final parent = selectedTags[0];
      if (parent.isNotEmpty) {
        tpl.l2ByL1[parent]?.remove(value);
        if (selectedTags[1] == value) {
          final validL2 = tpl.getL2Options(parent);
          selectedTags[1] = validL2.isNotEmpty ? validL2.first : '';
        }
      }
    } else if (level == 2) {
      tpl.l3.remove(value);
      if (selectedTags[2] == value) {
        selectedTags[2] = tpl.l3.isNotEmpty ? tpl.l3.first : '';
      }
    } else {
      tpl.l4.remove(value);
      if (selectedTags[3] == value) {
        selectedTags[3] = tpl.l4.isNotEmpty ? tpl.l4.first : '';
      }
    }
    notifyListeners();
    save();
  }

  void createTagTemplate({required String name, List<String>? levels}) {
    final cleanName = name.trim().isEmpty ? '自定义模板' : name.trim();
    final cleanLevels = (levels != null && levels.length == 4)
        ? levels.asMap().entries.map((e) {
            final t = e.value.trim();
            const fallback = ['区域', '点位', '设备', '状态'];
            return t.isEmpty ? fallback[e.key] : t;
          }).toList()
        : ['区域', '点位', '设备', '状态'];
    final key = 'tpl_${DateTime.now().millisecondsSinceEpoch}';
    tagTemplates[key] = TagTemplate(
      name: cleanName,
      levels: cleanLevels,
      l1: [],
      l2ByL1: {},
      l3: [],
      l4: [],
    );
    activeTemplateKey = key;
    selectedTags = ['', '', '', ''];
    notifyListeners();
    save();
  }

  void deleteTagTemplate(String key) {
    if (!tagTemplates.containsKey(key)) return;
    tagTemplates.remove(key);
    if (activeTemplateKey == key) {
      if (tagTemplates.isNotEmpty) {
        activeTemplateKey = tagTemplates.keys.first;
        selectedTags = ['', '', '', ''];
        _syncSelectedTagsWithCurrentTemplate(autoPickFirst: true);
      } else {
        activeTemplateKey = null;
        selectedTags = ['', '', '', ''];
      }
    }
    notifyListeners();
    save();
  }

  void switchTagTemplate(String key) {
    if (!tagTemplates.containsKey(key)) return;
    activeTemplateKey = key;
    selectedTags = ['', '', '', ''];
    _syncSelectedTagsWithCurrentTemplate(autoPickFirst: true);
    notifyListeners();
    save();
  }

  String importTagTemplateJson(String rawJson) {
    final parsed = jsonDecode(rawJson) as Map<String, dynamic>;
    final tpl = TagTemplate.fromJson(parsed);
    final key = 'custom_${DateTime.now().millisecondsSinceEpoch}';
    tagTemplates[key] = tpl.deepCopy();
    activeTemplateKey = key;
    selectedTags = ['', '', '', ''];
    _syncSelectedTagsWithCurrentTemplate(autoPickFirst: true);
    notifyListeners();
    save();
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

  void deletePhoto(String id) {
    final idx = photos.indexWhere((p) => p.id == id);
    if (idx < 0) return;
    final path = photos[idx].localPath;
    photos.removeAt(idx);
    if (path != null && path.isNotEmpty) {
      try {
        final f = File(path);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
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

  // --- LAN Device Actions ---
  void addLanDevice(LanDevice device, {bool select = true}) {
    final existingIdx = lanDevices.indexWhere((d) => d.ip == device.ip && d.port == device.port);
    if (existingIdx >= 0) {
      lanDevices[existingIdx] = device;
      if (select) activeLanDeviceIndex = existingIdx;
    } else {
      lanDevices.insert(0, device);
      if (select) activeLanDeviceIndex = 0;
    }
    notifyListeners();
    save();
  }

  void selectLanDevice(int index) {
    if (index < 0 || index >= lanDevices.length) return;
    activeLanDeviceIndex = index;
    notifyListeners();
    save();
  }

  void deleteLanDevice(int index) {
    if (index < 0 || index >= lanDevices.length) return;
    lanDevices.removeAt(index);
    if (lanDevices.isEmpty) {
      activeLanDeviceIndex = 0;
    } else if (activeLanDeviceIndex >= lanDevices.length) {
      activeLanDeviceIndex = lanDevices.length - 1;
    }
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
