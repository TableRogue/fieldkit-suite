import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zxing2/qrcode.dart';

import 'package:fieldkit_toolbox/models/models.dart';
import 'package:fieldkit_toolbox/screens/lan_screen.dart';
import 'package:fieldkit_toolbox/screens/photo_module_screen.dart';
import 'package:fieldkit_toolbox/services/export_service.dart';
import 'package:fieldkit_toolbox/services/file_storage_service.dart';
import 'package:fieldkit_toolbox/services/lan_service.dart';
import 'package:fieldkit_toolbox/services/photo_crop_service.dart';
import 'package:fieldkit_toolbox/services/qr_decode_service.dart';
import 'package:fieldkit_toolbox/services/state_persistence_service.dart';
import 'package:fieldkit_toolbox/state/app_state.dart';

class _RealHttpOverrides extends HttpOverrides {}

class _FlakyPersistenceService extends StatePersistenceService {
  int writeCount = 0;
  bool failNext = false;
  String? stored;
  Duration writeDelay = Duration.zero;

  @override
  Future<String?> readRawState() async => stored;

  @override
  Future<void> writeRawState(String payload) async {
    writeCount++;
    if (writeDelay > Duration.zero) {
      await Future.delayed(writeDelay);
    }
    if (failNext) {
      failNext = false;
      throw const FileSystemException('simulated disk full');
    }
    stored = payload;
  }
}

