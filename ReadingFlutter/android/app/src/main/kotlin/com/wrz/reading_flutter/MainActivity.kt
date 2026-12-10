package com.wrz.reading_flutter

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.database.Cursor
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.Surface
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.FileOutputStream
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null
    private var safResult: MethodChannel.Result? = null
    private var exoPlayerChannel: ExoPlayerChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 视频播放：ExoPlayer 直接读取 content:// SAF URI，无需复制到缓存。
        exoPlayerChannel = ExoPlayerChannel(this, flutterEngine)
        // 屏幕旋转角：供横屏导航停靠到充电口侧。返回角度 0/90/180/270。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DISPLAY_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "getRotation") {
                    val rotation = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        display?.rotation ?: Surface.ROTATION_0
                    } else {
                        @Suppress("DEPRECATION")
                        windowManager.defaultDisplay.rotation
                    }
                    val degrees = when (rotation) {
                        Surface.ROTATION_90 -> 90
                        Surface.ROTATION_180 -> 180
                        Surface.ROTATION_270 -> 270
                        else -> 0
                    }
                    result.success(degrees)
                } else {
                    result.notImplemented()
                }
            }
        // Android SAF：只保存 content:// URI 并持久化授权，导入时不复制文件。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SAF_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pick" -> pickSafFiles(result)
                    "copyToCache" -> copySafToCache(call, result)
                    else -> result.notImplemented()
                }
            }
        // 视频封面：从 SAF URI 或本地路径截一帧并读取时长。
        // MediaMetadataRetriever 是重量级操作，放到固定线程池执行，
        // 避免阻塞平台主线程；多线程让批量导入的多个视频能并行截帧。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, COVER_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "videoThumbnail") {
                    coverExecutor.execute { videoThumbnail(call, result) }
                } else {
                    result.notImplemented()
                }
            }
        // 视频播放页：左侧滑亮度（当前窗口）、右侧滑媒体音量。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PLAYER_SETTINGS_CHANNEL)
            .setMethodCallHandler { call, result ->
                playerSettings(call, result)
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "acquire" -> {
                        try {
                            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                            val lock = wifi?.createMulticastLock("reading_dlna_receiver")
                            lock?.setReferenceCounted(true)
                            lock?.acquire()
                            multicastLock = lock
                            result.success(lock?.isHeld == true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "release" -> {
                        try {
                            if (multicastLock?.isHeld == true) multicastLock?.release()
                            multicastLock = null
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun pickSafFiles(result: MethodChannel.Result) {
        if (safResult != null) {
            result.error("SAF_BUSY", "文件选择器已打开", null)
            return
        }
        safResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        try {
            startActivityForResult(intent, SAF_PICK_REQUEST)
        } catch (e: Exception) {
            safResult = null
            result.error("SAF_PICK_FAILED", e.message, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != SAF_PICK_REQUEST) return
        val pending = safResult ?: return
        safResult = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            pending.success(emptyList<Map<String, Any>>())
            return
        }
        val uris = mutableListOf<Uri>()
        data.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri)
        } ?: data.data?.let { uris.add(it) }

        val picked = uris.map { uri ->
            // 必须显式传 READ 标志：结果 Intent 的 flags 不一定带 PERSISTABLE 位，
            // 用 data.flags and mask 会导致 takePersistableUriPermission 静默失败，
            // 重启后读取就报 Permission Denial。
            var persisted = false
            try {
                contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION
                )
                persisted = contentResolver.persistedUriPermissions.any {
                    it.uri == uri && it.isReadPermission
                }
            } catch (e: Exception) {
                android.util.Log.w(
                    "SafStorage",
                    "persist permission failed for $uri: ${e.message}"
                )
            }
            mapOf(
                "uri" to uri.toString(),
                "name" to queryDisplayName(uri),
                "size" to querySize(uri),
                "persisted" to persisted
            )
        }
        pending.success(picked)
    }

    private fun queryDisplayName(uri: Uri): String {
        val cursor: Cursor? = contentResolver.query(uri, null, null, null, null)
        cursor?.use {
            val idx = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (idx >= 0 && it.moveToFirst()) return it.getString(idx)
        }
        return uri.lastPathSegment ?: "unnamed"
    }

    private fun querySize(uri: Uri): Long {
        val cursor: Cursor? = contentResolver.query(uri, null, null, null, null)
        cursor?.use {
            val idx = it.getColumnIndex(OpenableColumns.SIZE)
            if (idx >= 0 && it.moveToFirst() && !it.isNull(idx)) {
                return it.getLong(idx)
            }
        }
        return 0L
    }

    private val safExecutor = Executors.newSingleThreadExecutor()
    // 视频封面截帧线程池：批量导入时多个视频并行截帧，且不阻塞主线程。
    private val coverExecutor = Executors.newFixedThreadPool(4)

    private fun copySafToCache(call: MethodCall, result: MethodChannel.Result) {
        val uriText = call.argument<String>("uri")
        val dest = call.argument<String>("dest")
        if (uriText == null || dest == null) {
            result.error("SAF_ARGUMENT", "缺少 uri 或 dest", null)
            return
        }
        // 大视频复制可能耗时数秒，放到后台线程；MethodChannel 默认在主线程执行，
        // 在这里同步复制会卡住 Flutter UI，表现为进播放页几秒掉帧。
        safExecutor.execute {
            try {
                val input = contentResolver.openInputStream(Uri.parse(uriText))
                    ?: throw java.io.IOException("无法读取该文件，授权可能已失效")
                input.use { ins ->
                    FileOutputStream(dest).use { out -> ins.copyTo(out) }
                }
                runOnUiThread { result.success(dest) }
            } catch (e: Exception) {
                runOnUiThread { result.error("SAF_READ_FAILED", e.message, null) }
            }
        }
    }

    private fun playerSettings(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getBrightness" -> {
                try {
                    val attr = window.attributes
                    val value = if (attr.screenBrightness >= 0f) {
                        attr.screenBrightness
                    } else {
                        val system = Settings.System.getInt(
                            contentResolver, Settings.System.SCREEN_BRIGHTNESS, 128
                        )
                        (system / 255f).coerceIn(0.05f, 1f)
                    }
                    result.success(value.toDouble())
                } catch (e: Exception) {
                    result.success(0.5)
                }
            }
            "setBrightness" -> {
                val value = call.argument<Double>("value") ?: 0.5
                try {
                    val attrs = window.attributes
                    attrs.screenBrightness = value.toFloat().coerceIn(0.05f, 1f)
                    window.attributes = attrs
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            }
            "getVolume" -> {
                try {
                    val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                    val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                    val current = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
                    result.success(if (max > 0) current * 100 / max else 0)
                } catch (e: Exception) {
                    result.success(null)
                }
            }
            "setVolume" -> {
                val value = call.argument<Int>("value") ?: 50
                try {
                    val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                    val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                    val target = (value * max / 100).coerceIn(0, max)
                    audio.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun videoThumbnail(call: MethodCall, result: MethodChannel.Result) {
        val source = call.argument<String>("source")
        val dest = call.argument<String>("dest")
        if (source == null || dest == null) {
            result.success(null)
            return
        }
        val retriever = MediaMetadataRetriever()
        try {
            if (source.startsWith("content://")) {
                retriever.setDataSource(this, Uri.parse(source))
            } else {
                retriever.setDataSource(source)
            }
            val duration = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
            // 第 1 秒的帧通常比首帧更有内容；失败时退回任意帧。
            val frame = try {
                retriever.getFrameAtTime(1_000_000L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
            } catch (_: Exception) {
                null
            } ?: retriever.getFrameAtTime(-1L)
            if (frame == null) {
                result.success(null)
                return
            }
            FileOutputStream(dest).use { out ->
                frame.compress(Bitmap.CompressFormat.JPEG, 85, out)
            }
            result.success(mapOf("path" to dest, "duration" to duration))
        } catch (e: Exception) {
            android.util.Log.w("CoverService", "video thumbnail failed: ${e.message}")
            result.success(null)
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        try {
            if (multicastLock?.isHeld == true) multicastLock?.release()
            multicastLock = null
        } catch (_: Exception) {
        }
        super.cleanUpFlutterEngine(flutterEngine)
    }

    companion object {
        private const val CHANNEL = "com.wrz.reading_flutter/multicast"
        private const val DISPLAY_CHANNEL = "com.wrz.reading_flutter/display"
        private const val SAF_CHANNEL = "com.wrz.reading_flutter/saf"
        private const val COVER_CHANNEL = "com.wrz.reading_flutter/cover"
        private const val PLAYER_SETTINGS_CHANNEL = "com.wrz.reading_flutter/player_settings"
        private const val SAF_PICK_REQUEST = 9137
    }
}
