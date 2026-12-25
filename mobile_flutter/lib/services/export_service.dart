import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path_provider/path_provider.dart';
import '../models/models.dart';

class ExportService {
  /// Exports selected photos into a ZIP archive using either:
  /// - `nestedFolders = true`: nested folder hierarchy with flat filenames (`区域/子区域/设备/区域_子区域_设备_日期_序号.jpg`)
  /// - `nestedFolders = false`: flat filenames with tags (`区域_子区域_设备_日期_序号.jpg`)
  Future<File> buildPhotoArchiveZip({
    required String projectName,
    required List<PhotoItem> photos,
    required bool nestedFolders,
  }) async {
    final archive = Archive();
    for (int i = 0; i < photos.length; i++) {
      final p = photos[i];
      final entryPath = nestedFolders ? p.buildNestedPath(i) : p.buildFilename(i);
      List<int> bytes;
      if (p.localPath != null && await File(p.localPath!).exists()) {
        bytes = await File(p.localPath!).readAsBytes();
      } else {
        bytes = utf8.encode('FieldKit Photo Placeholder: ${p.tags.join(' / ')} (${p.timestamp})');
      }
      archive.addFile(ArchiveFile(entryPath, bytes.length, bytes));
    }

    final zipData = ZipEncoder().encode(archive);
    final dir = await getApplicationDocumentsDirectory();
    final modeLabel = nestedFolders ? '目录归档' : '扁平命名';
    final safeProject = projectName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final outFile = File('${dir.path}/${safeProject}_$modeLabel.zip');
    await outFile.writeAsBytes(zipData ?? <int>[]);
    return outFile;
  }

  Future<File> exportTagTemplateJson(TagTemplate template) async {
    final dir = await getApplicationDocumentsDirectory();
    final safeName = template.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final file = File('${dir.path}/${safeName}_标签模板.json');
    await file.writeAsString(template.toPrettyJson());
    return file;
  }
}
