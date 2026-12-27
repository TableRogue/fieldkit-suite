import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:path_provider/path_provider.dart';
import '../models/models.dart';
import 'file_storage_service.dart';

class _ZipEntryJob {
  final String entryPath;
  final String? localPath;
  final String placeholder;

  const _ZipEntryJob({
    required this.entryPath,
    required this.localPath,
    required this.placeholder,
  });
}

bool _isPrecompressedExt(String path) {
  final lower = path.toLowerCase();
  return lower.endsWith('.jpg') ||
      lower.endsWith('.jpeg') ||
      lower.endsWith('.png') ||
      lower.endsWith('.webp') ||
      lower.endsWith('.heic') ||
      lower.endsWith('.zip');
}

void _encodeZipStreamingSync(List<_ZipEntryJob> jobs, String outPath) {
  final tmpPath = '$outPath.tmp';
  final encoder = ZipFileEncoder();
  final usedPaths = <String, int>{};

  try {
    encoder.create(tmpPath, level: ZipFileEncoder.STORE);
    for (final job in jobs) {
      String entryPath = job.entryPath;
      final count = usedPaths[entryPath] ?? 0;
      if (count > 0) {
        final dot = entryPath.lastIndexOf('.');
        if (dot > 0) {
          entryPath = '${entryPath.substring(0, dot)}_${count + 1}${entryPath.substring(dot)}';
        } else {
          entryPath = '${entryPath}_${count + 1}';
        }
      }
      usedPaths[job.entryPath] = count + 1;

      final localPath = job.localPath;
      if (localPath != null && File(localPath).existsSync()) {
        final file = File(localPath);
        final fileStream = InputFileStream(localPath);
        try {
          final archiveFile = ArchiveFile.stream(entryPath, file.lengthSync(), fileStream);
          archiveFile.compress = !_isPrecompressedExt(entryPath);
          archiveFile.lastModTime = file.lastModifiedSync().millisecondsSinceEpoch ~/ 1000;
          encoder.addArchiveFile(archiveFile);
        } finally {
          fileStream.closeSync();
        }
      } else {
        final bytes = utf8.encode(job.placeholder);
        encoder.addArchiveFile(ArchiveFile(entryPath, bytes.length, bytes));
      }
    }
    encoder.closeSync();
    File(tmpPath).renameSync(outPath);
  } catch (_) {
    try {
      encoder.closeSync();
    } catch (_) {}
    try {
      final tmp = File(tmpPath);
      if (tmp.existsSync()) tmp.deleteSync();
    } catch (_) {}
    rethrow;
  }
}

const List<String> _backupDataDirs = [
  FileStorageService.photosDirName,
  FileStorageService.photoOriginalsDirName,
  FileStorageService.managedFilesDirName,
  FileStorageService.lanDownloadsDirName,
];

String? _toRelativeBackupPath(String? rawPath) {
  if (rawPath == null || rawPath.isEmpty) return null;
  final normalized = rawPath.replaceAll('\\', '/');
  for (final dir in _backupDataDirs) {
    final marker = '/$dir/';
    final idx = normalized.indexOf(marker);
    if (idx >= 0) {
      return normalized.substring(idx + 1);
    }
    if (normalized.startsWith('$dir/')) {
      return normalized;
    }
  }
  return rawPath;
}

String? _remapBackupPath(String? rawPath, String docsPath) {
  if (rawPath == null || rawPath.isEmpty) return null;
  final normalized = rawPath.replaceAll('\\', '/');
  for (final dir in _backupDataDirs) {
    final marker = '/$dir/';
    final idx = normalized.indexOf(marker);
    if (idx >= 0) {
      final rel = normalized.substring(idx + 1);
      if (!rel.split('/').contains('..')) {
        return '$docsPath/$rel';
      }
    }
    if (normalized.startsWith('$dir/') && !normalized.split('/').contains('..')) {
      return '$docsPath/$normalized';
    }
  }
  return rawPath;
}

