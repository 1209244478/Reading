package com.wrz.reading_flutter

import android.content.Context
import android.net.Uri
import android.view.Surface
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackGroup
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.exoplayer.ExoPlayer
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicInteger

/// ExoPlayer 实例管理：每个 Dart 控制器对应一个 playerId，
/// 通过 Flutter Texture 渲染画面，MethodChannel 暴露控制与状态查询。
///
/// 关键：SAF 的 content:// URI 可直接交给 ExoPlayer，无需复制到缓存。
class ExoPlayerChannel(
    private val context: Context,
    flutterEngine: FlutterEngine,
) {
    private val channel = MethodChannel(
        flutterEngine.dartExecutor.binaryMessenger,
        CHANNEL,
    )
    private val textureRegistry = flutterEngine.renderer
    private val nextId = AtomicInteger(1)
    private val instances = mutableMapOf<Int, Instance>()

    private class Instance(
        val player: ExoPlayer,
        val surface: Surface,
        val textureEntry: io.flutter.view.TextureRegistry.SurfaceTextureEntry,
        var error: String? = null,
        var audioDisabled: Boolean = false,
    )

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "create" -> create(call, result)
                    "getState" -> getState(call, result)
                    "play" -> control(call, result) { it.play() }
                    "pause" -> control(call, result) { it.pause() }
                    "playOrPause" -> control(call, result) {
                        if (it.isPlaying) it.pause() else it.play()
                    }
                    "seek" -> seek(call, result)
                    "setRate" -> setRate(call, result)
                    "selectAudioTrack" -> selectAudioTrack(call, result)
                    "dispose" -> dispose(call, result)
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("EXO_ERROR", e.message, null)
            }
        }
    }

    private fun create(call: MethodCall, result: MethodChannel.Result) {
        val source = call.argument<String>("source")
        if (source.isNullOrBlank()) {
            result.error("EXO_ARGUMENT", "媒体地址为空", null)
            return
        }
        val isNetwork = call.argument<Boolean>("isNetwork") ?: false
        val initialMs = (call.argument<Number>("initialPositionMs")?.toLong() ?: 0L)

        val player = ExoPlayer.Builder(context).build()
        val entry = textureRegistry.createSurfaceTexture()
        val surface = Surface(entry.surfaceTexture())
        player.setVideoSurface(surface)
        player.setMediaItem(MediaItem.fromUri(Uri.parse(source)))
        player.playWhenReady = true
        player.prepare()
        if (initialMs > 0) player.seekTo(initialMs)

        val id = nextId.getAndIncrement()
        val instance = Instance(player, surface, entry)
        instances[id] = instance
        player.addListener(object : Player.Listener {
            override fun onPlayerError(error: PlaybackException) {
                instance.error = error.message ?: "播放失败"
            }
        })

        result.success(
            mapOf(
                "playerId" to id,
                "textureId" to entry.id(),
            )
        )
    }

    private fun instanceOf(call: MethodCall): Instance? {
        val id = call.argument<Int>("playerId") ?: return null
        return instances[id]
    }

    private fun control(
        call: MethodCall,
        result: MethodChannel.Result,
        action: (ExoPlayer) -> Unit,
    ) {
        val instance = instanceOf(call)
        if (instance == null) {
            result.success(null)
            return
        }
        action(instance.player)
        result.success(null)
    }

    private fun seek(call: MethodCall, result: MethodChannel.Result) {
        val instance = instanceOf(call)
        if (instance == null) {
            result.success(null)
            return
        }
        val ms = (call.argument<Number>("positionMs")?.toLong() ?: 0L)
        instance.player.seekTo(ms)
        result.success(null)
    }

    private fun setRate(call: MethodCall, result: MethodChannel.Result) {
        val instance = instanceOf(call)
        if (instance == null) {
            result.success(null)
            return
        }
        val rate = (call.argument<Number>("rate")?.toFloat() ?: 1f).coerceIn(0.1f, 4f)
        instance.player.setPlaybackSpeed(rate)
        result.success(null)
    }

    private fun selectAudioTrack(call: MethodCall, result: MethodChannel.Result) {
        val instance = instanceOf(call)
        if (instance == null) {
            result.success(null)
            return
        }
        val trackId = call.argument<String>("id") ?: "auto"
        val params = instance.player.trackSelectionParameters
        if (trackId == "no") {
            instance.audioDisabled = true
            instance.player.trackSelectionParameters = params
                .buildUpon()
                .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, true)
                .build()
        } else if (trackId == "auto") {
            instance.audioDisabled = false
            instance.player.trackSelectionParameters = params
                .buildUpon()
                .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
                .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, false)
                .build()
        } else {
            val pair = findAudioTrack(instance.player, trackId)
            if (pair != null) {
                instance.audioDisabled = false
                instance.player.trackSelectionParameters = params
                    .buildUpon()
                    .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
                    .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, false)
                    .setOverrideForType(
                        TrackSelectionOverride(pair.first, pair.second)
                    )
                    .build()
            }
        }
        result.success(null)
    }

    /// trackId 形如 "g{groupIndex}t{trackIndex}"， Each audio track gets a stable id.
    private fun findAudioTrack(
        player: ExoPlayer,
        trackId: String,
    ): Pair<TrackGroup, Int>? {
        val groupIndex: Int
        val trackIndex: Int
        try {
            val body = trackId.removePrefix("g")
            val parts = body.split("t")
            groupIndex = parts[0].toInt()
            trackIndex = parts[1].toInt()
        } catch (_: Exception) {
            return null
        }
        var audioGroupIdx = -1
        player.currentTracks.groups.forEachIndexed { idx, group ->
            if (group.type == C.TRACK_TYPE_AUDIO) {
                audioGroupIdx++
                if (audioGroupIdx == groupIndex && trackIndex < group.length) {
                    return Pair(group.mediaTrackGroup, trackIndex)
                }
            }
        }
        return null
    }

    private fun getState(call: MethodCall, result: MethodChannel.Result) {
        val instance = instanceOf(call)
        if (instance == null) {
            result.success(null)
            return
        }
        val player = instance.player
        val tracks = audioTracks(instance)
        // 视频真实宽高 + 旋转角：Dart 侧据此算出显示宽高比，避免画面被拉伸变形。
        // Format.NO_VALUE = -1 表示未知（如纯音频 / 尚未就绪），上报 0 让 Dart 侧回退铺满。
        val videoFormat = player.videoFormat
        val rawWidth = videoFormat?.width ?: Format.NO_VALUE
        val rawHeight = videoFormat?.height ?: Format.NO_VALUE
        val rotation = videoFormat?.rotationDegrees ?: 0
        result.success(
            mapOf(
                "positionMs" to player.currentPosition,
                "durationMs" to if (player.duration == C.TIME_UNSET) 0L else player.duration,
                "playing" to player.isPlaying,
                "initialized" to (player.playbackState != Player.STATE_IDLE),
                "error" to instance.error,
                "speed" to player.playbackParameters.speed.toDouble(),
                "audioTracks" to tracks.first,
                "currentAudioTrackId" to tracks.second,
                "videoWidth" to if (rawWidth > 0) rawWidth else 0,
                "videoHeight" to if (rawHeight > 0) rawHeight else 0,
                "rotationDegrees" to rotation,
            )
        )
    }

    /// 返回 (音轨列表, 当前音轨 id)。当前选择通过 isTrackSelected 判定。
    private fun audioTracks(instance: Instance): Pair<List<Map<String, Any>>, String> {
        val player = instance.player
        val tracks = mutableListOf<Map<String, Any>>()
        var current = "auto"
        var audioGroupIdx = -1
        player.currentTracks.groups.forEachIndexed { _, group ->
            if (group.type != C.TRACK_TYPE_AUDIO) return@forEachIndexed
            audioGroupIdx++
            for (i in 0 until group.length) {
                val format: Format = group.getTrackFormat(i)
                val id = "g${audioGroupIdx}t$i"
                tracks.add(
                    mapOf(
                        "id" to id,
                        "title" to (format.label ?: ""),
                        "language" to (format.language ?: ""),
                        "channels" to format.channelCount.toString(),
                    )
                )
                if (group.isTrackSelected(i)) current = id
            }
        }
        if (instance.audioDisabled) current = "no"
        // 有实质音轨时才补 auto / no 选项，供用户自动选择或关闭声音。
        if (tracks.isNotEmpty()) {
            tracks.add(0, mapOf("id" to "no", "title" to "关闭声音"))
            tracks.add(0, mapOf("id" to "auto", "title" to "自动选择"))
        }
        return Pair(tracks, current)
    }

    private fun dispose(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<Int>("playerId") ?: run {
            result.success(null)
            return
        }
        val instance = instances.remove(id)
        if (instance != null) {
            try {
                instance.player.stop()
                instance.player.release()
            } catch (_: Exception) {
            }
            instance.surface.release()
            instance.textureEntry.release()
        }
        result.success(null)
    }

    companion object {
        private const val CHANNEL = "com.wrz.reading_flutter/player"
    }
}
