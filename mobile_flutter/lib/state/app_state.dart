import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/models.dart';
import '../models/vision_models.dart';
import '../widgets/sketch_widgets.dart';

class AppState extends ChangeNotifier {
  static const _storageKey = 'fieldkit_state_v2';
  static const String appVersion = '2.0.0-vision';
  static const List<String> allToolIds = [
    'photo',
    'blueprint',
    'inspection',
    'toolkit',
    'notes',
    'lan',
    'files',
  ];

  bool isLoaded = false;
  String? lastPersistenceError;

  String activeProject = '默认项目';
  List<String> projects = ['默认项目'];
  List<String> toolOrder = List<String>.from(allToolIds);

  // User-configurable settings
  String deviceName = '小华手机端';
  int lanDefaultPort = 8765;
  int photoJpegQuality = 85;
  bool watermarkShowTime = true;
  String watermarkCustomText = '';
  SketchPaperStyle paperStyle = SketchPaperStyle.lined;

  // Tool 1: Photo Archiving & True Tree N-Level Tag Templates (isolated per project)
  int _idCounter = 0;
  final Map<String, ProjectTagData> _projectTagData = {
    '默认项目': ProjectTagData.initial(),
  };
  final Map<String, int> _projectPhotoSeq = {};

  // Future Vision modules (isolated per project)
  final Map<String, ProjectBlueprint> _projectBlueprints = {};
  List<RackUnit> rackUnits = [];
  List<InspectionItem> inspectionItems = [];
  List<DefectTicket> defects = [];
  final Map<String, SignatureRecord> _projectSignatures = {};

  ProjectTagData _tagDataFor(String projectName) =>
      _projectTagData.putIfAbsent(projectName, ProjectTagData.initial);

  ProjectTagData get _activeTagData => _tagDataFor(activeProject);

  String? get activeTemplateKey => _activeTagData.activeTemplateKey;
  set activeTemplateKey(String? value) => _activeTagData.activeTemplateKey = value;

  Map<String, TagTemplate> get tagTemplates => _activeTagData.tagTemplates;
  set tagTemplates(Map<String, TagTemplate> value) => _activeTagData.tagTemplates = value;

  TagTemplate? get currentTags => _activeTagData.currentTags;

  List<String> get selectedTags => _activeTagData.selectedTags;
  set selectedTags(List<String> value) => _activeTagData.selectedTags = value;

  List<PhotoItem> photosForProject(String projectName) =>
      photos.where((p) => p.project == projectName).toList(growable: false);

  List<PhotoItem> get currentProjectPhotos => photosForProject(activeProject);

  int tagTemplateCountForProject(String projectName) =>
      _projectTagData[projectName]?.tagTemplates.length ?? 1;

  /// Returns names of removed projects that still have photos, files, vision records, or tag templates preserved.
  List<String> get archivedProjectNames {
    final activeSet = projects.toSet();
    final archived = <String>{};
    for (final p in photos) {
      if (p.project.isNotEmpty && !activeSet.contains(p.project)) archived.add(p.project);
    }
    for (final f in files) {
      if (f.project.isNotEmpty && !f.isGlobal && !activeSet.contains(f.project)) archived.add(f.project);
    }
    for (final k in _projectTagData.keys) {
      if (k.isNotEmpty && !activeSet.contains(k)) archived.add(k);
    }
    for (final k in _projectBlueprints.keys) {
      if (k.isNotEmpty && !activeSet.contains(k)) archived.add(k);
    }
    for (final r in rackUnits) {
      if (r.project.isNotEmpty && !activeSet.contains(r.project)) archived.add(r.project);
    }
    for (final c in inspectionItems) {
      if (c.project.isNotEmpty && !activeSet.contains(c.project)) archived.add(c.project);
    }
    for (final d in defects) {
      if (d.project.isNotEmpty && !activeSet.contains(d.project)) archived.add(d.project);
    }
    for (final k in _projectSignatures.keys) {
      if (k.isNotEmpty && !activeSet.contains(k)) archived.add(k);
    }
    return archived.toList()..sort();
  }

  bool watermarkEnabled = true;
  bool gridEnabled = false;
  String cameraAspectRatio = 'full'; // 'full' | '4:3' | '16:9' | '1:1'
  List<PhotoItem> photos = [];

  // Tool 2: Notes
  List<NoteItem> notes = [];

  // Tool 3: LAN
  List<LanDevice> lanDevices = [];
  int activeLanDeviceIndex = 0;
  List<LanTransferItem> lanItems = [];
  Set<String> savedLanItemIds = {};

  // Tool 4: File & Git-like Version Management
  List<ManagedFile> files = [];

  LanDevice? get activeLanDevice =>
      lanDevices.isNotEmpty ? lanDevices[activeLanDeviceIndex.clamp(0, lanDevices.length - 1)] : null;

  bool isLanItemSaved(String itemId) => savedLanItemIds.contains(itemId);

  String _nowStamp() {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    return '${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} $hh:$mm';
  }

  String _nextUniqueTemplateKey(String prefix) {
    final base = '${prefix}_${DateTime.now().millisecondsSinceEpoch}';
    if (!tagTemplates.containsKey(base)) return base;
    String candidate;
    do {
      candidate = '${base}_${++_idCounter}';
    } while (tagTemplates.containsKey(candidate));
    return candidate;
  }

  int _nextPhotoSeqFor(String projectName) {
    int maxSeq = _projectPhotoSeq[projectName] ?? 0;
    int count = 0;
    for (final p in photos) {
      if (p.project == projectName) {
        count++;
        if ((p.seqNo ?? 0) > maxSeq) maxSeq = p.seqNo!;
      }
    }
    final next = (maxSeq > count ? maxSeq : count) + 1;
    _projectPhotoSeq[projectName] = next;
    return next;
  }

  void _syncSelectedTagsWithCurrentTemplate({bool autoPickFirst = false}) {
    _activeTagData.syncSelectedTags(autoPickFirst: autoPickFirst);
  }

  Map<String, dynamic> _toPayloadMap() => {
        'activeProject': activeProject,
        'projects': projects,
        'toolOrder': toolOrder,
        'deviceName': deviceName,
        'lanDefaultPort': lanDefaultPort,
        'photoJpegQuality': photoJpegQuality,
        'watermarkShowTime': watermarkShowTime,
        'watermarkCustomText': watermarkCustomText,
        'paperStyle': paperStyle.name,
        'projectTagData': _projectTagData.map((k, v) => MapEntry(k, v.toJson())),
        'projectPhotoSeq': _projectPhotoSeq,
        'projectBlueprints': _projectBlueprints.map((k, v) => MapEntry(k, v.toJson())),
        'rackUnits': rackUnits.map((r) => r.toJson()).toList(),
        'inspectionItems': inspectionItems.map((c) => c.toJson()).toList(),
        'defects': defects.map((d) => d.toJson()).toList(),
        'projectSignatures': _projectSignatures.map((k, v) => MapEntry(k, v.toJson())),
        'watermarkEnabled': watermarkEnabled,
        'gridEnabled': gridEnabled,
        'cameraAspectRatio': cameraAspectRatio,
        'notes': notes.map((n) => n.toJson()).toList(),
        'files': files.map((f) => f.toJson()).toList(),
        'photos': photos.map((p) => p.toJson()).toList(),
        'lanDevices': lanDevices.map((d) => d.toJson()).toList(),
        'activeLanDeviceIndex': activeLanDeviceIndex,
        'savedLanItemIds': savedLanItemIds.toList(),
      };

  void _applyPayloadMap(Map<String, dynamic> data) {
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
      final raw = (data['toolOrder'] as List).map((e) => e.toString()).toList();
      final migrated = <String>[];
      for (final id in raw) {
        if (allToolIds.contains(id) && !migrated.contains(id)) {
          migrated.add(id);
        }
      }
      for (final id in allToolIds) {
        if (!migrated.contains(id)) {
          migrated.add(id);
        }
      }
      toolOrder = migrated;
    }

    if (data['deviceName'] is String && (data['deviceName'] as String).trim().isNotEmpty) {
      deviceName = (data['deviceName'] as String).trim();
    }
    if (data['lanDefaultPort'] is num) {
      final p = (data['lanDefaultPort'] as num).toInt();
      if (p > 0 && p <= 65535) lanDefaultPort = p;
    }
    if (data['photoJpegQuality'] is num) {
      photoJpegQuality = (data['photoJpegQuality'] as num).toInt().clamp(60, 100);
    }
    if (data['watermarkShowTime'] is bool) {
      watermarkShowTime = data['watermarkShowTime'] as bool;
    }
    if (data['watermarkCustomText'] is String) {
      watermarkCustomText = data['watermarkCustomText'] as String;
    }
    if (data['paperStyle'] is String) {
      paperStyle = SketchPaperStyle.fromName(data['paperStyle'] as String);
    }

