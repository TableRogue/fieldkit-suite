import 'dart:convert';

class TagTemplate {
  String name;
  List<String> levels;
  List<String> l1;
  Map<String, List<String>> l2ByL1;
  List<String> l3;
  List<String> l4;

  TagTemplate({
    required this.name,
    required this.levels,
    required this.l1,
    required this.l2ByL1,
    required this.l3,
    required this.l4,
  });

  List<String> getL2Options(String selectedL1) {
    final opts = l2ByL1[selectedL1];
    if (opts != null && opts.isNotEmpty) return opts;
    return ['默认点位'];
  }

  TagTemplate deepCopy() => TagTemplate.fromJson(toJson());

  Map<String, dynamic> toJson() => {
        'name': name,
        'levels': levels,
        'l1': l1,
        'l2ByL1': l2ByL1,
        'l3': l3,
        'l4': l4,
      };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());

  factory TagTemplate.fromJson(Map<String, dynamic> json) {
    final rawL1 = (json['l1'] as List?)?.map((e) => e.toString()).where((e) => e.isNotEmpty).toList() ?? [];
    final rawL3 = (json['l3'] as List?)?.map((e) => e.toString()).where((e) => e.isNotEmpty).toList() ?? [];
    final rawL4 = (json['l4'] as List?)?.map((e) => e.toString()).where((e) => e.isNotEmpty).toList() ?? [];
    if (rawL1.isEmpty || rawL3.isEmpty || rawL4.isEmpty) {
      throw const FormatException('标签模板缺少必要的 l1 / l3 / l4 层级');
    }
    final rawLevels = (json['levels'] as List?)?.map((e) => e.toString()).toList();
    final levels = (rawLevels != null && rawLevels.length == 4) ? rawLevels : ['一级', '二级', '三级', '四级'];

    final Map<String, List<String>> l2Map = {};
    final srcL2 = json['l2ByL1'] is Map ? Map<String, dynamic>.from(json['l2ByL1'] as Map) : <String, dynamic>{};
    for (final k in rawL1) {
      final arr = (srcL2[k] as List?)?.map((e) => e.toString()).where((e) => e.isNotEmpty).toList() ?? [];
      l2Map[k] = arr.isNotEmpty ? arr : ['默认点位'];
    }

    return TagTemplate(
      name: (json['name']?.toString().trim().isNotEmpty ?? false) ? json['name'].toString().trim() : '自定义模板',
      levels: levels,
      l1: rawL1,
      l2ByL1: l2Map,
      l3: rawL3,
      l4: rawL4,
    );
  }
}

class PhotoItem {
  final String id;
  final String project;
  final List<String> tags;
  final String timestamp;
  final String dateCompact;
  final String? localPath;

  PhotoItem({
    required this.id,
    required this.project,
    required this.tags,
    required this.timestamp,
    required this.dateCompact,
    this.localPath,
  });

  String buildFilename(int index) {
    final seq = (index + 1).toString().padLeft(2, '0');
    return '${tags.join('_')}_${dateCompact}_$seq.jpg';
  }

  String buildNestedPath(int index) {
    final seq = (index + 1).toString().padLeft(2, '0');
    return '${tags.join('/')}/${dateCompact}_$seq.jpg';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'project': project,
        'tags': tags,
        'timestamp': timestamp,
        'dateCompact': dateCompact,
        'localPath': localPath,
      };

  factory PhotoItem.fromJson(Map<String, dynamic> j) => PhotoItem(
        id: j['id'].toString(),
        project: j['project'].toString(),
        tags: (j['tags'] as List).map((e) => e.toString()).toList(),
        timestamp: j['timestamp'].toString(),
        dateCompact: j['dateCompact'].toString(),
        localPath: j['localPath']?.toString(),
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

  NoteItem({
    required this.id,
    required this.title,
    required this.body,
    this.isTodo = false,
    this.done = false,
    this.pinned = false,
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'body': body,
        'isTodo': isTodo,
        'done': done,
        'pinned': pinned,
        'updatedAt': updatedAt,
      };

  factory NoteItem.fromJson(Map<String, dynamic> j) => NoteItem(
        id: j['id'].toString(),
        title: j['title'].toString(),
        body: j['body'].toString(),
        isTodo: j['isTodo'] == true,
        done: j['done'] == true,
        pinned: j['pinned'] == true,
        updatedAt: j['updatedAt'].toString(),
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

  const LanDevice({required this.name, required this.ip, this.port = 8765});

  String get baseUrl => 'http://$ip:$port';
}

class LanTransferItem {
  final String id;
  final String kind; // "text" | "file"
  final String sender;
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
        text: j['text']?.toString(),
        fileName: j['fileName']?.toString(),
        sizeText: j['sizeText']?.toString(),
        project: j['project']?.toString(),
        version: j['version']?.toString(),
        createdAt: j['createdAt']?.toString() ?? '',
      );
}
