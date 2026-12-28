import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import '../models/models.dart';
import '../services/state_persistence_service.dart';

class AppState extends ChangeNotifier {
  AppState({StatePersistenceService? persistence})
      : _persistence = persistence ?? StatePersistenceService(),
        deviceId = _generateDeviceId();

  static const String appVersion = '0.1.4a';
  static const int maxSavedLanItemIds = 1000;
  static const Duration _saveDebounceDuration = Duration(milliseconds: 150);

  final StatePersistenceService _persistence;
  Timer? _saveDebounceTimer;
  Future<void>? _activeSaveFuture;
  bool _pendingSave = false;
  bool _disposed = false;

  static String _generateDeviceId() {
    final rng = Random.secure();
    final bytes = List<int>.generate(6, (_) => rng.nextInt(256));
    return 'm-${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
  }

  bool isLoaded = false;
  String? lastPersistenceError;

  String activeProject = '默认项目';
  List<String> projects = ['默认项目'];
  List<String> toolOrder = ['photo', 'notes', 'lan', 'files'];

  // User-configurable settings
  String deviceId;
  String deviceName = '小华手机端';
  int lanDefaultPort = 8765;
  int photoJpegQuality = 85;
  bool watermarkShowTime = true;
  String watermarkCustomText = '';

  // Tool 1: Photo Archiving & True Tree N-Level Tag Templates (isolated per project)
  int _idCounter = 0;
  final Map<String, ProjectTagData> _projectTagData = {
    '默认项目': ProjectTagData.initial(),
  };
  final Map<String, int> _projectPhotoSeq = {};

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