    if (data['projectTagData'] is Map) {
      _projectTagData.clear();
      final rawMap = Map<String, dynamic>.from(data['projectTagData'] as Map);
      for (final entry in rawMap.entries) {
        final projectKey = entry.key.trim();
        if (projectKey.isEmpty || entry.value is! Map) continue;
        _projectTagData[projectKey] = ProjectTagData.fromJson(
          Map<String, dynamic>.from(entry.value as Map),
        );
      }
    } else {
      _projectTagData.clear();
      final hasLegacyTags = data.containsKey('tagTemplates') ||
          data.containsKey('activeTemplateKey') ||
          data.containsKey('selectedTags');
      if (hasLegacyTags) {
        final legacy = ProjectTagData.fromJson(data);
        for (final p in projects) {
          _projectTagData[p] = legacy.deepCopy(preserveSelection: p == activeProject)..syncSelectedTags();
        }
      }
    }
    for (final p in projects) {
      _tagDataFor(p);
    }
    _syncSelectedTagsWithCurrentTemplate();

    _projectPhotoSeq.clear();
    if (data['projectPhotoSeq'] is Map) {
      final rawSeq = Map<String, dynamic>.from(data['projectPhotoSeq'] as Map);
      for (final entry in rawSeq.entries) {
        final v = (entry.value as num?)?.toInt();
        if (v != null && v > 0) _projectPhotoSeq[entry.key] = v;
      }
    }

    _projectBlueprints.clear();
    if (data['projectBlueprints'] is Map) {
      final rawBp = Map<String, dynamic>.from(data['projectBlueprints'] as Map);
      for (final entry in rawBp.entries) {
        final projectKey = entry.key.trim();
        if (projectKey.isEmpty || entry.value is! Map) continue;
        final bp = ProjectBlueprint.fromJson(Map<String, dynamic>.from(entry.value as Map));
        bp.project = projectKey;
        _projectBlueprints[projectKey] = bp;
      }
    }
    rackUnits = (data['rackUnits'] is List)
        ? (data['rackUnits'] as List)
            .whereType<Map>()
            .map((e) => RackUnit.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <RackUnit>[];
    inspectionItems = (data['inspectionItems'] is List)
        ? (data['inspectionItems'] as List)
            .whereType<Map>()
            .map((e) => InspectionItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <InspectionItem>[];
    defects = (data['defects'] is List)
        ? (data['defects'] as List)
            .whereType<Map>()
            .map((e) => DefectTicket.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <DefectTicket>[];
    _projectSignatures.clear();
    if (data['projectSignatures'] is Map) {
      final rawSig = Map<String, dynamic>.from(data['projectSignatures'] as Map);
      for (final entry in rawSig.entries) {
        final projectKey = entry.key.trim();
        if (projectKey.isEmpty || entry.value is! Map) continue;
        _projectSignatures[projectKey] = SignatureRecord.fromJson(Map<String, dynamic>.from(entry.value as Map));
      }
    }

    if (data['watermarkEnabled'] is bool) watermarkEnabled = data['watermarkEnabled'] as bool;
    if (data['gridEnabled'] is bool) gridEnabled = data['gridEnabled'] as bool;
    if (data['cameraAspectRatio'] is String) {
      final r = data['cameraAspectRatio'] as String;
      if (const ['full', '4:3', '16:9', '1:1'].contains(r)) {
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
      photos = (data['photos'] as List).map((e) {
        final item = PhotoItem.fromJson(Map<String, dynamic>.from(e as Map));
        return item.project.trim().isEmpty ? item.copyWith(project: projects.first) : item;
      }).toList();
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
    savedLanItemIds = (data['savedLanItemIds'] is List)
        ? (data['savedLanItemIds'] as List).map((e) => e.toString()).toSet()
        : <String>{};
  }

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        _applyPayloadMap(data);
      }
      lastPersistenceError = null;
    } catch (e) {
      lastPersistenceError = '读取本地配置失败：$e';
      debugPrint('AppState.load error: $e');
    } finally {
      isLoaded = true;
      notifyListeners();
    }
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = jsonEncode(_toPayloadMap());
      await prefs.setString(_storageKey, payload);
      lastPersistenceError = null;
    } catch (e) {
      lastPersistenceError = '保存本地数据失败：$e';
      debugPrint('AppState.save error: $e');
      notifyListeners();
    }
  }

  String exportFullBackupJson() => const JsonEncoder.withIndent('  ').convert({
        'format': 'fieldkit_backup_v1',
        'exportedAt': DateTime.now().toIso8601String(),
        'appVersion': appVersion,
        'state': _toPayloadMap(),
      });

