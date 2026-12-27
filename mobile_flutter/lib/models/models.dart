import 'dart:convert';

class TagNode {
  String name;
  List<TagNode> children;

  TagNode({required this.name, List<TagNode>? children}) : children = children ?? [];

  TagNode deepCopy() => TagNode(
        name: name,
        children: children.map((c) => c.deepCopy()).toList(),
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        if (children.isNotEmpty) 'children': children.map((c) => c.toJson()).toList(),
      };

  factory TagNode.fromJson(Map<String, dynamic> json) {
    final n = json['name']?.toString().trim() ?? '';
    final rawChildren = json['children'];
    final parsedChildren = <TagNode>[];
    if (rawChildren is List) {
      for (final item in rawChildren) {
        if (item is Map) {
          final child = TagNode.fromJson(Map<String, dynamic>.from(item));
          if (child.name.isNotEmpty) parsedChildren.add(child);
        } else if (item is String && item.trim().isNotEmpty) {
          parsedChildren.add(TagNode(name: item.trim()));
        }
      }
    }
    return TagNode(name: n, children: parsedChildren);
  }
}

class TagLevel {
  String name;
  /// When false (default), tags at this level belong strictly to the ancestor tree path.
  /// When true, this level shares one common option list across all branches (e.g., global "状态").
  bool shared;
  List<String> sharedOptions;

  TagLevel({
    required this.name,
    this.shared = false,
    List<String>? sharedOptions,
  }) : sharedOptions = sharedOptions ?? [];

  TagLevel deepCopy() => TagLevel(
        name: name,
        shared: shared,
        sharedOptions: List<String>.from(sharedOptions),
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'shared': shared,
        if (shared || sharedOptions.isNotEmpty) 'sharedOptions': sharedOptions,
      };

  factory TagLevel.fromJson(Map<String, dynamic> json, {String fallbackName = '标签'}) {
    final name = (json['name']?.toString().trim().isNotEmpty ?? false)
        ? json['name'].toString().trim()
        : fallbackName;
    final shared = json['shared'] == true;
    final opts = (json['sharedOptions'] as List?)
            ?.map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList() ??
        [];
    return TagLevel(name: name, shared: shared, sharedOptions: opts);
  }
}

class TagTemplate {
  String name;
  List<TagLevel> levelItems;
  List<TagNode> tree;

  TagTemplate({
    required this.name,
    required List<TagLevel> levels,
    List<TagNode>? tree,
  })  : levelItems = levels.isNotEmpty ? levels : [TagLevel(name: '区域')],
        tree = tree ?? [] {
    if (levelItems.isNotEmpty) {
      levelItems.first.shared = false;
    }
  }

  int get levelCount => levelItems.length;

  List<String> get levelNames => levelItems.map((e) => e.name).toList();

  /// Returns the indices of tree-mode (non-shared) levels strictly preceding [levelIndex].
  List<int> ancestorTreeLevelIndices(int levelIndex) {
    final res = <int>[];
    for (int i = 0; i < levelIndex && i < levelItems.length; i++) {
      if (!levelItems[i].shared) res.add(i);
    }
    return res;
  }

  /// Returns the depth of [levelIndex] inside [tree] (count of preceding non-shared levels).
  int treeDepthOf(int levelIndex) => ancestorTreeLevelIndices(levelIndex).length;

  /// Returns the selected ancestor tag names leading to [levelIndex] in the tree.
  /// Returns null if any required ancestor level has no selection.
  List<String>? resolveAncestorPath(int levelIndex, List<String> selectedTags) {
    final path = <String>[];
    for (final idx in ancestorTreeLevelIndices(levelIndex)) {
      final val = idx < selectedTags.length ? selectedTags[idx].trim() : '';
      if (val.isEmpty) return null;
      path.add(val);
    }
    return path;
  }

  /// Returns the mutable child-node list in [tree] for the given [ancestorPath].
  /// Returns null if the ancestor path does not exist in [tree].
  List<TagNode>? findChildrenListForPath(List<String> ancestorPath) {
    List<TagNode> current = tree;
    for (final seg in ancestorPath) {
      TagNode? found;
      for (final node in current) {
        if (node.name == seg) {
          found = node;
          break;
        }
      }
      if (found == null) return null;
      current = found.children;
    }
    return current;
  }

