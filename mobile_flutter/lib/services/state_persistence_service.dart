import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Atomic JSON file persistence with seamless migration from legacy SharedPreferences.
/// Falls back to SharedPreferences automatically when `path_provider` is unavailable (e.g. unit tests).
class StatePersistenceService {
  static const String legacyStorageKey = 'fieldkit_state_v2';
  static const String stateFileName = 'fieldkit_state.json';
  static int _tmpSeq = 0;

  Future<File?> _resolveStateFile() async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      return File('${docs.path}/$stateFileName');
    } on MissingPluginException {
      return null;
    } on UnsupportedError {
      return null;
    }
  }

  Future<String?> readRawState() async {
    final file = await _resolveStateFile();
    if (file != null) {
      if (await file.exists()) {
        final content = await file.readAsString();
        if (content.trim().isNotEmpty) {
          return content;
        }
      }
      // One-time migration from legacy SharedPreferences key
      final prefs = await SharedPreferences.getInstance();
      final legacy = prefs.getString(legacyStorageKey);
      if (legacy != null && legacy.trim().isNotEmpty) {
        await _writeFileAtomic(file, legacy);
        return legacy;
      }
      return null;
    }

    final prefs = await SharedPreferences.getInstance();
    final legacy = prefs.getString(legacyStorageKey);
    return (legacy != null && legacy.trim().isNotEmpty) ? legacy : null;
  }

  Future<void> writeRawState(String payload) async {
    final file = await _resolveStateFile();
    if (file != null) {
      await _writeFileAtomic(file, payload);
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(legacyStorageKey, payload);
  }

  Future<void> _writeFileAtomic(File target, String content) async {
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.${DateTime.now().microsecondsSinceEpoch}.${++_tmpSeq}.tmp');
    try {
      await tmp.writeAsString(content, flush: true);
      await tmp.rename(target.path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }
}
