package com.fieldkit.toolbox.fieldkit_toolbox

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val channelName = "com.fieldkit.toolbox/native"
    private var multicastLock: WifiManager.MulticastLock? = null
    private var multicastRefCount = 0

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "acquireMulticastLock" -> {
                        try {
                            acquireMulticastLock()
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }

                    "releaseMulticastLock" -> {
                        try {
                            releaseMulticastLock()
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }

                    "openFile" -> {
                        val path = call.argument<String>("path")
                        val mimeArg = call.argument<String>("mimeType")
                        if (path.isNullOrBlank()) {
                            result.success(false)
                        } else {
                            result.success(openLocalFile(path, mimeArg))
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun acquireMulticastLock() {
        synchronized(this) {
            if (multicastRefCount == 0) {
                val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                if (wifiManager != null) {
                    val lock = multicastLock ?: wifiManager.createMulticastLock("fieldkit_lan").apply {
                        setReferenceCounted(false)
                    }
                    if (!lock.isHeld) {
                        lock.acquire()
                    }
                    multicastLock = lock
                }
            }
            multicastRefCount++
        }
    }

    private fun releaseMulticastLock() {
        synchronized(this) {
            if (multicastRefCount > 0) {
                multicastRefCount--
            }
            if (multicastRefCount == 0) {
                forceReleaseMulticastLock()
            }
        }
    }

    private fun forceReleaseMulticastLock() {
        try {
            val lock = multicastLock
            if (lock != null && lock.isHeld) {
                lock.release()
            }
        } catch (_: Exception) {
        }
        multicastLock = null
        multicastRefCount = 0
    }

    private fun openLocalFile(path: String, mimeArg: String?): Boolean {
        val file = File(path)
        if (!file.exists() || !file.isFile) {
            return false
        }
        val authority = "$packageName.fieldkit.fileprovider"
        val uri = try {
            FileProvider.getUriForFile(this, authority, file)
        } catch (_: IllegalArgumentException) {
            // Flutter's app_flutter/ directory is outside <files-path>; stage a copy in cacheDir.
            try {
                val openCacheDir = File(cacheDir, "fieldkit_open")
                if (!openCacheDir.exists()) {
                    openCacheDir.mkdirs()
                }
                val cutoff = System.currentTimeMillis() - 86_400_000L
                openCacheDir.listFiles()?.forEach { entry ->
                    if (entry.isFile && entry.lastModified() < cutoff) {
                        try {
                            entry.delete()
                        } catch (_: Exception) {
                        }
                    }
                }
                val staged = File(openCacheDir, file.name)
                if (!staged.canonicalPath.startsWith(openCacheDir.canonicalPath)) {
                    return false
                }
                file.copyTo(staged, overwrite = true)
                FileProvider.getUriForFile(this, authority, staged)
            } catch (_: Exception) {
                return false
            }
        } catch (_: Exception) {
            return false
        }
        val resolvedMime = when {
            !mimeArg.isNullOrBlank() -> mimeArg
            else -> {
                val ext = file.extension.lowercase()
                MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: when (ext) {
                    "pdf" -> "application/pdf"
                    "zip" -> "application/zip"
                    "jpg", "jpeg" -> "image/jpeg"
                    "png" -> "image/png"
                    "webp" -> "image/webp"
                    "json" -> "application/json"
                    "csv" -> "text/csv"
                    "md", "txt", "log", "yaml", "yml", "conf", "ini" -> "text/plain"
                    else -> "*/*"
                }
            }
        }
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, resolvedMime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return try {
            startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    override fun onDestroy() {
        synchronized(this) {
            forceReleaseMulticastLock()
        }
        super.onDestroy()
    }
}