  /// Returns the available tag names for [levelIndex] given [selectedTags].
  List<String> getOptionsForLevel(int levelIndex, List<String> selectedTags) {
    if (levelIndex < 0 || levelIndex >= levelItems.length) return const [];
    final level = levelItems[levelIndex];
    if (level.shared && levelIndex > 0) {
      return level.sharedOptions;
    }
    final ancestorPath = resolveAncestorPath(levelIndex, selectedTags);
    if (ancestorPath == null) return const [];
    final nodes = findChildrenListForPath(ancestorPath);
    if (nodes == null) return const [];
    return nodes.map((n) => n.name).toList();
  }

  /// Returns the missing ancestor level name if [levelIndex] requires selecting a parent first.
  String? missingParentLevelName(int levelIndex, List<String> selectedTags) {
    if (levelIndex <= 0 || levelIndex >= levelItems.length) return null;
    if (levelItems[levelIndex].shared) return null;
    for (final idx in ancestorTreeLevelIndices(levelIndex)) {
      final val = idx < selectedTags.length ? selectedTags[idx].trim() : '';
      if (val.isEmpty) return levelItems[idx].name;
    }
    return null;
  }

  /// Collects all unique node names currently located at [targetDepth] in [tree].
  List<String> collectNamesAtTreeDepth(int targetDepth) {
    final result = <String>[];
    void walk(List<TagNode> nodes, int depth) {
      for (final node in nodes) {
        if (depth == targetDepth) {
          if (!result.contains(node.name)) result.add(node.name);
        } else if (depth < targetDepth) {
          walk(node.children, depth + 1);
        }
      }
    }

    walk(tree, 0);
    return result;
  }

  static List<TagNode> _mergeNodeLists(List<TagNode> lists) {
    final merged = <TagNode>[];
    for (final node in lists) {
      TagNode? existing;
      for (final m in merged) {
        if (m.name == node.name) {
          existing = m;
          break;
        }
      }
      if (existing == null) {
        merged.add(node.deepCopy());
      } else {
        existing.children = _mergeNodeLists([...existing.children, ...node.children]);
      }
    }
    return merged;
  }

  /// Removes [targetDepth] from [tree], promoting grandchildren up one level cleanly.
  void collapseTreeDepth(int targetDepth) {
    if (targetDepth < 0) return;
    if (targetDepth == 0) {
      final promoted = <TagNode>[];
      for (final root in tree) {
        promoted.addAll(root.children);
      }
      tree = _mergeNodeLists(promoted);
      return;
    }

    void walk(List<TagNode> nodes, int depth) {
      for (final node in nodes) {
        if (depth == targetDepth - 1) {
          final promoted = <TagNode>[];
          for (final child in node.children) {
            promoted.addAll(child.children);
          }
          node.children = _mergeNodeLists(promoted);
        } else if (depth < targetDepth - 1) {
          walk(node.children, depth + 1);
        }
      }
    }

    walk(tree, 0);
  }

  /// Renames a tag value in-place while preserving its subtree (for tree-mode levels).
  bool renameTagValue(int levelIndex, List<String> selectedTags, String oldName, String newName) {
    final cleanNew = newName.trim();
    if (cleanNew.isEmpty || cleanNew == oldName || levelIndex < 0 || levelIndex >= levelItems.length) {
      return false;
    }
    final item = levelItems[levelIndex];
    if (item.shared && levelIndex > 0) {
      final idx = item.sharedOptions.indexOf(oldName);
      if (idx < 0 || item.sharedOptions.contains(cleanNew)) return false;
      item.sharedOptions[idx] = cleanNew;
      return true;
    }
    final ancestorPath = resolveAncestorPath(levelIndex, selectedTags);
    if (ancestorPath == null) return false;
    final siblings = findChildrenListForPath(ancestorPath);
    if (siblings == null) return false;
    if (siblings.any((n) => n.name == cleanNew)) return false;
    for (final node in siblings) {
      if (node.name == oldName) {
        node.name = cleanNew;
        return true;
      }
    }
    return false;
  }

