import 'dart:io';

import 'package:path_provider/path_provider.dart';

class StorageSummary {
  final int photoBytes;
  final int photoFiles;
  final int managedBytes;
  final int managedFiles;
  final int lanDownloadBytes;
  final int lanDownloadFiles;
  final int exportBytes;
  final int exportFiles;

  const StorageSummary({
    required this.photoBytes,
    required this.photoFiles,
    required this.managedBytes,
    required this.managedFiles,
    required this.lanDownloadBytes,
    required this.lanDownloadFiles,
    required this.exportBytes,
    required this.exportFiles,
  });

  int get totalBytes => photoBytes + managedBytes + lanDownloadBytes + exportBytes;
}

class FileStorageService {
  static String formatBytes(int bytes) {
    const kb = 1024;
    const mb = kb * 1024;
    const gb = mb * 1024;
    if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
    if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
    if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(1)} KB';
    return '$bytes B';
  }

  static String sanitizeFileName(String raw) {
    final cleaned = raw.trim().replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_');
    return cleaned.isEmpty ? 'unnamed_file' : cleaned;
  }

  static Future<Directory> _ensureSubdir(String name) async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/$name');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static Future<Directory> ensurePhotosDir() => _ensureSubdir('fieldkit_photos');
  static Future<Directory> ensureManagedFilesDir() => _ensureSubdir('fieldkit_files');
  static Future<Directory> ensureLanDownloadsDir() => _ensureSubdir('fieldkit_lan_downloads');

  /// Copies a user-picked file into persistent app storage so OS cache cleanup never breaks managed files.
  static Future<File> copyToManagedStorage(File source, String displayName) async {
    final dir = await ensureManagedFilesDir();
    final safeName = sanitizeFileName(displayName);
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final dstPath = '${dir.path}/${stamp}_$safeName';
    return source.copy(dstPath);
  }

  /// Copies an existing gallery photo into persistent photo archive storage.
  static Future<File> copyToPhotosStorage(File source) async {
    final dir = await ensurePhotosDir();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final dstPath = '${dir.path}/import_$stamp.jpg';
    return source.copy(dstPath);
  }

  /// Builds a persistent target file path for a file downloaded over LAN.
  static Future<File> createLanDownloadFile(String fileName) async {
    final dir = await ensureLanDownloadsDir();
    final safeName = sanitizeFileName(fileName);
    final stamp = DateTime.now().microsecondsSinceEpoch;
    return File('${dir.path}/${stamp}_$safeName');
  }

  static Future<(int, int)> _dirStats(Directory dir) async {
    if (!await dir.exists()) return (0, 0);
    int bytes = 0;
    int count = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        try {
          bytes += await entity.length();
          count++;
        } catch (_) {}
      }
    }
    return (bytes, count);
  }

  static Future<StorageSummary> computeSummary() async {
    final docs = await getApplicationDocumentsDirectory();
    final (pBytes, pCount) = await _dirStats(Directory('${docs.path}/fieldkit_photos'));
    final (mBytes, mCount) = await _dirStats(Directory('${docs.path}/fieldkit_files'));
    final (lBytes, lCount) = await _dirStats(Directory('${docs.path}/fieldkit_lan_downloads'));

    int eBytes = 0;
    int eCount = 0;
    if (await docs.exists()) {
      await for (final entity in docs.list(followLinks: false)) {
        if (entity is File) {
          final lower = entity.path.toLowerCase();
          if (lower.endsWith('.zip') ||
              lower.endsWith('_标签模板.json') ||
              lower.contains('fieldkit_全量备份_') ||
              lower.contains('小华实施_全量备份_')) {
            try {
              eBytes += await entity.length();
              eCount++;
            } catch (_) {}
          }
        }
      }
    }

    return StorageSummary(
      photoBytes: pBytes,
      photoFiles: pCount,
      managedBytes: mBytes,
      managedFiles: mCount,
      lanDownloadBytes: lBytes,
      lanDownloadFiles: lCount,
      exportBytes: eBytes,
      exportFiles: eCount,
    );
  }

  /// Removes temporary generated ZIP / JSON export files in app documents root.
  static Future<int> clearTemporaryExports() async {
    final docs = await getApplicationDocumentsDirectory();
    if (!await docs.exists()) return 0;
    int deleted = 0;
    await for (final entity in docs.list(followLinks: false)) {
      if (entity is File) {
        final lower = entity.path.toLowerCase();
        if (lower.endsWith('.zip') ||
            lower.endsWith('_标签模板.json') ||
            lower.contains('fieldkit_全量备份_') ||
            lower.contains('小华实施_全量备份_')) {
          try {
            await entity.delete();
            deleted++;
          } catch (_) {}
        }
      }
    }
    return deleted;
  }
}
