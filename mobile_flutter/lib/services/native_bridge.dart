import 'package:flutter/services.dart';

/// Thin Dart wrapper over Android's native `com.fieldkit.toolbox/native` MethodChannel.
class NativeBridge {
  static const MethodChannel _channel = MethodChannel('com.fieldkit.toolbox/native');

  /// Acquires `WifiManager.MulticastLock` on Android so UDP broadcast/beacons are not filtered.
  static Future<bool> acquireMulticastLock() async {
    try {
      final res = await _channel.invokeMethod<bool>('acquireMulticastLock');
      return res == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Releases the previously acquired `WifiManager.MulticastLock`.
  static Future<void> releaseMulticastLock() async {
    try {
      await _channel.invokeMethod<bool>('releaseMulticastLock');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    } catch (_) {
      return;
    }
  }

  /// Opens a local file using Android `FileProvider` + `Intent.ACTION_VIEW`.
  /// Returns false if unavailable (e.g. non-Android, unit test, or no viewer app installed).
  static Future<bool> openFile(String path, {String? mimeType}) async {
    try {
      final res = await _channel.invokeMethod<bool>(
        'openFile',
        <String, dynamic>{
          'path': path,
          if (mimeType != null && mimeType.isNotEmpty) 'mimeType': mimeType,
        },
      );
      return res == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }
}