  TagTemplate deepCopy() => TagTemplate(
        name: name,
        levels: levelItems.map((e) => e.deepCopy()).toList(),
        tree: tree.map((n) => n.deepCopy()).toList(),
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'levels': levelItems.map((e) => e.toJson()).toList(),
        'tree': tree.map((n) => n.toJson()).toList(),
      };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());

  factory TagTemplate.fromJson(Map<String, dynamic> json) {
    final hasAnyField = json.containsKey('name') ||
        json.containsKey('levels') ||
        json.containsKey('tree') ||
        json.containsKey('l1') ||
        json.containsKey('l2ByL1') ||
        json.containsKey('l3') ||
        json.containsKey('l4');
    if (!hasAnyField) {
      throw const FormatException('无效的标签模板 JSON');
    }

    final tplName = (json['name']?.toString().trim().isNotEmpty ?? false)
        ? json['name'].toString().trim()
        : '自定义模板';

    // 1. Native tree schema (`tree` + `levels` of {name, shared, sharedOptions})
    if (json['tree'] is List) {
      final rawLevels = json['levels'] is List ? json['levels'] as List : const [];
      final parsedLevels = <TagLevel>[];
      for (int i = 0; i < rawLevels.length; i++) {
        final item = rawLevels[i];
        if (item is Map) {
          parsedLevels.add(TagLevel.fromJson(Map<String, dynamic>.from(item), fallbackName: '${i + 1}级'));
        } else if (item is String && item.trim().isNotEmpty) {
          parsedLevels.add(TagLevel(name: item.trim()));
        }
      }
      if (parsedLevels.isEmpty) {
        parsedLevels.add(TagLevel(name: '区域'));
      }
      parsedLevels.first.shared = false;

      final parsedTree = <TagNode>[];
      for (final item in json['tree'] as List) {
        if (item is Map) {
          final node = TagNode.fromJson(Map<String, dynamic>.from(item));
          if (node.name.isNotEmpty) parsedTree.add(node);
        }
      }
      return TagTemplate(name: tplName, levels: parsedLevels, tree: parsedTree);
    }

    // 2. v1.0.3 flat/linked N-level schema (`levels` of {name, options, linkedToParent, optionsByParent})
    final rawLevels = json['levels'];
    if (rawLevels is List && rawLevels.isNotEmpty && rawLevels.first is Map) {
      final parsedLevels = <TagLevel>[];
      final rawMaps = rawLevels.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
      final roots = <TagNode>[];

      // Convert level 0 to tree roots
      final l0Map = rawMaps.first;
      parsedLevels.add(
        TagLevel(
          name: (l0Map['name']?.toString().trim().isNotEmpty ?? false) ? l0Map['name'].toString().trim() : '1级',
          shared: false,
        ),
      );
      final l0Opts = (l0Map['options'] as List?)?.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList() ?? [];
      for (final opt in l0Opts) {
        roots.add(TagNode(name: opt));
      }

      // Attach subsequent levels into the tree (defaulting to tree mode)
      List<TagNode> currentParents = roots;
      for (int i = 1; i < rawMaps.length; i++) {
        final m = rawMaps[i];
        final lvName = (m['name']?.toString().trim().isNotEmpty ?? false) ? m['name'].toString().trim() : '${i + 1}级';
        final linked = m['linkedToParent'] == true;
        final opts = (m['options'] as List?)?.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList() ?? [];
        final byParent = m['optionsByParent'] is Map ? Map<String, dynamic>.from(m['optionsByParent'] as Map) : <String, dynamic>{};

        parsedLevels.add(TagLevel(name: lvName, shared: false));

        final nextParents = <TagNode>[];
        if (linked && byParent.isNotEmpty) {
          for (final parent in currentParents) {
            final childNames = (byParent[parent.name] as List?)
                    ?.map((e) => e.toString().trim())
                    .where((e) => e.isNotEmpty)
                    .toList() ??
                [];
            for (final cn in childNames) {
              final child = TagNode(name: cn);
              parent.children.add(child);
              nextParents.add(child);
            }
          }
        } else if (opts.isNotEmpty && currentParents.isNotEmpty) {
          // Migrate unlinked options onto the first parent branch so tree separation starts cleanly
          final anchor = currentParents.first;
          for (final cn in opts) {
            final child = TagNode(name: cn);
            anchor.children.add(child);
            nextParents.add(child);
          }
        }
        currentParents = nextParents;
      }

      return TagTemplate(name: tplName, levels: parsedLevels, tree: roots);
    }

    // 3. Legacy v1.0.0 4-level JSON compatibility (`levels: [String...]`, `l1`, `l2ByL1`, `l3`, `l4`)
    final legacyNames = (rawLevels is List)
        ? rawLevels.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
        : <String>[];
    String nameAt(int i, String fallback) => i < legacyNames.length ? legacyNames[i] : fallback;

    final rawL1 = (json['l1'] as List?)?.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList() ?? [];
    final rawL3 = (json['l3'] as List?)?.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList() ?? [];
    final rawL4 = (json['l4'] as List?)?.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList() ?? [];
    final srcL2 = json['l2ByL1'] is Map ? Map<String, dynamic>.from(json['l2ByL1'] as Map) : <String, dynamic>{};

    final roots = <TagNode>[];
    for (final k in rawL1) {
      final arr = (srcL2[k] as List?)?.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList() ?? [];
      roots.add(
        TagNode(
          name: k,
          children: arr.map((c) => TagNode(name: c)).toList(),
        ),
      );
    }

    return TagTemplate(
      name: tplName,
      levels: [
        TagLevel(name: nameAt(0, '区域'), shared: false),
        TagLevel(name: nameAt(1, '点位'), shared: false),
        TagLevel(name: nameAt(2, '设备'), shared: rawL3.isNotEmpty, sharedOptions: rawL3),
        TagLevel(name: nameAt(3, '状态'), shared: rawL4.isNotEmpty, sharedOptions: rawL4),
      ],
      tree: roots,
    );
  }
}