  /// Returns names of removed projects that still have photos, notes, files, or tag templates preserved.
  List<String> get archivedProjectNames {
    final activeSet = projects.toSet();
    final archived = <String>{};
    for (final p in photos) {
      if (p.project.isNotEmpty && !activeSet.contains(p.project)) archived.add(p.project);
    }
    for (final n in notes) {
      if (n.project.isNotEmpty && !activeSet.contains(n.project)) archived.add(n.project);
    }
    for (final f in files) {
      if (f.project.isNotEmpty && !f.isGlobal && !activeSet.contains(f.project)) archived.add(f.project);
    }
    for (final k in _projectTagData.keys) {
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

  void _recordSavedLanItemId(String id) {
    savedLanItemIds.remove(id);
    savedLanItemIds.add(id);
    while (savedLanItemIds.length > maxSavedLanItemIds) {
      savedLanItemIds.remove(savedLanItemIds.first);
    }
  }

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
        'deviceId': deviceId,
        'deviceName': deviceName,
        'lanDefaultPort': lanDefaultPort,
        'photoJpegQuality': photoJpegQuality,
        'watermarkShowTime': watermarkShowTime,
        'watermarkCustomText': watermarkCustomText,
        'projectTagData': _projectTagData.map((k, v) => MapEntry(k, v.toJson())),
        'projectPhotoSeq': _projectPhotoSeq,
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
      final list = (data['toolOrder'] as List).map((e) => e.toString()).toList();
      if (list.length == 4) toolOrder = list;
    }

    if (data['deviceId'] is String && (data['deviceId'] as String).trim().isNotEmpty) {
      deviceId = (data['deviceId'] as String).trim();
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
    while (savedLanItemIds.length > maxSavedLanItemIds) {
      savedLanItemIds.remove(savedLanItemIds.first);
    }
  }

  Future<void> load() async {
    try {
      final raw = await _persistence.readRawState();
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
      if (!_disposed) notifyListeners();
    }
  }

  void _scheduleSave() {
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = Timer(_saveDebounceDuration, () {
      _saveDebounceTimer = null;
      unawaited(save());
    });
  }

  /// Flushes any debounced save immediately (e.g. when the app goes to background).
  Future<void> flushPendingSave() async {
    if (_saveDebounceTimer != null) {
      _saveDebounceTimer?.cancel();
      _saveDebounceTimer = null;
      await save();
      return;
    }
    if (_activeSaveFuture != null) {
      await _activeSaveFuture;
    }
  }

  /// Serialized immediate persistence write. Concurrent calls coalesce cleanly
  /// so an older snapshot can never overwrite newer state.
  Future<void> save() {
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = null;
    _pendingSave = true;
    _activeSaveFuture ??= _drainSaveQueue();
    return _activeSaveFuture!;
  }

  Future<void> _drainSaveQueue() async {
    try {
      while (_pendingSave) {
        _pendingSave = false;
        try {
          final payload = jsonEncode(_toPayloadMap());
          await _persistence.writeRawState(payload);
          if (lastPersistenceError != null) {
            lastPersistenceError = null;
            if (!_disposed) notifyListeners();
          }
        } catch (e) {
          lastPersistenceError = '保存本地数据失败：$e';
          debugPrint('AppState.save error: $e');
          if (!_disposed) notifyListeners();
        }
      }
    } finally {
      _activeSaveFuture = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _saveDebounceTimer?.cancel();
    super.dispose();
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
    unawaited(save());
  }

  // --- Settings Actions ---
  void updateSettings({
    String? deviceName,
    int? lanDefaultPort,
    int? photoJpegQuality,
    bool? watermarkShowTime,
    String? watermarkCustomText,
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
    notifyListeners();
    _scheduleSave();
  }

  // --- Project Actions ---
  void switchProject(String name) {
    if (!projects.contains(name)) return;
    activeProject = name;
    _tagDataFor(name);
    _syncSelectedTagsWithCurrentTemplate();
    notifyListeners();
    _scheduleSave();
  }

  void addProject(String name) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    if (!projects.contains(clean)) projects.add(clean);
    activeProject = clean;
    _tagDataFor(clean);
    _syncSelectedTagsWithCurrentTemplate();
    notifyListeners();
    _scheduleSave();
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
    _scheduleSave();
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
    _scheduleSave();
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
    _scheduleSave();
  }

  /// Permanently removes archived photos (and originals), notes, files, and tag templates for a removed project.
  void purgeArchivedProjectData(String name, {bool notify = true}) {
    final toRemovePhotos = photos.where((p) => p.project == name).toList();
    for (final p in toRemovePhotos) {
      _deleteLocalFileIfExists(p.localPath);
      _deleteLocalFileIfExists(p.originalPath);
    }
    photos.removeWhere((p) => p.project == name);

    notes.removeWhere((n) => n.project == name);

    final toRemoveFiles = files.where((f) => f.project == name && !f.isGlobal).toList();
    for (final f in toRemoveFiles) {
      for (final v in f.versions) {
        _deleteLocalFileIfExists(v.localPath);
      }
    }
    files.removeWhere((f) => f.project == name && !f.isGlobal);

    _projectTagData.remove(name);
    _projectPhotoSeq.remove(name);

    if (notify) {
      notifyListeners();
      _scheduleSave();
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
    _scheduleSave();
  }

  // --- Camera Display Settings ---
  void setCameraAspectRatio(String ratio) {
    if (!const ['full', '4:3', '16:9', '1:1'].contains(ratio)) return;
    cameraAspectRatio = ratio;
    notifyListeners();
    _scheduleSave();
  }

  void toggleGrid() {
    gridEnabled = !gridEnabled;
    notifyListeners();
    _scheduleSave();
  }

  void toggleWatermark() {
    watermarkEnabled = !watermarkEnabled;
    notifyListeners();
    _scheduleSave();
  }

  // --- True Tree Tag & Template Actions ---
  void selectTag(int level, String value) {
    final tpl = currentTags;
    if (tpl == null || level < 0 || level >= tpl.levelCount) return;
    _syncSelectedTagsWithCurrentTemplate();

    final deselected = selectedTags[level] == value;
    selectedTags[level] = deselected ? '' : value;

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
    _scheduleSave();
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
    _scheduleSave();
  }

  bool _insertTagValueNoNotify(int level, String value) {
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

    for (int i = level + 1; i < tpl.levelCount; i++) {
      if (!tpl.levelItems[i].shared) {
        final valid = tpl.getOptionsForLevel(i, selectedTags);
        selectedTags[i] = valid.isNotEmpty ? valid.first : '';
      }
    }
    return true;
  }

  bool addTagValue(int level, String value) {
    if (!_insertTagValueNoNotify(level, value)) return false;
    notifyListeners();
    _scheduleSave();
    return true;
  }

  /// Batch-adds multiple tag values at [level], triggering a single notification and save.
  int addTagValuesBatch(int level, List<String> rawValues) {
    final cleanList = rawValues.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (cleanList.isEmpty) return 0;
    int added = 0;
    for (final v in cleanList) {
      if (_insertTagValueNoNotify(level, v)) added++;
    }
    if (added > 0) {
      notifyListeners();
      _scheduleSave();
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
    _scheduleSave();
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
    _scheduleSave();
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
    _scheduleSave();
    return true;
  }

  bool renameTemplateLevel(int levelIndex, String newName) {
    final tpl = currentTags;
    final clean = newName.trim();
    if (tpl == null || clean.isEmpty || levelIndex < 0 || levelIndex >= tpl.levelCount) return false;
    tpl.levelItems[levelIndex].name = clean;
    notifyListeners();
    _scheduleSave();
    return true;
  }

  void toggleTemplateLevelShared(int levelIndex, bool makeShared) {
    final tpl = currentTags;
    if (tpl == null || levelIndex <= 0 || levelIndex >= tpl.levelCount) return;
    final item = tpl.levelItems[levelIndex];
    if (item.shared == makeShared) return;

    final depth = tpl.treeDepthOf(levelIndex);
    if (makeShared) {
      final existingNames = tpl.collectNamesAtTreeDepth(depth);
      for (final n in existingNames) {
        if (!item.sharedOptions.contains(n)) item.sharedOptions.add(n);
      }
      tpl.collapseTreeDepth(depth);
      item.shared = true;
    } else {
      final opts = List<String>.from(item.sharedOptions);
      item.shared = false;
      item.sharedOptions = [];
      if (opts.isNotEmpty && depth > 0) {
        final parentPath = tpl.resolveAncestorPath(levelIndex, selectedTags);
        List<TagNode>? targetList = parentPath != null ? tpl.findChildrenListForPath(parentPath) : null;
        if (targetList == null && tpl.tree.isNotEmpty) {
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
    _scheduleSave();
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
    _scheduleSave();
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
    _scheduleSave();
  }

  bool renameTagTemplate(String key, String newName) {
    final clean = newName.trim();
    final tpl = tagTemplates[key];
    if (tpl == null || clean.isEmpty || clean == tpl.name) return false;
    tpl.name = clean;
    notifyListeners();
    _scheduleSave();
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
    _scheduleSave();
  }

  void switchTagTemplate(String key) {
    if (!tagTemplates.containsKey(key)) return;
    activeTemplateKey = key;
    selectedTags = [];
    _syncSelectedTagsWithCurrentTemplate(autoPickFirst: true);
    notifyListeners();
    _scheduleSave();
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
    _scheduleSave();
    return tpl.name;
  }

  PhotoItem addPhoto({String? localPath, String? originalPath, List<String>? tagsOverride}) {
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
      originalPath: originalPath,
      seqNo: seqNo,
    );
    photos.insert(0, item);
    notifyListeners();
    _scheduleSave();
    return item;
  }

  bool updatePhotoPaths(String photoId, {String? localPath, String? originalPath, bool clearOriginalPath = false}) {
    final idx = photos.indexWhere((p) => p.id == photoId);
    if (idx < 0) return false;
    photos[idx] = photos[idx].copyWith(
      localPath: localPath,
      originalPath: originalPath,
      clearOriginalPath: clearOriginalPath,
    );
    notifyListeners();
    _scheduleSave();
    return true;
  }

  void clearPhotoOriginalRefs() {
    bool changed = false;
    for (int i = 0; i < photos.length; i++) {
      if (photos[i].originalPath != null) {
        photos[i] = photos[i].copyWith(clearOriginalPath: true);
        changed = true;
      }
    }
    if (changed) {
      notifyListeners();
      _scheduleSave();
    }
  }

  bool updatePhotoTags(String photoId, List<String> newTags) {
    final idx = photos.indexWhere((p) => p.id == photoId);
    if (idx < 0) return false;
    photos[idx] = photos[idx].copyWith(tags: newTags);
    notifyListeners();
    _scheduleSave();
    return true;
  }

  void deletePhoto(String id) {
    final idx = photos.indexWhere((p) => p.id == id);
    if (idx < 0) return;
    final removed = photos.removeAt(idx);
    _deleteLocalFileIfExists(removed.localPath);
    _deleteLocalFileIfExists(removed.originalPath);
    notifyListeners();
    _scheduleSave();
  }

  void deletePhotos(Iterable<String> ids) {
    final idSet = ids.toSet();
    if (idSet.isEmpty) return;
    final removed = photos.where((p) => idSet.contains(p.id)).toList();
    if (removed.isEmpty) return;
    photos.removeWhere((p) => idSet.contains(p.id));
    for (final p in removed) {
      _deleteLocalFileIfExists(p.localPath);
      _deleteLocalFileIfExists(p.originalPath);
    }
    notifyListeners();
    _scheduleSave();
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
    _scheduleSave();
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
    _scheduleSave();
    return true;
  }

  void toggleNoteDone(String id) {
    final idx = notes.indexWhere((e) => e.id == id);
    if (idx < 0) return;
    notes[idx].done = !notes[idx].done;
    notifyListeners();
    _scheduleSave();
  }

  void toggleNotePin(String id) {
    final idx = notes.indexWhere((e) => e.id == id);
    if (idx < 0) return;
    notes[idx].pinned = !notes[idx].pinned;
    notifyListeners();
    _scheduleSave();
  }

  NoteItem? deleteNote(String id) {
    final idx = notes.indexWhere((e) => e.id == id);
    if (idx < 0) return null;
    final removed = notes.removeAt(idx);
    notifyListeners();
    _scheduleSave();
    return removed;
  }

  void restoreNote(NoteItem note, {int index = 0}) {
    if (notes.any((e) => e.id == note.id)) return;
    final safeIdx = index.clamp(0, notes.length);
    notes.insert(safeIdx, note);
    notifyListeners();
    _scheduleSave();
  }

  // --- LAN Device Actions ---
  void addLanDevice(LanDevice device, {bool select = true}) {
    final existingIdx = lanDevices.indexWhere((d) => d.ip == device.ip && d.port == device.port);
    if (existingIdx >= 0) {
      final preservedPin = device.pin.isNotEmpty ? device.pin : lanDevices[existingIdx].pin;
      lanDevices[existingIdx] = device.copyWith(pin: preservedPin);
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
    _scheduleSave();
  }

  void updateLanDevicePin(int index, String pin) {
    if (index < 0 || index >= lanDevices.length) return;
    lanDevices[index] = lanDevices[index].copyWith(pin: pin.trim());
    notifyListeners();
    _scheduleSave();
  }

  void selectLanDevice(int index) {
    if (index < 0 || index >= lanDevices.length) return;
    activeLanDeviceIndex = index;
    notifyListeners();
    _scheduleSave();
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
    _scheduleSave();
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
    _scheduleSave();
    return item;
  }

  ManagedFile? findManagedFileByName(String fileName, {String? project, bool? isGlobal}) {
    for (final f in files) {
      if (f.name != fileName) continue;
      if (isGlobal == true) {
        if (f.isGlobal) return f;
        continue;
      }
      if (isGlobal == false && f.isGlobal) {
        continue;
      }
      if (project == null || f.project == project) return f;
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
    _scheduleSave();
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
    _scheduleSave();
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
        _scheduleSave();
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
    _scheduleSave();
  }

  void toggleFileGlobal(String fileId) {
    final idx = files.indexWhere((e) => e.id == fileId);
    if (idx < 0) return;
    files[idx].isGlobal = !files[idx].isGlobal;
    notifyListeners();
    _scheduleSave();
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
    _scheduleSave();
  }

  void deleteManagedFile(String fileId) {
    final idx = files.indexWhere((e) => e.id == fileId);
    if (idx < 0) return;
    final f = files.removeAt(idx);
    for (final v in f.versions) {
      _deleteManagedLocalFile(v.localPath);
    }
    notifyListeners();
    _scheduleSave();
  }

  void _deleteManagedLocalFile(String? path) {
    if (path == null || path.isEmpty) return;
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
    _recordSavedLanItemId(item.id);
    notifyListeners();
    _scheduleSave();
  }
}