void _encodeCompleteBackupZipSync(String docsPath, String stateJson, String outPath) {
  final tmpPath = '$outPath.tmp';
  final encoder = ZipFileEncoder();

  try {
    // Rewrite localPath/originalPath inside backup.json to portable relative paths
    final decoded = jsonDecode(stateJson) as Map<String, dynamic>;
    final state = decoded['state'] is Map ? Map<String, dynamic>.from(decoded['state'] as Map) : null;
    if (state != null) {
      if (state['photos'] is List) {
        final rewritten = <Map<String, dynamic>>[];
        for (final entry in state['photos'] as List) {
          if (entry is Map) {
            final p = Map<String, dynamic>.from(entry);
            p['localPath'] = _toRelativeBackupPath(p['localPath']?.toString());
            if (p.containsKey('originalPath')) {
              p['originalPath'] = _toRelativeBackupPath(p['originalPath']?.toString());
            }
            rewritten.add(p);
          }
        }
        state['photos'] = rewritten;
      }
      if (state['files'] is List) {
        final rewrittenFiles = <Map<String, dynamic>>[];
        for (final entry in state['files'] as List) {
          if (entry is Map) {
            final f = Map<String, dynamic>.from(entry);
            if (f['versions'] is List) {
              final vers = <Map<String, dynamic>>[];
              for (final ve in f['versions'] as List) {
                if (ve is Map) {
                  final v = Map<String, dynamic>.from(ve);
                  v['localPath'] = _toRelativeBackupPath(v['localPath']?.toString());
                  vers.add(v);
                }
              }
              f['versions'] = vers;
            }
            rewrittenFiles.add(f);
          }
        }
        state['files'] = rewrittenFiles;
      }
      decoded['state'] = state;
      decoded['format'] = 'fieldkit_complete_backup_v1';
    }

    encoder.create(tmpPath, level: ZipFileEncoder.STORE);
    final metaBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(decoded));
    encoder.addArchiveFile(ArchiveFile('backup.json', metaBytes.length, metaBytes));

    for (final dirName in _backupDataDirs) {
      final dir = Directory('$docsPath/$dirName');
      if (!dir.existsSync()) continue;
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final rel = entity.path.substring(docsPath.length + 1).replaceAll('\\', '/');
        final fileStream = InputFileStream(entity.path);
        try {
          final af = ArchiveFile.stream(rel, entity.lengthSync(), fileStream);
          af.compress = !_isPrecompressedExt(rel);
          af.lastModTime = entity.lastModifiedSync().millisecondsSinceEpoch ~/ 1000;
          encoder.addArchiveFile(af);
        } finally {
          fileStream.closeSync();
        }
      }
    }

    encoder.closeSync();
    File(tmpPath).renameSync(outPath);
  } catch (_) {
    try {
      encoder.closeSync();
    } catch (_) {}
    try {
      final tmp = File(tmpPath);
      if (tmp.existsSync()) tmp.deleteSync();
    } catch (_) {}
    rethrow;
  }
}

bool _isSafeBackupEntryPath(String name) {
  final normalized = name.replaceAll('\\', '/');
  if (normalized.isEmpty || normalized.startsWith('/') || normalized.contains(':')) {
    return false;
  }
  final segments = normalized.split('/');
  if (segments.any((s) => s == '..' || s.isEmpty && normalized != '${segments.first}/')) {
    return false;
  }
  if (segments.first == 'backup.json' && segments.length == 1) return true;
  return _backupDataDirs.contains(segments.first);
}