class ProjectTagData {
  String? activeTemplateKey;
  Map<String, TagTemplate> tagTemplates;
  List<String> selectedTags;

  ProjectTagData({
    required this.activeTemplateKey,
    required this.tagTemplates,
    List<String>? selectedTags,
  }) : selectedTags = selectedTags ?? [];

  factory ProjectTagData.initial() => ProjectTagData(
        activeTemplateKey: 'default',
        tagTemplates: {
          'default': TagTemplate(
            name: '默认模板',
            levels: [
              TagLevel(name: '区域'),
              TagLevel(name: '子区域'),
              TagLevel(name: '设备'),
            ],
          ),
        },
        selectedTags: ['', '', ''],
      );

  TagTemplate? get currentTags => activeTemplateKey != null ? tagTemplates[activeTemplateKey] : null;

  ProjectTagData deepCopy({bool preserveSelection = true}) => ProjectTagData(
        activeTemplateKey: activeTemplateKey,
        tagTemplates: tagTemplates.map((k, v) => MapEntry(k, v.deepCopy())),
        selectedTags: preserveSelection ? List<String>.from(selectedTags) : <String>[],
      );

  void syncSelectedTags({bool autoPickFirst = false}) {
    final tpl = currentTags;
    if (tpl == null) {
      selectedTags = [];
      return;
    }

    final count = tpl.levelCount;
    final next = List<String>.generate(
      count,
      (i) => i < selectedTags.length ? selectedTags[i] : '',
    );

    for (int i = 0; i < count; i++) {
      final validOpts = tpl.getOptionsForLevel(i, next);
      if (next[i].isNotEmpty && !validOpts.contains(next[i])) {
        next[i] = '';
      }
      if (autoPickFirst && next[i].isEmpty && validOpts.isNotEmpty) {
        next[i] = validOpts.first;
      }
    }
    selectedTags = next;
  }

  Map<String, dynamic> toJson() => {
        'activeTemplateKey': activeTemplateKey,
        'tagTemplates': tagTemplates.map((k, v) => MapEntry(k, v.toJson())),
        'selectedTags': selectedTags,
      };

  factory ProjectTagData.fromJson(Map<String, dynamic> json) {
    final Map<String, TagTemplate> templates;
    if (json['tagTemplates'] is Map) {
      final rawMap = Map<String, dynamic>.from(json['tagTemplates'] as Map);
      final parsed = <String, TagTemplate>{};
      for (final entry in rawMap.entries) {
        if (entry.value is Map) {
          try {
            parsed[entry.key] = TagTemplate.fromJson(Map<String, dynamic>.from(entry.value as Map));
          } catch (_) {}
        }
      }
      templates = parsed;
    } else {
      templates = ProjectTagData.initial().tagTemplates;
    }

    String? activeKey;
    if (json.containsKey('activeTemplateKey')) {
      final key = json['activeTemplateKey']?.toString();
      activeKey = (key != null && templates.containsKey(key))
          ? key
          : (templates.isNotEmpty ? templates.keys.first : null);
    } else {
      activeKey = templates.isNotEmpty ? templates.keys.first : null;
    }

    final selected = json['selectedTags'] is List
        ? (json['selectedTags'] as List).map((e) => e.toString()).toList()
        : <String>[];

    final result = ProjectTagData(
      activeTemplateKey: activeKey,
      tagTemplates: templates,
      selectedTags: selected,
    );
    result.syncSelectedTags();
    return result;
  }
}