Future<T> _withRealHttp<T>(Future<T> Function() action) async {
  final prev = HttpOverrides.current;
  HttpOverrides.global = _RealHttpOverrides();
  try {
    return await action();
  } finally {
    HttpOverrides.global = prev;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory tempDir;
  late String currentDocsPath;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('fieldkit_v020_test_');
    currentDocsPath = tempDir.path;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (MethodCall call) async {
      if (call.method == 'getApplicationDocumentsDirectory') {
        return currentDocsPath;
      }
      return null;
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('ExportService streaming ZIP archive deduplicates filenames and packs real media', () async {
    final photosDir = await FileStorageService.ensurePhotosDir();
    final f1 = File('${photosDir.path}/a.jpg');
    final f2 = File('${photosDir.path}/b.jpg');
    await f1.writeAsBytes([1, 2, 3, 4, 5]);
    await f2.writeAsBytes([9, 8, 7, 6]);

    final p1 = PhotoItem(
      id: 'p1',
      project: 'P',
      tags: ['机房'],
      timestamp: '09:00',
      dateCompact: '20261227',
      localPath: f1.path,
      seqNo: 1,
    );
    final p2 = PhotoItem(
      id: 'p2',
      project: 'P',
      tags: ['机房'],
      timestamp: '09:01',
      dateCompact: '20261227',
      localPath: f2.path,
      seqNo: 1,
    );

    final svc = ExportService();
    final zip = await svc.buildPhotoArchiveZip(
      projectName: '测试',
      photos: [p1, p2],
      nestedFolders: false,
      includeTimestamp: false,
    );
    expect(await zip.exists(), isTrue);
    final archive = ZipDecoder().decodeBytes(await zip.readAsBytes());
    final byName = {for (final f in archive.files) f.name: f.content as List<int>};
    expect(byName.keys.toSet(), {'机房_20261227_01.jpg', '机房_20261227_01_2.jpg'});
    expect(byName['机房_20261227_01.jpg'], [1, 2, 3, 4, 5]);
    expect(byName['机房_20261227_01_2.jpg'], [9, 8, 7, 6]);
  });

  test('ExportService complete backup ZIP remaps paths on restore and blocks Zip Slip', () async {
    final sourceDocs = Directory('${tempDir.path}/source_docs');
    final restoreDocs = Directory('${tempDir.path}/restore_docs');
    await sourceDocs.create(recursive: true);
    await restoreDocs.create(recursive: true);
    currentDocsPath = sourceDocs.path;

    final photosDir = await FileStorageService.ensurePhotosDir();
    final origDir = await FileStorageService.ensurePhotoOriginalsDir();
    final filesDir = await FileStorageService.ensureManagedFilesDir();

    final photoFile = File('${photosDir.path}/shot_1.jpg');
    final origFile = File('${origDir.path}/orig_1.jpg');
    final docFile = File('${filesDir.path}/plan_v1.pdf');
    await photoFile.writeAsBytes([10, 20, 30]);
    await origFile.writeAsBytes([11, 22, 33]);
    await docFile.writeAsString('PDF-CONTENT');

    final st = AppState();
    addTearDown(st.dispose);
    st.addPhoto(localPath: photoFile.path, originalPath: origFile.path);
    st.addManagedFile(name: 'plan_v1.pdf', project: '默认项目', localPath: docFile.path);

    final svc = ExportService();
    final backupZip = await svc.exportCompleteBackupZip(stateJson: st.exportFullBackupJson());
    expect(backupZip.path, contains('小华实施_完整备份_'));
    expect(await backupZip.exists(), isTrue);

    // Verify backup.json stores relative portable paths
    final rawArchive = ZipDecoder().decodeBytes(await backupZip.readAsBytes());
    final metaEntry = rawArchive.files.firstWhere((f) => f.name == 'backup.json');
    final metaJson = jsonDecode(utf8.decode(metaEntry.content as List<int>)) as Map<String, dynamic>;
    expect(metaJson['format'], 'fieldkit_complete_backup_v1');
    final stateMap = metaJson['state'] as Map<String, dynamic>;
    final exportedPhoto = (stateMap['photos'] as List).first as Map<String, dynamic>;
    expect(exportedPhoto['localPath'], 'fieldkit_photos/shot_1.jpg');
    expect(exportedPhoto['originalPath'], 'fieldkit_photos_orig/orig_1.jpg');
    final exportedFileVer = (((stateMap['files'] as List).first as Map)['versions'] as List).first as Map<String, dynamic>;
    expect(exportedFileVer['localPath'], 'fieldkit_files/plan_v1.pdf');

    // Restore into a different documents directory
    currentDocsPath = restoreDocs.path;
    final rewrittenJson = await svc.importCompleteBackupZip(backupZip);
    final restoredState = AppState();
    addTearDown(restoredState.dispose);
    restoredState.importFullBackupJson(rewrittenJson);
    await restoredState.flushPendingSave();

    expect(restoredState.photos.single.localPath, '${restoreDocs.path}/fieldkit_photos/shot_1.jpg');
    expect(restoredState.photos.single.originalPath, '${restoreDocs.path}/fieldkit_photos_orig/orig_1.jpg');
    expect(await File(restoredState.photos.single.localPath!).readAsBytes(), [10, 20, 30]);
    expect(await File(restoredState.photos.single.originalPath!).readAsBytes(), [11, 22, 33]);
    expect(await File(restoredState.files.single.versions.single.localPath!).readAsString(), 'PDF-CONTENT');

    // Zip Slip rejection test
    final maliciousZip = File('${tempDir.path}/zip_slip.zip');
    final encoder = ZipFileEncoder()..create(maliciousZip.path);
    final metaBytes = utf8.encode(jsonEncode({'state': {'projects': ['默认项目']}}));
    encoder.addArchiveFile(ArchiveFile('backup.json', metaBytes.length, metaBytes));
    final evilBytes = utf8.encode('pwned');
    encoder.addArchiveFile(ArchiveFile('../evil.txt', evilBytes.length, evilBytes));
    encoder.addArchiveFile(ArchiveFile('fieldkit_photos/../../evil2.txt', evilBytes.length, evilBytes));
    encoder.closeSync();

    final slipTarget = Directory('${tempDir.path}/nested/restore_target');
    await slipTarget.create(recursive: true);
    currentDocsPath = slipTarget.path;
    await svc.importCompleteBackupZip(maliciousZip);

    expect(await File('${tempDir.path}/nested/evil.txt').exists(), isFalse);
    expect(await File('${tempDir.path}/evil2.txt').exists(), isFalse);
    expect(await File('${slipTarget.path}/evil.txt').exists(), isFalse);
  });

  test('PhotoProcessingQueue caps concurrency at 2 and waitAll waits for completion', () async {
    final queue = PhotoProcessingQueue(maxConcurrent: 2);
    int active = 0;
    int peakActive = 0;
    int completed = 0;

    final futures = <Future<void>>[];
    for (int i = 0; i < 6; i++) {
      futures.add(
        queue.enqueue(() async {
          active++;
          if (active > peakActive) peakActive = active;
          await Future.delayed(const Duration(milliseconds: 30));
          active--;
          completed++;
        }),
      );
    }

    await queue.waitAll();
    expect(completed, 6);
    expect(peakActive, lessThanOrEqualTo(2));
    expect(peakActive, greaterThan(0));
    expect(queue.activeCount, 0);
    expect(queue.pendingCount, 0);
    await Future.wait(futures);
  });

  test('StatePersistenceService writes atomically and migrates legacy SharedPreferences once', () async {
    final svc = StatePersistenceService();
    await svc.writeRawState('{"projects":["A"]}');

    final stateFile = File('${tempDir.path}/${StatePersistenceService.stateFileName}');
    expect(await stateFile.exists(), isTrue);
    expect(tempDir.listSync().where((e) => e.path.endsWith('.tmp')), isEmpty);
    expect(await svc.readRawState(), '{"projects":["A"]}');

    // Clear JSON file and verify one-time migration from legacy SharedPreferences
    await stateFile.delete();
    SharedPreferences.setMockInitialValues({
      StatePersistenceService.legacyStorageKey: '{"projects":["旧项目"]}',
    });
    final migrated = await svc.readRawState();
    expect(migrated, '{"projects":["旧项目"]}');
    expect(await stateFile.exists(), isTrue);
    expect(await stateFile.readAsString(), '{"projects":["旧项目"]}');
  });

  test('AppState handles persistence error recovery, coalesced saves, archive purge, lookup, batch notify, and LAN cap', () async {
    final flaky = _FlakyPersistenceService()..failNext = true;
    final st = AppState(persistence: flaky);
    int notifyCount = 0;
    st.addListener(() => notifyCount++);

    // First save fails -> lastPersistenceError set and listener notified
    await st.save();
    expect(st.lastPersistenceError, isNotNull);
    final notifiesAfterError = notifyCount;
    expect(notifiesAfterError, greaterThan(0));

    // Second save succeeds -> lastPersistenceError cleared and listener notified again
    await st.save();
    expect(st.lastPersistenceError, isNull);
    expect(notifyCount, greaterThan(notifiesAfterError));

    // Serialized coalescing saves keep newest snapshot
    flaky.writeDelay = const Duration(milliseconds: 25);
    st.addProject('并发项目A');
    final f1 = st.save();
    st.addProject('并发项目B');
    final f2 = st.save();
    await Future.wait([f1, f2]);
    await st.flushPendingSave();
    final persisted = jsonDecode(flaky.stored!) as Map<String, dynamic>;
    expect(persisted['activeProject'], '并发项目B');
    flaky.writeDelay = Duration.zero;

    // addTagValuesBatch fires exactly one notification
    notifyCount = 0;
    final added = st.addTagValuesBatch(0, ['区域1', '区域2', '区域3']);
    expect(added, 3);
    expect(notifyCount, 1);

    // archivedProjectNames includes notes-only removed project, and purge deletes notes + photo/original files
    st.addProject('仅便签项目');
    st.addNote(title: '待清理', body: '内容', project: '仅便签项目');
    st.deleteProject('仅便签项目', deleteData: false);
    expect(st.archivedProjectNames, contains('仅便签项目'));
    st.purgeArchivedProjectData('仅便签项目');
    expect(st.notes.where((n) => n.project == '仅便签项目'), isEmpty);
    expect(st.archivedProjectNames, isNot(contains('仅便签项目')));

    final photoFile = File('${tempDir.path}/archived_photo.jpg')..writeAsBytesSync([1, 2, 3]);
    final origFile = File('${tempDir.path}/archived_orig.jpg')..writeAsBytesSync([4, 5, 6]);
    st.addProject('待删照片项目');
    st.addPhoto(localPath: photoFile.path, originalPath: origFile.path);
    st.deleteProject('待删照片项目', deleteData: false);
    st.purgeArchivedProjectData('待删照片项目');
    expect(await photoFile.exists(), isFalse);
    expect(await origFile.exists(), isFalse);

    // findManagedFileByName with isGlobal true/false and project null
    final projFile = st.addManagedFile(name: 'spec.pdf', project: '并发项目B', isGlobal: false);
    final globFile = st.addManagedFile(name: 'spec.pdf', project: '并发项目B', isGlobal: true);
    expect(st.findManagedFileByName('spec.pdf', isGlobal: true)?.id, globFile.id);
    expect(st.findManagedFileByName('spec.pdf', isGlobal: false, project: '并发项目B')?.id, projFile.id);
    expect(st.findManagedFileByName('spec.pdf', isGlobal: false, project: '并发项目A'), isNull);
    expect(st.findManagedFileByName('spec.pdf'), isNotNull);

    // savedLanItemIds capped at maxSavedLanItemIds (1000)
    for (int i = 0; i < 1050; i++) {
      st.saveLanFileToManager(
        LanTransferItem(
          id: 'lan-$i',
          kind: 'file',
          sender: 'PC',
          fileName: 'f_$i.txt',
          createdAt: '10:00',
        ),
      );
    }
    expect(st.savedLanItemIds.length, AppState.maxSavedLanItemIds);
    expect(st.savedLanItemIds.contains('lan-0'), isFalse);
    expect(st.savedLanItemIds.contains('lan-1049'), isTrue);

    await st.flushPendingSave();
    st.dispose();
  });

  test('processPhotoInIsolate re-renders updated watermark from unmodified originalPath', () async {
    final origPath = '${tempDir.path}/clean_orig.jpg';
    final destPath = '${tempDir.path}/rendered.jpg';
    final canvas = img.Image(width: 400, height: 300);
    img.fill(canvas, color: img.ColorRgb8(245, 245, 245));
    await File(origPath).writeAsBytes(img.encodeJpg(canvas, quality: 92));
    final origBytesBefore = await File(origPath).readAsBytes();

    final overlay1 = await renderWatermarkBadgeRgba(lines: ['标签A · 旧']);
    final ok1 = await processPhotoInIsolate(
      sourcePath: origPath,
      destPath: destPath,
      watermarkOverlay: overlay1,
      jpegQuality: 90,
    );
    expect(ok1, isTrue);
    final render1Bytes = await File(destPath).readAsBytes();

    final overlay2 = await renderWatermarkBadgeRgba(lines: ['标签B · 新更改', '补充行']);
    final ok2 = await processPhotoInIsolate(
      sourcePath: origPath,
      destPath: destPath,
      watermarkOverlay: overlay2,
      jpegQuality: 90,
    );
    expect(ok2, isTrue);
    final render2Bytes = await File(destPath).readAsBytes();
    final origBytesAfter = await File(origPath).readAsBytes();

    expect(origBytesAfter, origBytesBefore);
    expect(render2Bytes, isNot(equals(origBytesBefore)));
    expect(render2Bytes, isNot(equals(render1Bytes)));
  });

  test('LanService parses PIN query, sends X-FieldKit-Token, throws on 401, and aborts stalled downloads', () async {
    final ep1 = LanService.parseEndpoint('http://192.168.1.100:8765/?pin=4829');
    expect(ep1?.pin, '4829');
    expect(ep1?.port, 8765);

    final ep2 = LanService.parseEndpoint('192。168。1。100：9000／？pin＝7391');
    expect(ep2?.host, '192.168.1.100');
    expect(ep2?.port, 9000);
    expect(ep2?.pin, '7391');

    await _withRealHttp(() async {
      String? receivedToken;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      server.listen((HttpRequest req) async {
        receivedToken = req.headers.value(LanService.tokenHeader);
        if (req.uri.path == '/api/items') {
          if (receivedToken != '4829') {
            req.response.statusCode = HttpStatus.unauthorized;
            req.response.write(jsonEncode({'error': 'unauthorized'}));
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.write(jsonEncode({'items': []}));
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/download/stall') {
          req.response.statusCode = HttpStatus.ok;
          req.response.bufferOutput = false;
          req.response.add(utf8.encode('partial-chunk'));
          await req.response.flush();
          await Future.delayed(const Duration(seconds: 2));
          try {
            await req.response.close();
          } catch (_) {}
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final lan = LanService();
      final badDev = LanDevice(name: 'PC', ip: '127.0.0.1', port: server.port, pin: '0000');
      await expectLater(
        () => lan.fetchItems(badDev),
        throwsA(isA<LanAuthException>()),
      );

      final goodDev = LanDevice(name: 'PC', ip: '127.0.0.1', port: server.port, pin: '4829');
      final items = await lan.fetchItems(goodDev);
      expect(items, isEmpty);
      expect(receivedToken, '4829');

      final partialTarget = File('${tempDir.path}/stalled.bin');
      await expectLater(
        () => lan.downloadFile(
          goodDev,
          itemId: 'stall',
          targetFile: partialTarget,
          chunkTimeout: const Duration(milliseconds: 200),
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(await partialTarget.exists(), isFalse);
    });
  });

  test('QrDecodeService decodes real zxing2 QR from ARGB and padded YUV420 plane', () {
    const payload = 'http://192.168.1.100:8765?pin=4829';
    final qr = Encoder.encode(payload, ErrorCorrectionLevel.l);
    final matrix = qr.matrix!;
    const quietZone = 4;
    const scale = 6;
    final side = (matrix.width + quietZone * 2) * scale;
    final argb = Int32List(side * side);

    const white = 0xFFFFFFFF;
    const black = 0xFF000000;
    argb.fillRange(0, argb.length, white);

    for (int my = 0; my < matrix.height; my++) {
      for (int mx = 0; mx < matrix.width; mx++) {
        if (matrix.get(mx, my) == 1) {
          for (int dy = 0; dy < scale; dy++) {
            final py = (my + quietZone) * scale + dy;
            for (int dx = 0; dx < scale; dx++) {
              final px = (mx + quietZone) * scale + dx;
              argb[py * side + px] = black;
            }
          }
        }
      }
    }

    expect(QrDecodeService.decodeQrFromArgb(argb, side, side), payload);

    // Pack into Y plane with extra row stride padding (bytesPerRow = side + 32)
    final bytesPerRow = side + 32;
    final yPlane = Uint8List(bytesPerRow * side);
    for (int y = 0; y < side; y++) {
      for (int x = 0; x < side; x++) {
        final isDark = (argb[y * side + x] & 0xFF) < 128;
        yPlane[y * bytesPerRow + x] = isDark ? 16 : 235;
      }
    }
    expect(
      QrDecodeService.decodeQrFromYuvPlane(
        yBytes: yPlane,
        width: side,
        height: side,
        bytesPerRow: bytesPerRow,
      ),
      payload,
    );
  });

  test('FileStorageService preserves extensions, tracks originals, and cleans caches', () async {
    expect(FileStorageService.resolveImageExtension('/tmp/pic.PNG'), '.png');
    expect(FileStorageService.resolveImageExtension('/tmp/pic.webp'), '.webp');
    expect(FileStorageService.resolveImageExtension('/tmp/noext'), '.jpg');

    final srcPng = File('${tempDir.path}/src.png')..writeAsBytesSync([1, 2, 3, 4]);
    final srcWebp = File('${tempDir.path}/src.webp')..writeAsBytesSync([5, 6, 7, 8, 9]);
    final savedPng = await FileStorageService.copyToPhotosStorage(srcPng);
    final savedWebp = await FileStorageService.copyToPhotosStorage(srcWebp, preferredName: 'photo.webp');
    final savedOrig = await FileStorageService.copyToPhotoOriginalsStorage(srcPng);
    expect(savedPng.path, endsWith('.png'));
    expect(savedWebp.path, endsWith('.webp'));
    expect(savedOrig.path, contains(FileStorageService.photoOriginalsDirName));

    final backupFile = File('${tempDir.path}/小华实施_完整备份_20261227_120000.zip')..writeAsBytesSync([1, 2]);
    final summary = await FileStorageService.computeSummary();
    expect(summary.photoFiles, 2);
    expect(summary.originalPhotoFiles, 1);
    expect(summary.originalPhotoBytes, 4);
    expect(summary.exportFiles, 1);

    final deletedOrig = await FileStorageService.clearPhotoOriginals();
    expect(deletedOrig, 1);
    expect(await savedOrig.exists(), isFalse);
    expect(await savedPng.exists(), isTrue);

    final deletedExports = await FileStorageService.clearTemporaryExports();
    expect(deletedExports, 1);
    expect(await backupFile.exists(), isFalse);
  });

  testWidgets('LanScreen Devices tab renders 扫码连接 button', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final st = AppState();
    addTearDown(st.dispose);
    await tester.pumpWidget(
      MaterialApp(home: LanScreen(appState: st, initialTab: 1)),
    );
    await tester.pump();
    expect(find.text('扫码连接'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('PhotoArchiveTab tree view supports multi-select via tree_thumb_<id>', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final st = AppState();
    addTearDown(st.dispose);
    st.addTagValue(0, 'A区');
    final p1 = st.addPhoto();
    final p2 = st.addPhoto();

    await tester.pumpWidget(
      MaterialApp(home: PhotoModuleScreen(appState: st, initialTab: 1)),
    );
    await tester.tap(find.text('目录'));
    await tester.pump();

    expect(find.byKey(ValueKey('tree_thumb_${p1.id}')), findsOneWidget);
    expect(find.byKey(ValueKey('tree_thumb_${p2.id}')), findsOneWidget);

    await tester.tap(find.text('多选'));
    await tester.pump();
    expect(find.text('已选 0 张'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('tree_thumb_${p1.id}')));
    await tester.pump();
    expect(find.text('已选 1 张'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('tree_thumb_${p2.id}')));
    await tester.pump();
    expect(find.text('已选 2 张'), findsOneWidget);
  });

  testWidgets('PhotoCameraTab bottom-left watermark opens quick project switcher sheet', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final st = AppState();
    addTearDown(st.dispose);
    st.addProject('项目二');

    await tester.pumpWidget(
      MaterialApp(home: PhotoModuleScreen(appState: st, initialTab: 0)),
    );
    await tester.pump();

    final switcher = find.byKey(const ValueKey('watermark_project_switcher'));
    expect(switcher, findsOneWidget);
    await tester.tap(switcher);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('快速切换当前项目'), findsOneWidget);
    expect(find.text('默认项目'), findsOneWidget);
  });
}