String _decodeCompleteBackupZipSync(String zipPath, String docsPath) {
  final input = InputFileStream(zipPath);
  try {
    final archive = ZipDecoder().decodeBuffer(input);
    String? backupJsonRaw;

    for (final file in archive.files) {
      if (!file.isFile) continue;
      final normalizedName = file.name.replaceAll('\\', '/');
      if (!_isSafeBackupEntryPath(normalizedName)) {
        continue;
      }
      if (normalizedName == 'backup.json') {
        final content = file.content;
        if (content is List<int>) {
          backupJsonRaw = utf8.decode(content);
        }
        continue;
      }
      final target = File('$docsPath/$normalizedName');
      target.parent.createSync(recursive: true);
      final out = OutputFileStream(target.path);
      try {
        file.writeContent(out);
      } finally {
        out.closeSync();
      }
    }

    if (backupJsonRaw == null || backupJsonRaw.trim().isEmpty) {
      throw const FormatException('备份包缺少 backup.json 元数据');
    }

    final decoded = jsonDecode(backupJsonRaw);
    if (decoded is! Map) {
      throw const FormatException('backup.json 格式无效');
    }
    final map = Map<String, dynamic>.from(decoded);
    final state = map['state'] is Map ? Map<String, dynamic>.from(map['state'] as Map) : null;
    if (state != null) {
      if (state['photos'] is List) {
        final rewritten = <Map<String, dynamic>>[];
        for (final entry in state['photos'] as List) {
          if (entry is Map) {
            final p = Map<String, dynamic>.from(entry);
            p['localPath'] = _remapBackupPath(p['localPath']?.toString(), docsPath);
            if (p.containsKey('originalPath')) {
              p['originalPath'] = _remapBackupPath(p['originalPath']?.toString(), docsPath);
            }
            rewritten.add(p);
          }
        }
        state['photos'] = rewritten;
      }
      if (state['files'] is List) {
        final rewrittenFiles = <Map<String, dynamic>>[];
        for (final entry in state['files'] as List) {
          if (entry is Map) {
            final f = Map<String, dynamic>.from(entry);
            if (f['versions'] is List) {
              final vers = <Map<String, dynamic>>[];
              for (final ve in f['versions'] as List) {
                if (ve is Map) {
                  final v = Map<String, dynamic>.from(ve);
                  v['localPath'] = _remapBackupPath(v['localPath']?.toString(), docsPath);
                  vers.add(v);
                }
              }
              f['versions'] = vers;
            }
            rewrittenFiles.add(f);
          }
        }
        state['files'] = rewrittenFiles;
      }
      map['state'] = state;
    }

    return jsonEncode(map);
  } finally {
    input.closeSync();
  }
}

class ExportService {
  String _timestamp() {
    final now = DateTime.now();
    return '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_'
        '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
  }

  /// Exports selected photos into a streaming ZIP archive inside a background isolate.
  /// Precompressed images are stored without re-deflating (STORE) to keep RAM constant and speed high.
  Future<File> buildPhotoArchiveZip({
    required String projectName,
    required List<PhotoItem> photos,
    required bool nestedFolders,
    bool includeTimestamp = true,
  }) async {
    final jobs = <_ZipEntryJob>[];
    for (int i = 0; i < photos.length; i++) {
      final p = photos[i];
      final entryPath = nestedFolders ? p.buildNestedPath(i) : p.buildFilename(i);
      jobs.add(
        _ZipEntryJob(
          entryPath: entryPath,
          localPath: p.localPath,
          placeholder: 'FieldKit Photo Placeholder: ${p.tags.join(' / ')} (${p.timestamp})',
        ),
      );
    }

    final dir = await getApplicationDocumentsDirectory();
    final modeLabel = nestedFolders ? '目录归档' : '扁平命名';
    final safeProject = projectName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final suffix = includeTimestamp ? '_${_timestamp()}' : '';
    final outPath = '${dir.path}/${safeProject}_$modeLabel$suffix.zip';

    await Isolate.run(() => _encodeZipStreamingSync(jobs, outPath));
    return File(outPath);
  }

  Future<File> exportTagTemplateJson(TagTemplate template) async {
    final dir = await getApplicationDocumentsDirectory();
    final safeName = template.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final file = File('${dir.path}/${safeName}_标签模板.json');
    await file.writeAsString(template.toPrettyJson());
    return file;
  }

  Future<File> exportFullBackupFile(String backupJson) async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/小华实施_全量备份_${_timestamp()}.json');
    await file.writeAsString(backupJson);
    return file;
  }

  /// Creates a complete streaming `.zip` backup containing `backup.json` and all managed media/files.
  Future<File> exportCompleteBackupZip({required String stateJson}) async {
    final dir = await getApplicationDocumentsDirectory();
    final outPath = '${dir.path}/小华实施_完整备份_${_timestamp()}.zip';
    await Isolate.run(() => _encodeCompleteBackupZipSync(dir.path, stateJson, outPath));
    return File(outPath);
  }

  /// Safely extracts a complete `.zip` backup (with Zip Slip protection) and returns
  /// the rewritten JSON string with file paths remapped to this device's documents directory.
  Future<String> importCompleteBackupZip(File zipFile) async {
    final dir = await getApplicationDocumentsDirectory();
    return Isolate.run(() => _decodeCompleteBackupZipSync(zipFile.path, dir.path));
  }
}