class PhotoItem {
  final String id;
  final String project;
  final List<String> tags;
  final String timestamp;
  final String dateCompact;
  final String? localPath;
  final String? originalPath;
  final int? seqNo;

  PhotoItem({
    required this.id,
    required this.project,
    required this.tags,
    required this.timestamp,
    required this.dateCompact,
    this.localPath,
    this.originalPath,
    this.seqNo,
  });

  List<String> get nonEmptyTags => tags.map((t) => t.trim()).where((t) => t.isNotEmpty).toList();

  static String sanitizePathSegment(String raw) {
    final cleaned = raw
        .trim()
        .replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_')
        .replaceAll(RegExp(r'^\.+|\.+$'), '')
        .trim();
    return cleaned.isEmpty ? '未分类' : cleaned;
  }

  List<String> get safeTags => nonEmptyTags.map(sanitizePathSegment).toList();

  String buildFilename(int index) {
    final numVal = seqNo ?? (index + 1);
    final seq = numVal.toString().padLeft(2, '0');
    final valid = safeTags;
    final prefix = valid.isEmpty ? '未分类' : valid.join('_');
    return '${prefix}_${dateCompact}_$seq.jpg';
  }

  String buildNestedPath(int index) {
    final valid = safeTags;
    final folder = valid.isEmpty ? '未分类' : valid.join('/');
    return '$folder/${buildFilename(index)}';
  }

  bool matchesQuery(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (tags.any((t) => t.toLowerCase().contains(q))) return true;
    if (dateCompact.contains(q) || timestamp.contains(q)) return true;
    return false;
  }

  PhotoItem copyWith({
    String? project,
    List<String>? tags,
    String? localPath,
    String? originalPath,
    bool clearOriginalPath = false,
    int? seqNo,
  }) =>
      PhotoItem(
        id: id,
        project: project ?? this.project,
        tags: tags != null ? List<String>.from(tags) : List<String>.from(this.tags),
        timestamp: timestamp,
        dateCompact: dateCompact,
        localPath: localPath ?? this.localPath,
        originalPath: clearOriginalPath ? null : (originalPath ?? this.originalPath),
        seqNo: seqNo ?? this.seqNo,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'project': project,
        'tags': tags,
        'timestamp': timestamp,
        'dateCompact': dateCompact,
        'localPath': localPath,
        if (originalPath != null) 'originalPath': originalPath,
        if (seqNo != null) 'seqNo': seqNo,
      };

  factory PhotoItem.fromJson(Map<String, dynamic> j) => PhotoItem(
        id: j['id'].toString(),
        project: j['project']?.toString() ?? '',
        tags: (j['tags'] as List).map((e) => e.toString()).toList(),
        timestamp: j['timestamp'].toString(),
        dateCompact: j['dateCompact'].toString(),
        localPath: j['localPath']?.toString(),
        originalPath: j['originalPath']?.toString(),
        seqNo: (j['seqNo'] as num?)?.toInt(),
      );
}

class NoteItem {
  final String id;
  String title;
  String body;
  bool isTodo;
  bool done;
  bool pinned;
  String updatedAt;
  String project;

  NoteItem({
    required this.id,
    required this.title,
    required this.body,
    this.isTodo = false,
    this.done = false,
    this.pinned = false,
    required this.updatedAt,
    this.project = '',
  });

  bool matchesQuery(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    return title.toLowerCase().contains(q) ||
        body.toLowerCase().contains(q) ||
        project.toLowerCase().contains(q);
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'body': body,
        'isTodo': isTodo,
        'done': done,
        'pinned': pinned,
        'updatedAt': updatedAt,
        'project': project,
      };

  factory NoteItem.fromJson(Map<String, dynamic> j) => NoteItem(
        id: j['id'].toString(),
        title: j['title'].toString(),
        body: j['body'].toString(),
        isTodo: j['isTodo'] == true,
        done: j['done'] == true,
        pinned: j['pinned'] == true,
        updatedAt: j['updatedAt'].toString(),
        project: j['project']?.toString() ?? '',
      );
}

