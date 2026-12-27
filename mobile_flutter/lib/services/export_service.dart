import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:path_provider/path_provider.dart';
import '../models/models.dart';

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

void _encodeZipSync(List<_ZipEntryJob> jobs, String outPath) {
  final archive = Archive();
  final usedPaths = <String, int>{};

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

    List<int> bytes;
    if (job.localPath != null && File(job.localPath!).existsSync()) {
      bytes = File(job.localPath!).readAsBytesSync();
    } else {
      bytes = utf8.encode(job.placeholder);
    }
    archive.addFile(ArchiveFile(entryPath, bytes.length, bytes));
  }

  final zipData = ZipEncoder().encode(archive);
  final tmpPath = '$outPath.tmp';
  final tmpFile = File(tmpPath);
  tmpFile.writeAsBytesSync(zipData ?? <int>[], flush: true);
  tmpFile.renameSync(outPath);
}

class ExportService {
  /// Exports selected photos into a ZIP archive inside a background isolate using either:
  /// - `nestedFolders = true`: nested folder hierarchy with flat filenames (`区域/子区域/设备/区域_子区域_设备_日期_序号.jpg`)
  /// - `nestedFolders = false`: flat filenames with tags (`区域_子区域_设备_日期_序号.jpg`)
  Future<File> buildPhotoArchiveZip({
    required String projectName,
    required List<PhotoItem> photos,
    required bool nestedFolders,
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
    final outPath = '${dir.path}/${safeProject}_$modeLabel.zip';

    await Isolate.run(() => _encodeZipSync(jobs, outPath));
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
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    final file = File('${dir.path}/FieldKit_全量备份_$stamp.json');
    await file.writeAsString(backupJson);
    return file;
  }
}