  void importFullBackupJson(String rawJson) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map) {
      throw const FormatException('备份文件不是有效的 JSON 对象');
    }
    final map = Map<String, dynamic>.from(decoded);
    final stateMap = map['state'] is Map
        ? Map<String, dynamic>.from(map['state'] as Map)
        : (map.containsKey('projects') ? map : null);
    if (stateMap == null) {
      throw const FormatException('未识别的 FieldKit 备份格式');
    }
    _applyPayloadMap(stateMap);
    notifyListeners();
    save();
  }

  // --- Settings Actions ---
  void updateSettings({
    String? deviceName,
    int? lanDefaultPort,
    int? photoJpegQuality,
    bool? watermarkShowTime,
    String? watermarkCustomText,
    SketchPaperStyle? paperStyle,
  }) {
    if (deviceName != null && deviceName.trim().isNotEmpty) {
      this.deviceName = deviceName.trim();
    }
    if (lanDefaultPort != null && lanDefaultPort > 0 && lanDefaultPort <= 65535) {
      this.lanDefaultPort = lanDefaultPort;
    }
    if (photoJpegQuality != null) {
      this.photoJpegQuality = photoJpegQuality.clamp(60, 100);
    }
    if (watermarkShowTime != null) {
      this.watermarkShowTime = watermarkShowTime;
    }
    if (watermarkCustomText != null) {
      this.watermarkCustomText = watermarkCustomText.trim();
    }
    if (paperStyle != null) {
      this.paperStyle = paperStyle;
    }
    notifyListeners();
    save();
  }

  void updatePaperStyle(SketchPaperStyle style) {
    if (paperStyle == style) return;
    paperStyle = style;
    notifyListeners();
    save();
  }

  // --- Project Actions ---
  void switchProject(String name) {
    if (!projects.contains(name)) return;
    activeProject = name;
    _tagDataFor(name);
    _syncSelectedTagsWithCurrentTemplate();
    notifyListeners();
    save();
  }

  void addProject(String name) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    if (!projects.contains(clean)) projects.add(clean);
    activeProject = clean;
    _tagDataFor(clean);
    _syncSelectedTagsWithCurrentTemplate();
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
    final movedTags = _projectTagData.remove(oldName);
    if (movedTags != null) {
      _projectTagData[clean] = movedTags;
    }
    final movedSeq = _projectPhotoSeq.remove(oldName);
    if (movedSeq != null) {
      _projectPhotoSeq[clean] = movedSeq;
    }
    final movedBp = _projectBlueprints.remove(oldName);
    if (movedBp != null) {
      movedBp.project = clean;
      for (final pin in movedBp.pins) {
        pin.project = clean;
      }
      _projectBlueprints[clean] = movedBp;
    }
    for (final r in rackUnits) {
      if (r.project == oldName) r.project = clean;
    }
    for (final c in inspectionItems) {
      if (c.project == oldName) c.project = clean;
    }
    for (final d in defects) {
      if (d.project == oldName) d.project = clean;
    }
    final movedSig = _projectSignatures.remove(oldName);
    if (movedSig != null) {
      _projectSignatures[clean] = SignatureRecord(
        project: clean,
        signerName: movedSig.signerName,
        signerRole: movedSig.signerRole,
        signedAt: movedSig.signedAt,
        strokes: movedSig.strokes,
      );
    }
    for (final f in files) {
      if (f.project == oldName) f.project = clean;
    }
    for (final n in notes) {
      if (n.project == oldName) n.project = clean;
    }
    for (int i = 0; i < photos.length; i++) {
      if (photos[i].project == oldName) {
        photos[i] = photos[i].copyWith(project: clean);
      }
    }
    _tagDataFor(activeProject);
    _syncSelectedTagsWithCurrentTemplate();
    notifyListeners();
    save();
    return true;
  }

  bool deleteProject(String name, {bool deleteData = false}) {
    if (projects.length <= 1) return false;
    final removed = projects.remove(name);
    if (!removed) return false;
    if (deleteData) {
      purgeArchivedProjectData(name, notify: false);
    }
    if (activeProject == name) {
      activeProject = projects.first;
    }
    _tagDataFor(activeProject);
    _syncSelectedTagsWithCurrentTemplate();
    notifyListeners();
    save();
    return true;
  }

  /// Restores a previously removed project whose archived data still exists.
  void restoreArchivedProject(String name) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    if (!projects.contains(clean)) {
      projects.add(clean);
    }
    activeProject = clean;
    _tagDataFor(clean);
    _syncSelectedTagsWithCurrentTemplate();
    notifyListeners();
    save();
  }

  /// Permanently removes archived photos, files, vision records, and tag templates for a removed project.
  void purgeArchivedProjectData(String name, {bool notify = true}) {
    final toRemovePhotos = photos.where((p) => p.project == name).toList();
    for (final p in toRemovePhotos) {
      _deleteLocalFileIfExists(p.localPath);
    }
    photos.removeWhere((p) => p.project == name);

    final toRemoveFiles = files.where((f) => f.project == name && !f.isGlobal).toList();
    for (final f in toRemoveFiles) {
      for (final v in f.versions) {
        _deleteLocalFileIfExists(v.localPath);
      }
    }
    files.removeWhere((f) => f.project == name && !f.isGlobal);

    _projectTagData.remove(name);
    _projectPhotoSeq.remove(name);
    final removedBp = _projectBlueprints.remove(name);
    if (removedBp != null && removedBp.customImagePath != null && removedBp.customImagePath!.contains('fieldkit_files')) {
      _deleteLocalFileIfExists(removedBp.customImagePath);
    }
    rackUnits.removeWhere((r) => r.project == name);
    inspectionItems.removeWhere((c) => c.project == name);
    defects.removeWhere((d) => d.project == name);
    _projectSignatures.remove(name);

    if (notify) {
      notifyListeners();
      save();
    }
  }

  void _deleteLocalFileIfExists(String? path) {
    if (path == null || path.isEmpty) return;
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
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
    if (!const ['full', '4:3', '16:9', '1:1'].contains(ratio)) return;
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

  // --- True Tree Tag & Template Actions ---
  void selectTag(int level, String value) {
    final tpl = currentTags;
    if (tpl == null || level < 0 || level >= tpl.levelCount) return;
    _syncSelectedTagsWithCurrentTemplate();

    final deselected = selectedTags[level] == value;
    selectedTags[level] = deselected ? '' : value;

    // Cascade-update all subsequent tree-mode levels cleanly
    for (int i = level + 1; i < tpl.levelCount; i++) {
      if (!tpl.levelItems[i].shared) {
        if (deselected) {
          selectedTags[i] = '';
        } else {
          final valid = tpl.getOptionsForLevel(i, selectedTags);
          if (!valid.contains(selectedTags[i])) {
            selectedTags[i] = valid.isNotEmpty ? valid.first : '';
          }
        }
      }
    }

    notifyListeners();
    save();
  }

  /// Directly selects an entire tree path (e.g. when tapping a node in the tree overview).
  void selectTreePath(List<String> treePath) {
    final tpl = currentTags;
    if (tpl == null) return;
    _syncSelectedTagsWithCurrentTemplate();

    int treeCursor = 0;
    for (int i = 0; i < tpl.levelCount; i++) {
      if (tpl.levelItems[i].shared) continue;
      if (treeCursor < treePath.length) {
        selectedTags[i] = treePath[treeCursor];
        treeCursor++;
      } else {
        final valid = tpl.getOptionsForLevel(i, selectedTags);
        selectedTags[i] = valid.isNotEmpty ? valid.first : '';
      }
    }

    notifyListeners();
    save();
  }

  bool addTagValue(int level, String value) {
    final tpl = currentTags;
    final v = value.trim();
    if (tpl == null || v.isEmpty || level < 0 || level >= tpl.levelCount) return false;
    _syncSelectedTagsWithCurrentTemplate();

    final item = tpl.levelItems[level];
    if (item.shared && level > 0) {
      if (!item.sharedOptions.contains(v)) {
        item.sharedOptions.add(v);
      }
    } else {
      final ancestorPath = tpl.resolveAncestorPath(level, selectedTags);
      if (ancestorPath == null) return false;
      final siblings = tpl.findChildrenListForPath(ancestorPath);
      if (siblings == null) return false;
      if (!siblings.any((n) => n.name == v)) {
        siblings.add(TagNode(name: v));
      }
    }

    selectedTags[level] = v;

    // Auto-sync downstream tree levels (clears stale children from previous sibling branch!)
    for (int i = level + 1; i < tpl.levelCount; i++) {
      if (!tpl.levelItems[i].shared) {
        final valid = tpl.getOptionsForLevel(i, selectedTags);
        selectedTags[i] = valid.isNotEmpty ? valid.first : '';
      }
    }

    notifyListeners();
    save();
    return true;
  }

  /// Batch-adds multiple tag values (e.g., split by commas or newlines) at [level].
  int addTagValuesBatch(int level, List<String> rawValues) {
    final cleanList = rawValues.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (cleanList.isEmpty) return 0;
    int added = 0;
    for (final v in cleanList) {
      if (addTagValue(level, v)) added++;
    }
    return added;
  }

  bool renameTagValue(int level, String oldValue, String newValue) {
    final tpl = currentTags;
    final cleanNew = newValue.trim();
    if (tpl == null || cleanNew.isEmpty || cleanNew == oldValue) return false;
    _syncSelectedTagsWithCurrentTemplate();
    final ok = tpl.renameTagValue(level, selectedTags, oldValue, cleanNew);
    if (!ok) return false;
    if (level < selectedTags.length && selectedTags[level] == oldValue) {
      selectedTags[level] = cleanNew;
    }
    notifyListeners();
    save();
    return true;
  }

  void deleteTagValue(int level, String value) {
    final tpl = currentTags;
    if (tpl == null || level < 0 || level >= tpl.levelCount) return;
    _syncSelectedTagsWithCurrentTemplate();

    final item = tpl.levelItems[level];
    if (item.shared && level > 0) {
      item.sharedOptions.remove(value);
    } else {
      final ancestorPath = tpl.resolveAncestorPath(level, selectedTags);
      if (ancestorPath == null) return;
      final siblings = tpl.findChildrenListForPath(ancestorPath);
      siblings?.removeWhere((n) => n.name == value);
    }

    if (selectedTags[level] == value) {
      final remaining = tpl.getOptionsForLevel(level, selectedTags);
      selectedTags[level] = remaining.isNotEmpty ? remaining.first : '';
      for (int i = level + 1; i < tpl.levelCount; i++) {
        if (!tpl.levelItems[i].shared) {
          final valid = tpl.getOptionsForLevel(i, selectedTags);
          selectedTags[i] = valid.isNotEmpty ? valid.first : '';
        }
      }
    }

    _syncSelectedTagsWithCurrentTemplate();
    notifyListeners();
    save();
  }

  bool addTemplateLevel(String levelName, {bool shared = false}) {
    final tpl = currentTags;
    final clean = levelName.trim();
    if (tpl == null || clean.isEmpty) return false;
    tpl.levelItems.add(
      TagLevel(
        name: clean,
        shared: shared && tpl.levelItems.isNotEmpty,
      ),
    );
    selectedTags.add('');
    notifyListeners();
    save();
    return true;
  }

  bool renameTemplateLevel(int levelIndex, String newName) {
    final tpl = currentTags;
    final clean = newName.trim();
    if (tpl == null || clean.isEmpty || levelIndex < 0 || levelIndex >= tpl.levelCount) return false;
    tpl.levelItems[levelIndex].name = clean;
    notifyListeners();
    save();
    return true;
  }

  void toggleTemplateLevelShared(int levelIndex, bool makeShared) {
    final tpl = currentTags;
    if (tpl == null || levelIndex <= 0 || levelIndex >= tpl.levelCount) return;
    final item = tpl.levelItems[levelIndex];
    if (item.shared == makeShared) return;

    final depth = tpl.treeDepthOf(levelIndex);
    if (makeShared) {
      // Tree -> Shared: collect existing names at this tree depth & collapse this depth out of tree
      final existingNames = tpl.collectNamesAtTreeDepth(depth);
      for (final n in existingNames) {
        if (!item.sharedOptions.contains(n)) item.sharedOptions.add(n);
      }
      tpl.collapseTreeDepth(depth);
      item.shared = true;
    } else {
      // Shared -> Tree: attach sharedOptions under current (or first) parent at depth - 1
      final opts = List<String>.from(item.sharedOptions);
      item.shared = false;
      item.sharedOptions = [];
      if (opts.isNotEmpty && depth > 0) {
        final parentPath = tpl.resolveAncestorPath(levelIndex, selectedTags);
        List<TagNode>? targetList = parentPath != null ? tpl.findChildrenListForPath(parentPath) : null;
        if (targetList == null && tpl.tree.isNotEmpty) {
          // Walk first branch down to depth - 1
          List<TagNode> cur = tpl.tree;
          for (int d = 0; d < depth - 1 && cur.isNotEmpty; d++) {
            cur = cur.first.children;
          }
          if (cur.isNotEmpty) targetList = cur.first.children;
        }
        if (targetList != null) {
          final existingDeeper = List<TagNode>.from(targetList);
          targetList.clear();
          for (int i = 0; i < opts.length; i++) {
            targetList.add(
              TagNode(
                name: opts[i],
                children: i == 0 ? existingDeeper : [],
              ),
            );
          }
        }
      }
    }

    _syncSelectedTagsWithCurrentTemplate(autoPickFirst: true);
    notifyListeners();
    save();
  }

  bool deleteTemplateLevel(int levelIndex) {
    final tpl = currentTags;
    if (tpl == null || tpl.levelCount <= 1 || levelIndex < 0 || levelIndex >= tpl.levelCount) return false;

    final wasShared = tpl.levelItems[levelIndex].shared;
    final depth = tpl.treeDepthOf(levelIndex);

    tpl.levelItems.removeAt(levelIndex);
    if (!wasShared) {
      tpl.collapseTreeDepth(depth);
    }

    if (levelIndex < selectedTags.length) {
      selectedTags.removeAt(levelIndex);
    }
    if (tpl.levelItems.isNotEmpty) {
      tpl.levelItems.first.shared = false;
    }

    _syncSelectedTagsWithCurrentTemplate(autoPickFirst: true);
    notifyListeners();
    save();
    return true;
  }

  void createTagTemplate({required String name, required List<String> levelNames}) {
    final cleanName = name.trim().isEmpty ? '自定义模板' : name.trim();
    final validNames = levelNames.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    final finalNames = validNames.isNotEmpty ? validNames : ['区域'];
    final key = _nextUniqueTemplateKey('tpl');
    tagTemplates[key] = TagTemplate(
      name: cleanName,
      levels: finalNames.map((n) => TagLevel(name: n, shared: false)).toList(),
    );
    activeTemplateKey = key;
    selectedTags = List<String>.filled(finalNames.length, '');
    notifyListeners();
    save();
  }

  bool renameTagTemplate(String key, String newName) {
    final clean = newName.trim();
    final tpl = tagTemplates[key];
    if (tpl == null || clean.isEmpty || clean == tpl.name) return false;
    tpl.name = clean;
    notifyListeners();
    save();
    return true;
  }

  void deleteTagTemplate(String key) {
    if (!tagTemplates.containsKey(key)) return;
    tagTemplates.remove(key);
    if (activeTemplateKey == key) {
      if (tagTemplates.isNotEmpty) {
        activeTemplateKey = tagTemplates.keys.first;
        selectedTags = [];
        _syncSelectedTagsWithCurrentTemplate(autoPickFirst: true);
      } else {
        activeTemplateKey = null;
        selectedTags = [];
      }
    }
    notifyListeners();
    save();
  }

  void switchTagTemplate(String key) {
    if (!tagTemplates.containsKey(key)) return;
    activeTemplateKey = key;
    selectedTags = [];
    _syncSelectedTagsWithCurrentTemplate(autoPickFirst: true);
    notifyListeners();
    save();
  }

  String importTagTemplateJson(String rawJson) {
    final parsed = jsonDecode(rawJson) as Map<String, dynamic>;
    final tpl = TagTemplate.fromJson(parsed);
    final key = _nextUniqueTemplateKey('custom');
    tagTemplates[key] = tpl.deepCopy();
    activeTemplateKey = key;
    selectedTags = [];
    _syncSelectedTagsWithCurrentTemplate(autoPickFirst: true);
    notifyListeners();
    save();
    return tpl.name;
  }

  PhotoItem addPhoto({String? localPath, List<String>? tagsOverride}) {
    final now = DateTime.now();
    final dateCompact =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final hhmm = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    final seqNo = _nextPhotoSeqFor(activeProject);
    final item = PhotoItem(
      id: 'p-${now.millisecondsSinceEpoch}-${++_idCounter}',
      project: activeProject,
      tags: List<String>.from(tagsOverride ?? selectedTags),
      timestamp: hhmm,
      dateCompact: dateCompact,
      localPath: localPath,
      seqNo: seqNo,
    );
    photos.insert(0, item);
    notifyListeners();
    save();
    return item;
  }

  bool updatePhotoTags(String photoId, List<String> newTags) {
    final idx = photos.indexWhere((p) => p.id == photoId);
    if (idx < 0) return false;
    photos[idx] = photos[idx].copyWith(tags: newTags);
    notifyListeners();
    save();
    return true;
  }

  void deletePhoto(String id) {
    final idx = photos.indexWhere((p) => p.id == id);
    if (idx < 0) return;
    final path = photos[idx].localPath;
    photos.removeAt(idx);
    _deleteLocalFileIfExists(path);
    notifyListeners();
    save();
  }

  void deletePhotos(Iterable<String> ids) {
    final idSet = ids.toSet();
    if (idSet.isEmpty) return;
    final removed = photos.where((p) => idSet.contains(p.id)).toList();
    if (removed.isEmpty) return;
    photos.removeWhere((p) => idSet.contains(p.id));
    for (final p in removed) {
      _deleteLocalFileIfExists(p.localPath);
    }
    notifyListeners();
    save();
  }

  // --- Notes Actions ---
  NoteItem addNote({
    required String title,
    required String body,
    bool isTodo = false,
    String? project,
  }) {
    final item = NoteItem(
      id: 'n-${DateTime.now().millisecondsSinceEpoch}-${++_idCounter}',
      title: title.trim(),
      body: body.trim(),
      isTodo: isTodo,
      updatedAt: _nowStamp(),
      project: project ?? activeProject,
    );
    notes.insert(0, item);
    notifyListeners();
    save();
    return item;
  }

  bool updateNote(
    String id, {
    required String title,
    required String body,
    required bool isTodo,
    String? project,
  }) {
    final idx = notes.indexWhere((e) => e.id == id);
    if (idx < 0) return false;
    final n = notes[idx];
    n.title = title.trim().isEmpty ? '现场速记' : title.trim();
    n.body = body.trim();
    n.isTodo = isTodo;
    if (!isTodo) n.done = false;
    if (project != null) n.project = project;
    n.updatedAt = _nowStamp();
    notifyListeners();
    save();
    return true;
  }

  void toggleNoteDone(String id) {
    final idx = notes.indexWhere((e) => e.id == id);
    if (idx < 0) return;
    notes[idx].done = !notes[idx].done;
    notifyListeners();
    save();
  }

  void toggleNotePin(String id) {
    final idx = notes.indexWhere((e) => e.id == id);
    if (idx < 0) return;
    notes[idx].pinned = !notes[idx].pinned;
    notifyListeners();
    save();
  }

  NoteItem? deleteNote(String id) {
    final idx = notes.indexWhere((e) => e.id == id);
    if (idx < 0) return null;
    final removed = notes.removeAt(idx);
    notifyListeners();
    save();
    return removed;
  }

  void restoreNote(NoteItem note, {int index = 0}) {
    if (notes.any((e) => e.id == note.id)) return;
    final safeIdx = index.clamp(0, notes.length);
    notes.insert(safeIdx, note);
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
      if (select || lanDevices.length == 1) {
        activeLanDeviceIndex = 0;
      } else {
        activeLanDeviceIndex = (activeLanDeviceIndex + 1).clamp(0, lanDevices.length - 1);
      }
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
    } else if (index < activeLanDeviceIndex) {
      activeLanDeviceIndex -= 1;
    } else if (activeLanDeviceIndex >= lanDevices.length) {
      activeLanDeviceIndex = lanDevices.length - 1;
    }
    notifyListeners();
    save();
  }

  void setLanItems(List<LanTransferItem> items) {
    for (final it in items) {
      if (savedLanItemIds.contains(it.id)) {
        it.savedToFiles = true;
      }
    }
    lanItems = items;
    notifyListeners();
  }

  void prependLanItem(LanTransferItem item) {
    if (lanItems.any((e) => e.id == item.id)) return;
    if (savedLanItemIds.contains(item.id)) {
      item.savedToFiles = true;
    }
    lanItems.insert(0, item);
    notifyListeners();
  }

  void removeLanItem(String itemId) {
    lanItems.removeWhere((e) => e.id == itemId);
    notifyListeners();
  }

  // --- File & Git Version Actions ---
  static String _extractExt(String name) {
    final parts = name.split('.');
    final ext = parts.length > 1 ? parts.last.toUpperCase() : 'FILE';
    return ext.length > 4 ? ext.substring(0, 4) : ext;
  }

  ManagedFile addManagedFile({
    required String name,
    required String project,
    bool isGlobal = false,
    String version = 'v1.0',
    String size = '120 KB',
    String note = '初始版本',
    String? localPath,
  }) {
    final item = ManagedFile(
      id: 'f-${DateTime.now().millisecondsSinceEpoch}-${++_idCounter}',
      project: project,
      isGlobal: isGlobal,
      name: name,
      ext: _extractExt(name),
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

  ManagedFile? findManagedFileByName(String fileName, {String? project, bool? isGlobal}) {
    for (final f in files) {
      if (f.name != fileName) continue;
      if (isGlobal == true && f.isGlobal) return f;
      if (project != null && f.project == project) return f;
    }
    return null;
  }

  String suggestNextVersion(ManagedFile file) {
    int minor = file.versions.length;
    String candidate = 'v1.$minor';
    while (file.hasVersion(candidate)) {
      minor++;
      candidate = 'v1.$minor';
    }
    return candidate;
  }

  bool commitNewVersion(
    String fileId, {
    required String ver,
    required String note,
    String size = '未知',
    String? localPath,
  }) {
    final idx = files.indexWhere((e) => e.id == fileId);
    if (idx < 0) return false;
    final f = files[idx];
    final cleanVer = ver.trim();
    if (cleanVer.isEmpty || f.hasVersion(cleanVer)) return false;
    f.versions.insert(
      0,
      FileVersion(ver: cleanVer, time: _nowStamp(), size: size, note: note, localPath: localPath),
    );
    f.currentVersion = cleanVer;
    notifyListeners();
    save();
    return true;
  }

  bool updateManagedFile(
    String fileId, {
    String? name,
    String? project,
    bool? isGlobal,
  }) {
    final idx = files.indexWhere((e) => e.id == fileId);
    if (idx < 0) return false;
    final f = files[idx];
    if (name != null && name.trim().isNotEmpty) {
      f.name = name.trim();
      f.ext = _extractExt(f.name);
    }
    if (project != null && project.trim().isNotEmpty) {
      f.project = project.trim();
    }
    if (isGlobal != null) {
      f.isGlobal = isGlobal;
    }
    notifyListeners();
    save();
    return true;
  }

  bool updateFileVersionNote(String fileId, String ver, String newNote) {
    final idx = files.indexWhere((e) => e.id == fileId);
    if (idx < 0) return false;
    final f = files[idx];
    for (final v in f.versions) {
      if (v.ver == ver) {
        v.note = newNote.trim().isEmpty ? '更新版本' : newNote.trim();
        notifyListeners();
        save();
        return true;
      }
    }
    return false;
  }

  void checkoutVersion(String fileId, String ver) {
    final idx = files.indexWhere((e) => e.id == fileId);
    if (idx < 0) return;
    files[idx].currentVersion = ver;
    notifyListeners();
    save();
  }

  void toggleFileGlobal(String fileId) {
    final idx = files.indexWhere((e) => e.id == fileId);
    if (idx < 0) return;
    files[idx].isGlobal = !files[idx].isGlobal;
    notifyListeners();
    save();
  }

  void deleteFileVersion(String fileId, String ver) {
    final idx = files.indexWhere((e) => e.id == fileId);
    if (idx < 0) return;
    final f = files[idx];
    if (f.versions.length <= 1) return;
    final removed = f.versions.where((v) => v.ver == ver).toList();
    f.versions.removeWhere((v) => v.ver == ver);
    for (final v in removed) {
      if (v.localPath != null &&
          !f.versions.any((other) => other.localPath == v.localPath)) {
        _deleteManagedLocalFile(v.localPath);
      }
    }
    if (f.currentVersion == ver && f.versions.isNotEmpty) {
      f.currentVersion = f.versions.first.ver;
    }
    notifyListeners();
    save();
  }

  void deleteManagedFile(String fileId) {
    final idx = files.indexWhere((e) => e.id == fileId);
    if (idx < 0) return;
    final f = files.removeAt(idx);
    for (final v in f.versions) {
      _deleteManagedLocalFile(v.localPath);
    }
    notifyListeners();
    save();
  }

  void _deleteManagedLocalFile(String? path) {
    if (path == null || path.isEmpty) return;
    // Only delete copies stored inside our managed app subdirectories so user files elsewhere are untouched
    if (path.contains('fieldkit_files') || path.contains('fieldkit_lan_downloads')) {
      _deleteLocalFileIfExists(path);
    }
  }

  void saveLanFileToManager(
    LanTransferItem item, {
    String? localPath,
    String? sizeText,
    String? targetProject,
  }) {
    final fileName = item.fileName ?? '未命名文件';
    final resolvedProject = (targetProject != null && targetProject.trim().isNotEmpty)
        ? targetProject.trim()
        : ((item.project != null && item.project!.trim().isNotEmpty) ? item.project!.trim() : activeProject);
    final resolvedSize = sizeText ?? item.sizeText ?? '未知';

    final existingIdx = files.indexWhere((f) => f.name == fileName && f.project == resolvedProject);
    if (existingIdx >= 0) {
      final f = files[existingIdx];
      final preferredVer = (item.version != null && item.version!.trim().isNotEmpty && !f.hasVersion(item.version!.trim()))
          ? item.version!.trim()
          : suggestNextVersion(f);
      commitNewVersion(
        f.id,
        ver: preferredVer,
        note: '局域网接收自 ${item.sender}',
        size: resolvedSize,
        localPath: localPath,
      );
    } else {
      addManagedFile(
        name: fileName,
        project: resolvedProject,
        version: (item.version != null && item.version!.trim().isNotEmpty) ? item.version!.trim() : 'v1.0',
        size: resolvedSize,
        note: '局域网接收自 ${item.sender}',
        localPath: localPath,
      );
    }
    item.savedToFiles = true;
    savedLanItemIds.add(item.id);
    notifyListeners();
    save();
  }

  // =========================================================================
  // Future Vision v2.0-vision Modules (Blueprint, Rack, Inspection, Defects, Signature)
  // =========================================================================

  // --- Blueprint & Spatial Pins ---
  ProjectBlueprint blueprintForProject(String projectName) => _projectBlueprints.putIfAbsent(
        projectName,
        () => ProjectBlueprint(project: projectName),
      );

  ProjectBlueprint get currentBlueprint => blueprintForProject(activeProject);

  void setBlueprintTemplate(String templateType, {String? title}) {
    final bp = currentBlueprint;
    bp.templateType = templateType;
    bp.title = title?.trim().isNotEmpty == true ? title!.trim() : ProjectBlueprint.templateLabel(templateType);
    if (templateType != 'custom_image') {
      bp.customImagePath = null;
    }
    notifyListeners();
    save();
  }

  void setBlueprintCustomImage(String imagePath, {String? title}) {
    final bp = currentBlueprint;
    bp.templateType = 'custom_image';
    bp.customImagePath = imagePath;
    bp.title = title?.trim().isNotEmpty == true ? title!.trim() : '自定义导入图纸';
    notifyListeners();
    save();
  }

  BlueprintPin addBlueprintPin({
    required double x,
    required double y,
    required String label,
    String category = 'camera',
    String status = 'planned',
    String ip = '',
    String? uplinkPinId,
    String note = '',
    List<String>? linkedPhotoIds,
  }) {
    final pin = BlueprintPin(
      id: 'pin-${DateTime.now().millisecondsSinceEpoch}-${++_idCounter}',
      project: activeProject,
      x: x.clamp(0.03, 0.97),
      y: y.clamp(0.03, 0.97),
      label: label.trim().isEmpty ? '点位 ${currentBlueprint.pins.length + 1}' : label.trim(),
      category: category,
      status: status,
      ip: ip.trim(),
      uplinkPinId: uplinkPinId,
      note: note.trim(),
      linkedPhotoIds: linkedPhotoIds,
      updatedAt: _nowStamp(),
    );
    currentBlueprint.pins.add(pin);
    notifyListeners();
    save();
    return pin;
  }

  bool updateBlueprintPin(
    String pinId, {
    double? x,
    double? y,
    String? label,
    String? category,
    String? status,
    String? ip,
    String? uplinkPinId,
    bool clearUplink = false,
    String? note,
    List<String>? linkedPhotoIds,
  }) {
    final bp = currentBlueprint;
    final idx = bp.pins.indexWhere((p) => p.id == pinId);
    if (idx < 0) return false;
    bp.pins[idx] = bp.pins[idx].copyWith(
      x: x?.clamp(0.03, 0.97),
      y: y?.clamp(0.03, 0.97),
      label: label?.trim(),
      category: category,
      status: status,
      ip: ip?.trim(),
      uplinkPinId: uplinkPinId,
      clearUplink: clearUplink,
      note: note?.trim(),
      linkedPhotoIds: linkedPhotoIds,
      updatedAt: _nowStamp(),
    );
    notifyListeners();
    save();
    return true;
  }

  void deleteBlueprintPin(String pinId) {
    final bp = currentBlueprint;
    bp.pins.removeWhere((p) => p.id == pinId);
    for (int i = 0; i < bp.pins.length; i++) {
      if (bp.pins[i].uplinkPinId == pinId) {
        bp.pins[i] = bp.pins[i].copyWith(clearUplink: true);
      }
    }
    for (final d in defects) {
      if (d.linkedPinId == pinId) d.linkedPinId = null;
    }
    notifyListeners();
    save();
  }

  // --- Rack Elevation Units ---
  List<RackUnit> rackUnitsForProject(String projectName) =>
      rackUnits.where((r) => r.project == projectName).toList(growable: false)
        ..sort((a, b) => b.startU.compareTo(a.startU));

  List<RackUnit> get currentRackUnits => rackUnitsForProject(activeProject);

  RackUnit addRackUnit({
    String rackName = 'A01 弱电总柜',
    required int startU,
    int heightU = 1,
    required String name,
    String category = 'switch',
    String ip = '',
    String vlan = '',
    double powerWatts = 35,
    int portsUsed = 0,
    int portsTotal = 24,
    String status = 'ok',
    String note = '',
  }) {
    final unit = RackUnit(
      id: 'ru-${DateTime.now().millisecondsSinceEpoch}-${++_idCounter}',
      project: activeProject,
      rackName: rackName.trim().isEmpty ? 'A01 弱电总柜' : rackName.trim(),
      startU: startU.clamp(1, 42),
      heightU: heightU.clamp(1, 12),
      name: name.trim().isEmpty ? '未命名设备' : name.trim(),
      category: category,
      ip: ip.trim(),
      vlan: vlan.trim(),
      powerWatts: powerWatts < 0 ? 0 : powerWatts,
      portsUsed: portsUsed < 0 ? 0 : portsUsed,
      portsTotal: portsTotal < 0 ? 0 : portsTotal,
      status: status,
      note: note.trim(),
    );
    rackUnits.add(unit);
    notifyListeners();
    save();
    return unit;
  }

  bool updateRackUnit(
    String id, {
    String? rackName,
    int? startU,
    int? heightU,
    String? name,
    String? category,
    String? ip,
    String? vlan,
    double? powerWatts,
    int? portsUsed,
    int? portsTotal,
    String? status,
    String? note,
  }) {
    final idx = rackUnits.indexWhere((r) => r.id == id);
    if (idx < 0) return false;
    final r = rackUnits[idx];
    if (rackName != null && rackName.trim().isNotEmpty) r.rackName = rackName.trim();
    if (startU != null) r.startU = startU.clamp(1, 42);
    if (heightU != null) r.heightU = heightU.clamp(1, 12);
    if (name != null && name.trim().isNotEmpty) r.name = name.trim();
    if (category != null) r.category = category;
    if (ip != null) r.ip = ip.trim();
    if (vlan != null) r.vlan = vlan.trim();
    if (powerWatts != null) r.powerWatts = powerWatts < 0 ? 0 : powerWatts;
    if (portsUsed != null) r.portsUsed = portsUsed < 0 ? 0 : portsUsed;
    if (portsTotal != null) r.portsTotal = portsTotal < 0 ? 0 : portsTotal;
    if (status != null) r.status = status;
    if (note != null) r.note = note.trim();
    notifyListeners();
    save();
    return true;
  }

  void deleteRackUnit(String id) {
    rackUnits.removeWhere((r) => r.id == id);
    notifyListeners();
    save();
  }

  // --- Inspection Checklists ---
  static const Map<String, List<List<String>>> inspectionTemplates = {
    '机房综合布线验收': [
      ['机房环境', '机柜垂直度与接地铜排检查', '接地电阻 < 1Ω，前后门锁完好'],
      ['机房环境', 'UPS 蓄电池及双路市电切换', '模拟断电切换无中断'],
      ['布线施工', '六类网线链路通断与标签核对', '两端打签一致，理线整齐无死折'],
      ['布线施工', '光缆熔接衰减抽测', '单模链路损耗 ≤ 0.35dB/km'],
      ['资产归档', '机柜 U 位图与实景照片归档', '每柜正面/背面/铭牌齐全'],
    ],
    '网络割接上线核查': [
      ['割接前备份', '核心交换机运行配置备份', '已同步至文件管理并留存回滚版本'],
      ['链路联通', '核心至汇聚万兆光口误码检查', 'CRC 错误计数为 0，光衰正常'],
      ['业务验证', 'VLAN 划分与 DHCP 地址池测试', '终端获取 IP 及网关通信正常'],
      ['安全加固', '禁用 Telnet 并启用 SSH 密钥/强口令', '管理员账号最小权限审计'],
    ],
    '安防监控点位验收': [
      ['点位安装', '枪机/球机支架稳固及防水胶处理', '户外接口做回水弯与密封'],
      ['画面质量', '日夜模式切换与焦距角度复核', '关键出入口无逆光死角'],
      ['存储录像', 'NVR 录像周期与回放抽检', '满足 30/90 天存储策略'],
      ['联网校验', '摄像头 IP 规划与 NTP 对时', 'OSD 时间与标准时间误差 < 2s'],
    ],
  };

  List<InspectionItem> inspectionForProject(String projectName) =>
      inspectionItems.where((c) => c.project == projectName).toList(growable: false);

  List<InspectionItem> get currentInspectionItems => inspectionForProject(activeProject);

  int applyInspectionTemplate(String templateName) {
    final rows = inspectionTemplates[templateName];
    if (rows == null || rows.isEmpty) return 0;
    final existingTitles = currentInspectionItems.map((e) => e.title).toSet();
    int added = 0;
    for (final row in rows) {
      if (existingTitles.contains(row[1])) continue;
      inspectionItems.add(
        InspectionItem(
          id: 'ins-${DateTime.now().millisecondsSinceEpoch}-${++_idCounter}',
          project: activeProject,
          phase: row[0],
          title: row[1],
          standard: row.length > 2 ? row[2] : '',
          status: 'pending',
          updatedAt: _nowStamp(),
        ),
      );
      added++;
    }
    if (added > 0) {
      notifyListeners();
      save();
    }
    return added;
  }

  InspectionItem addInspectionItem({
    required String phase,
    required String title,
    String standard = '',
    String status = 'pending',
    String remark = '',
  }) {
    final item = InspectionItem(
      id: 'ins-${DateTime.now().millisecondsSinceEpoch}-${++_idCounter}',
      project: activeProject,
      phase: phase.trim().isEmpty ? '现场核查' : phase.trim(),
      title: title.trim(),
      standard: standard.trim(),
      status: status,
      remark: remark.trim(),
      updatedAt: _nowStamp(),
    );
    inspectionItems.add(item);
    notifyListeners();
    save();
    return item;
  }

  void cycleInspectionStatus(String id) {
    final idx = inspectionItems.indexWhere((c) => c.id == id);
    if (idx < 0) return;
    final curr = inspectionItems[idx];
    switch (curr.status) {
      case 'pending':
        curr.status = 'pass';
        break;
      case 'pass':
        curr.status = 'fail';
        break;
      default:
        curr.status = 'pending';
        break;
    }
    curr.updatedAt = _nowStamp();
    notifyListeners();
    save();
  }

  bool updateInspectionItem(
    String id, {
    String? phase,
    String? title,
    String? standard,
    String? status,
    String? remark,
  }) {
    final idx = inspectionItems.indexWhere((c) => c.id == id);
    if (idx < 0) return false;
    final c = inspectionItems[idx];
    if (phase != null && phase.trim().isNotEmpty) c.phase = phase.trim();
    if (title != null && title.trim().isNotEmpty) c.title = title.trim();
    if (standard != null) c.standard = standard.trim();
    if (status != null) c.status = status;
    if (remark != null) c.remark = remark.trim();
    c.updatedAt = _nowStamp();
    notifyListeners();
    save();
    return true;
  }

  void deleteInspectionItem(String id) {
    inspectionItems.removeWhere((c) => c.id == id);
    notifyListeners();
    save();
  }

  // --- Defect Tickets ---
  List<DefectTicket> defectsForProject(String projectName) =>
      defects.where((d) => d.project == projectName).toList(growable: false);

  List<DefectTicket> get currentDefects => defectsForProject(activeProject);

  DefectTicket addDefect({
    required String title,
    String locationTag = '',
    String severity = 'medium',
    String status = 'open',
    String assignee = '',
    String description = '',
    String resolution = '',
    String? linkedPinId,
    List<String>? linkedPhotoIds,
  }) {
    final now = _nowStamp();
    final ticket = DefectTicket(
      id: 'def-${DateTime.now().millisecondsSinceEpoch}-${++_idCounter}',
      project: activeProject,
      title: title.trim(),
      locationTag: locationTag.trim(),
      severity: severity,
      status: status,
      assignee: assignee.trim(),
      description: description.trim(),
      resolution: resolution.trim(),
      linkedPinId: linkedPinId,
      linkedPhotoIds: linkedPhotoIds,
      createdAt: now,
      updatedAt: now,
    );
    defects.insert(0, ticket);
    notifyListeners();
    save();
    return ticket;
  }

  bool updateDefect(
    String id, {
    String? title,
    String? locationTag,
    String? severity,
    String? status,
    String? assignee,
    String? description,
    String? resolution,
    String? linkedPinId,
    List<String>? linkedPhotoIds,
  }) {
    final idx = defects.indexWhere((d) => d.id == id);
    if (idx < 0) return false;
    final d = defects[idx];
    if (title != null && title.trim().isNotEmpty) d.title = title.trim();
    if (locationTag != null) d.locationTag = locationTag.trim();
    if (severity != null) d.severity = severity;
    if (status != null) d.status = status;
    if (assignee != null) d.assignee = assignee.trim();
    if (description != null) d.description = description.trim();
    if (resolution != null) d.resolution = resolution.trim();
    if (linkedPinId != null) d.linkedPinId = linkedPinId;
    if (linkedPhotoIds != null) d.linkedPhotoIds = List<String>.from(linkedPhotoIds);
    d.updatedAt = _nowStamp();
    notifyListeners();
    save();
    return true;
  }

  void advanceDefectStatus(String id) {
    final idx = defects.indexWhere((d) => d.id == id);
    if (idx < 0) return;
    final d = defects[idx];
    switch (d.status) {
      case 'open':
        d.status = 'in_progress';
        break;
      case 'in_progress':
        d.status = 'verified';
        break;
      default:
        d.status = 'open';
        break;
    }
    d.updatedAt = _nowStamp();
    notifyListeners();
    save();
  }

  void deleteDefect(String id) {
    defects.removeWhere((d) => d.id == id);
    notifyListeners();
    save();
  }

  // --- Signatures ---
  SignatureRecord? signatureForProject(String projectName) => _projectSignatures[projectName];

  SignatureRecord? get currentSignature => signatureForProject(activeProject);

  void saveSignature({
    required String signerName,
    required String signerRole,
    required List<List<List<double>>> strokes,
  }) {
    _projectSignatures[activeProject] = SignatureRecord(
      project: activeProject,
      signerName: signerName.trim().isEmpty ? '现场代表' : signerName.trim(),
      signerRole: signerRole.trim().isEmpty ? '甲方代表' : signerRole.trim(),
      signedAt: _nowStamp(),
      strokes: strokes,
    );
    notifyListeners();
    save();
  }

  void clearSignature() {
    _projectSignatures.remove(activeProject);
    notifyListeners();
    save();
  }

  // --- Dashboard Health Summary ---
  ProjectHealthSummary projectHealthSummary([String? projectName]) {
    final proj = projectName ?? activeProject;
    final projPhotos = photosForProject(proj);
    final bp = _projectBlueprints[proj];
    final projPins = bp?.pins ?? const <BlueprintPin>[];
    final projRacks = rackUnits.where((r) => r.project == proj).toList();
    final projChecks = inspectionItems.where((c) => c.project == proj).toList();
    final projDefects = defects.where((d) => d.project == proj).toList();
    final projFiles = files.where((f) => f.project == proj || f.isGlobal).toList();
    final projTodos = notes.where((n) => n.isTodo && !n.done && (n.project.isEmpty || n.project == proj)).length;

    return ProjectHealthSummary(
      photoCount: projPhotos.length,
      pinCount: projPins.length,
      pinIssueCount: projPins.where((p) => p.status == 'issue' || p.category == 'defect').length,
      rackUnitsCount: projRacks.length,
      rackTotalU: projRacks.fold(0, (acc, r) => acc + r.heightU),
      rackTotalWatts: projRacks.fold(0.0, (acc, r) => acc + r.powerWatts),
      checklistTotal: projChecks.length,
      checklistPassed: projChecks.where((c) => c.status == 'pass').length,
      checklistFailed: projChecks.where((c) => c.status == 'fail').length,
      openDefects: projDefects.where((d) => d.status != 'verified').length,
      highDefects: projDefects.where((d) => d.status != 'verified' && d.severity == 'high').length,
      pendingTodos: projTodos,
      fileCount: projFiles.length,
      signed: _projectSignatures.containsKey(proj),
    );
  }

  /// Creates/switches to a rich showcase project illustrating all Future Vision capabilities.
  void loadFutureDemoScenario() {
    const demoName = '智慧园区三期 · 未来示范工程';
    if (!projects.contains(demoName)) {
      projects.add(demoName);
    }
    activeProject = demoName;

    // Reset previous demo records cleanly so repeated clicks stay deterministic
    photos.removeWhere((p) => p.project == demoName);
    notes.removeWhere((n) => n.project == demoName);
    files.removeWhere((f) => f.project == demoName && !f.isGlobal);
    rackUnits.removeWhere((r) => r.project == demoName);
    inspectionItems.removeWhere((c) => c.project == demoName);
    defects.removeWhere((d) => d.project == demoName);
    _projectBlueprints.remove(demoName);
    _projectSignatures.remove(demoName);
    _projectPhotoSeq[demoName] = 0;

    // 1. Tree tag template
    _projectTagData[demoName] = ProjectTagData(
      activeTemplateKey: 'campus_demo',
      tagTemplates: {
        'campus_demo': TagTemplate(
          name: '智慧园区弱电标准树',
          levels: [
            TagLevel(name: '楼栋'),
            TagLevel(name: '区域'),
            TagLevel(name: '设备'),
            TagLevel(name: '状态', shared: true, sharedOptions: ['施工前', '安装中', '已验收', '待整改']),
          ],
          tree: [
            TagNode(
              name: 'A栋数据中心',
              children: [
                TagNode(name: '核心机房', children: [TagNode(name: 'A01总柜'), TagNode(name: 'UPS配电柜')]),
                TagNode(name: '弱电井', children: [TagNode(name: '光纤ODF')]),
              ],
            ),
            TagNode(
              name: 'B栋研发楼',
              children: [
                TagNode(name: '3F开放办公区', children: [TagNode(name: '吸顶AP-01'), TagNode(name: 'POE交换机')]),
                TagNode(name: '西门厅', children: [TagNode(name: '门禁读卡'), TagNode(name: '广角半球')]),
              ],
            ),
          ],
        ),
      },
      selectedTags: ['A栋数据中心', '核心机房', 'A01总柜', '已验收'],
    );

    // 2. Sample photo archive records
    final samplePhotos = <List<String>>[
      ['A栋数据中心', '核心机房', 'A01总柜', '已验收'],
      ['A栋数据中心', '核心机房', 'UPS配电柜', '已验收'],
      ['A栋数据中心', '弱电井', '光纤ODF', '安装中'],
      ['B栋研发楼', '3F开放办公区', '吸顶AP-01', '已验收'],
      ['B栋研发楼', '3F开放办公区', 'POE交换机', '待整改'],
      ['B栋研发楼', '西门厅', '门禁读卡', '已验收'],
    ];
    final createdPhotoIds = <String>[];
    for (final t in samplePhotos) {
      final p = addPhoto(tagsOverride: t);
      createdPhotoIds.add(p.id);
    }

    // 3. Blueprint floor plan + 6 connected pins
    final bp = blueprintForProject(demoName);
    bp.templateType = 'server_room';
    bp.title = 'A栋核心机房 · 弱电点位拓扑图';
    final coreSw = addBlueprintPin(
      x: 0.48,
      y: 0.44,
      label: 'CORE-SW-01 核心交换机',
      category: 'switch',
      status: 'verified',
      ip: '10.10.0.1',
      note: '双机堆叠主备已就绪',
      linkedPhotoIds: [createdPhotoIds[0]],
    );
    addBlueprintPin(
      x: 0.24,
      y: 0.28,
      label: 'CAM-01 机房入口半球',
      category: 'camera',
      status: 'verified',
      ip: '10.10.20.11',
      uplinkPinId: coreSw.id,
      note: '视角覆盖主门与门禁',
      linkedPhotoIds: [createdPhotoIds[5]],
    );
    addBlueprintPin(
      x: 0.74,
      y: 0.26,
      label: 'AP-01 值班区吸顶',
      category: 'ap',
      status: 'installed',
      ip: '10.10.30.21',
      uplinkPinId: coreSw.id,
      note: 'Wi-Fi 6 实测 780Mbps',
      linkedPhotoIds: [createdPhotoIds[3]],
    );
    addBlueprintPin(
      x: 0.22,
      y: 0.74,
      label: 'ODF-A 光纤总配线',
      category: 'fiber',
      status: 'verified',
      uplinkPinId: coreSw.id,
      note: '24芯单模熔接完成，损耗 0.18dB',
      linkedPhotoIds: [createdPhotoIds[2]],
    );
    addBlueprintPin(
      x: 0.76,
      y: 0.72,
      label: 'ACS-02 精密空调侧门禁',
      category: 'access',
      status: 'installed',
      ip: '10.10.40.12',
      uplinkPinId: coreSw.id,
      note: '刷卡+人脸联调通过',
    );
    final issuePin = addBlueprintPin(
      x: 0.56,
      y: 0.76,
      label: 'POE-03 桥架松动点',
      category: 'defect',
      status: 'issue',
      ip: '10.10.10.13',
      uplinkPinId: coreSw.id,
      note: '线缆下垂且标签脱落，需复扎',
      linkedPhotoIds: [createdPhotoIds[4]],
    );

    // 4. 42U Rack elevation units
    addRackUnit(
      startU: 41,
      heightU: 1,
      name: 'ODF-24 光纤配线架',
      category: 'odf',
      vlan: 'Trunk',
      powerWatts: 0,
      portsUsed: 18,
      portsTotal: 24,
      status: 'ok',
    );
    addRackUnit(
      startU: 39,
      heightU: 2,
      name: 'CE6881 核心汇聚交换机',
      category: 'switch',
      ip: '10.10.0.1',
      vlan: 'MGMT/10-40',
      powerWatts: 180,
      portsUsed: 32,
      portsTotal: 48,
      status: 'ok',
    );
    addRackUnit(
      startU: 37,
      heightU: 1,
      name: 'USG6555E 出口防火墙',
      category: 'firewall',
      ip: '10.10.0.254',
      vlan: 'WAN/DMZ',
      powerWatts: 95,
      portsUsed: 8,
      portsTotal: 12,
      status: 'ok',
    );
    addRackUnit(
      startU: 35,
      heightU: 1,
      name: '24口理线器',
      category: 'cable_mgmt',
      powerWatts: 0,
      portsUsed: 0,
      portsTotal: 0,
      status: 'ok',
    );
    addRackUnit(
      startU: 32,
      heightU: 2,
      name: 'NVR-64CH 存储录像机',
      category: 'nvr',
      ip: '10.10.20.5',
      vlan: 'VLAN 20',
      powerWatts: 160,
      portsUsed: 2,
      portsTotal: 4,
      status: 'warn',
      note: '7号盘位待插扩容硬盘',
    );
    addRackUnit(
      startU: 28,
      heightU: 2,
      name: 'PoE 接入交换机 S5735',
      category: 'switch',
      ip: '10.10.10.13',
      vlan: 'VLAN 10/30',
      powerWatts: 310,
      portsUsed: 21,
      portsTotal: 24,
      status: 'ok',
    );
    addRackUnit(
      startU: 1,
      heightU: 4,
      name: 'UPS 10kVA 在线式电源',
      category: 'ups',
      ip: '10.10.0.200',
      vlan: 'MGMT',
      powerWatts: 220,
      portsUsed: 2,
      portsTotal: 2,
      status: 'ok',
      note: '电池组满电，续航约 45 分钟',
    );

    // 5. Inspection checklist items
    final demoChecks = [
      ['机房环境', '机柜垂直度与接地电阻复核', '实测 0.6Ω (< 1Ω)', 'pass'],
      ['机房环境', 'UPS 断电双路切换演练', '切换延迟 0ms', 'pass'],
      ['网络割接', '核心万兆光口误码与光衰', 'Rx -3.2dBm, CRC=0', 'pass'],
      ['网络割接', 'VLAN 10/20/30/40 路由互通', 'ACL 隔离已验证', 'pass'],
      ['网络割接', '禁用 Telnet 开启 SSHv2', '弱口令已全部替换', 'pass'],
      ['布线工艺', 'A01 机柜跳线标签核对', '两端编码 100% 一致', 'pass'],
      ['布线工艺', 'B栋弱电井桥架跨接接地', '缺 1 处铜编织带跨接', 'fail'],
      ['安防监控', '球机/枪机 OSD 时间校时', 'NTP 同步误差 < 1s', 'pass'],
      ['安防监控', 'NVR 90天存储容量复核', '需补齐 7 号盘位 8TB', 'fail'],
      ['交付资料', '图纸/配置/报告汇总签收', '待复验完成后归档', 'pending'],
    ];
    for (final row in demoChecks) {
      inspectionItems.add(
        InspectionItem(
          id: 'ins-${DateTime.now().millisecondsSinceEpoch}-${++_idCounter}',
          project: demoName,
          phase: row[0],
          title: row[1],
          standard: row[2],
          status: row[3],
          updatedAt: _nowStamp(),
        ),
      );
    }

    // 6. Defects
    addDefect(
      title: 'B栋3F桥架线缆下垂与标签脱落',
      locationTag: 'B栋研发楼 / 3F开放办公区 / POE交换机',
      severity: 'high',
      status: 'open',
      assignee: '李工（布线组）',
      description: '3F 吊顶检修口上方 6 根六类跳线缺少扎带固定，且端口编号牌脱落。',
      linkedPinId: issuePin.id,
      linkedPhotoIds: [createdPhotoIds[4]],
    );
    addDefect(
      title: 'NVR 7号盘位扩容硬盘尚未上架',
      locationTag: 'A栋数据中心 / 核心机房',
      severity: 'medium',
      status: 'in_progress',
      assignee: '王工（存储组）',
      description: '8TB 监控级硬盘预计明日到货，装盘后重建 RAID5 校验。',
    );
    addDefect(
      title: '弱电井桥架跨接接地线待补齐',
      locationTag: 'A栋数据中心 / 弱电井',
      severity: 'high',
      status: 'open',
      assignee: '赵工（电气组）',
      description: '镀锌桥架连接处缺黄绿双色跨接铜线。',
    );
    addDefect(
      title: '西门厅门禁备用电源提示音偏大',
      locationTag: 'B栋研发楼 / 西门厅',
      severity: 'low',
      status: 'verified',
      assignee: '陈工（安防组）',
      description: '测试断电报警声响过大，已调低蜂鸣器阈值并复验正常。',
      resolution: '已调整至 55dB 并复测 3 次通过',
    );

    // 7. Field Notes
    addNote(
      title: '核心设备管理地址与 VLAN 速查',
      body: 'CORE-SW: 10.10.0.1/24 VLAN 10\nFW: 10.10.0.254/24\nNVR: 10.10.20.5/24 VLAN 20\n账号: ops_admin / Field#2026',
      project: demoName,
    );
    addNote(
      title: '明日割接回滚窗口确认',
      body: '22:00 前完成核心配置快照导出，若 B栋连通异常立即回退至 v1.1 版本。',
      isTodo: true,
      project: demoName,
    );
    addNote(
      title: '补齐 8TB 监控硬盘并拍铭牌照',
      body: '上架后在 NVR 管理界面确认 RAID5 状态正常。',
      isTodo: true,
      project: demoName,
    );
    addNote(
      title: '复核桥架接地跨接线并拍照闭环',
      body: '整改完成后同步更新图纸点位状态为已验收。',
      isTodo: true,
      project: demoName,
    );

    // 8. Versioned Managed Files
    final cfgFile = addManagedFile(
      name: 'CORE-SW-01_运行配置.cfg',
      project: demoName,
      version: 'v1.0',
      size: '48 KB',
      note: '初始割接基线配置',
    );
    commitNewVersion(cfgFile.id, ver: 'v1.1', size: '52 KB', note: '补充 VLAN 30 无线隔离 ACL');
    addManagedFile(
      name: '智慧园区三期_点位竣工图.pdf',
      project: demoName,
      version: 'v2.0',
      size: '3.8 MB',
      note: '包含 A/B 栋最新调整点位',
    );
    addManagedFile(
      name: '华为交换机SSH加固脚本.txt',
      project: demoName,
      isGlobal: false,
      version: 'v1.0',
      size: '6.2 KB',
      note: '标准安全模板',
    );

    // 9. Sample Vector Signature
    saveSignature(
      signerName: '张总监',
      signerRole: '甲方代表',
      strokes: [
        [
          [0.14, 0.56], [0.22, 0.34], [0.26, 0.62], [0.34, 0.42], [0.42, 0.58],
        ],
        [
          [0.48, 0.44], [0.58, 0.32], [0.60, 0.60], [0.70, 0.45], [0.82, 0.52],
        ],
      ],
    );
  }

  /// Packages active project metrics, blueprint pins, rack units, checklist, and defects for Windows Hub sync.
  Map<String, dynamic> buildProjectSnapshotPayload({String? reportMarkdown}) {
    final summary = projectHealthSummary(activeProject);
    final bp = currentBlueprint;
    final tagDist = <String, int>{};
    for (final p in currentProjectPhotos) {
      final topTag = p.nonEmptyTags.isNotEmpty ? p.nonEmptyTags.first : '未分类';
      tagDist[topTag] = (tagDist[topTag] ?? 0) + 1;
    }

    return {
      'project': activeProject,
      'deviceName': deviceName,
      'appVersion': appVersion,
      'syncedAt': _nowStamp(),
      'summary': {
        'readinessScore': (summary.readinessScore * 100).round(),
        'photoCount': summary.photoCount,
        'pinCount': summary.pinCount,
        'pinIssueCount': summary.pinIssueCount,
        'rackUnitsCount': summary.rackUnitsCount,
        'rackTotalU': summary.rackTotalU,
        'rackTotalWatts': summary.rackTotalWatts,
        'checklistTotal': summary.checklistTotal,
        'checklistPassed': summary.checklistPassed,
        'checklistFailed': summary.checklistFailed,
        'openDefects': summary.openDefects,
        'highDefects': summary.highDefects,
        'pendingTodos': summary.pendingTodos,
        'fileCount': summary.fileCount,
        'signed': summary.signed,
      },
      'tagDistribution': tagDist,
      'blueprint': {
        'title': bp.title,
        'templateType': bp.templateType,
        'pins': bp.pins.map((p) => p.toJson()).toList(),
      },
      'rackUnits': currentRackUnits.map((r) => r.toJson()).toList(),
      'inspectionItems': currentInspectionItems.map((c) => c.toJson()).toList(),
      'defects': currentDefects.map((d) => d.toJson()).toList(),
      if (currentSignature != null)
        'signature': {
          'signerName': currentSignature!.signerName,
          'signerRole': currentSignature!.signerRole,
          'signedAt': currentSignature!.signedAt,
        },
      if (reportMarkdown != null && reportMarkdown.isNotEmpty) 'reportMarkdown': reportMarkdown,
    };
  }
}