class FileVersion {
  String ver;
  String time;
  String size;
  String note;
  String? localPath;

  FileVersion({
    required this.ver,
    required this.time,
    required this.size,
    required this.note,
    this.localPath,
  });

  Map<String, dynamic> toJson() => {
        'ver': ver,
        'time': time,
        'size': size,
        'note': note,
        'localPath': localPath,
      };

  factory FileVersion.fromJson(Map<String, dynamic> j) => FileVersion(
        ver: j['ver'].toString(),
        time: j['time'].toString(),
        size: j['size'].toString(),
        note: j['note'].toString(),
        localPath: j['localPath']?.toString(),
      );
}

class ManagedFile {
  final String id;
  String project;
  bool isGlobal;
  String name;
  String ext;
  String currentVersion;
  List<FileVersion> versions;

  ManagedFile({
    required this.id,
    required this.project,
    this.isGlobal = false,
    required this.name,
    required this.ext,
    required this.currentVersion,
    required this.versions,
  });

  FileVersion get headVersion {
    for (final v in versions) {
      if (v.ver == currentVersion) return v;
    }
    return versions.first;
  }

  bool hasVersion(String ver) => versions.any((v) => v.ver.trim() == ver.trim());

  bool matchesQuery(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (name.toLowerCase().contains(q)) return true;
    if (ext.toLowerCase().contains(q)) return true;
    if (project.toLowerCase().contains(q)) return true;
    if (isGlobal && '全局'.contains(q)) return true;
    return versions.any(
      (v) => v.ver.toLowerCase().contains(q) || v.note.toLowerCase().contains(q),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'project': project,
        'isGlobal': isGlobal,
        'name': name,
        'ext': ext,
        'currentVersion': currentVersion,
        'versions': versions.map((v) => v.toJson()).toList(),
      };

  factory ManagedFile.fromJson(Map<String, dynamic> j) => ManagedFile(
        id: j['id'].toString(),
        project: j['project'].toString(),
        isGlobal: j['isGlobal'] == true,
        name: j['name'].toString(),
        ext: j['ext'].toString(),
        currentVersion: j['currentVersion'].toString(),
        versions: (j['versions'] as List)
            .map((e) => FileVersion.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}

class LanDevice {
  final String name;
  final String ip;
  final int port;
  final String pin;

  const LanDevice({
    required this.name,
    required this.ip,
    this.port = 8765,
    this.pin = '',
  });

  String get baseUrl => 'http://$ip:$port';

  LanDevice copyWith({
    String? name,
    String? ip,
    int? port,
    String? pin,
  }) =>
      LanDevice(
        name: name ?? this.name,
        ip: ip ?? this.ip,
        port: port ?? this.port,
        pin: pin ?? this.pin,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'ip': ip,
        'port': port,
        if (pin.isNotEmpty) 'pin': pin,
      };

  factory LanDevice.fromJson(Map<String, dynamic> j) => LanDevice(
        name: j['name']?.toString() ?? 'Windows 终端',
        ip: j['ip']?.toString() ?? '',
        port: (j['port'] as num?)?.toInt() ?? 8765,
        pin: j['pin']?.toString() ?? '',
      );
}

class LanTransferItem {
  final String id;
  final String kind; // "text" | "file"
  final String sender;
  final String? senderId;
  final String? text;
  final String? fileName;
  final String? sizeText;
  final String? project;
  final String? version;
  final String createdAt;
  bool savedToFiles;

  LanTransferItem({
    required this.id,
    required this.kind,
    required this.sender,
    this.senderId,
    this.text,
    this.fileName,
    this.sizeText,
    this.project,
    this.version,
    required this.createdAt,
    this.savedToFiles = false,
  });

  factory LanTransferItem.fromJson(Map<String, dynamic> j) => LanTransferItem(
        id: j['id'].toString(),
        kind: j['kind'].toString(),
        sender: j['sender']?.toString() ?? '终端',
        senderId: j['senderId']?.toString(),
        text: j['text']?.toString(),
        fileName: j['fileName']?.toString(),
        sizeText: j['sizeText']?.toString(),
        project: j['project']?.toString(),
        version: j['version']?.toString(),
        createdAt: j['createdAt']?.toString() ?? '',
      );
}
