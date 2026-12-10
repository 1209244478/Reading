import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 由视频原始宽高 + 旋转角算出「显示方向」的宽高比。
///
/// - width/height <= 0（纯音频 / 尚未就绪）返回 null，UI 回退铺满。
/// - 旋转 90/270 时交换宽高（这是视频自带的旋转元数据，不是屏幕旋转）。
/// 抽成纯函数便于单测覆盖竖屏 / 电影宽银幕 / 旋转视频。
double? computeVideoAspectRatio(int width, int height, int rotationDegrees) {
  if (width <= 0 || height <= 0) return null;
  final rotated = rotationDegrees % 180 != 0;
  final w = rotated ? height : width;
  final h = rotated ? width : height;
  if (h == 0) return null;
  return w / h;
}

/// 播放器音轨的 UI 描述，屏蔽底层内核（ExoPlayer）差异。
class AudioTrackInfo {
  const AudioTrackInfo({
    required this.id,
    this.title,
    this.language,
    this.channels,
  });

  final String id;
  final String? title;
  final String? language;
  final String? channels;

  String get label {
    final parts = <String>[];
    if (title != null && title!.isNotEmpty) parts.add(title!);
    if (language != null && language!.isNotEmpty) parts.add(language!);
    if (channels != null && channels!.isNotEmpty) parts.add(channels!);
    if (parts.isEmpty) parts.add('音轨 $id');
    return parts.join(' · ');
  }
}

/// 统一播放控制器：本地视频与投屏网络流共用。
///
/// 提供 [ChangeNotifier] 通知，UI 只需 addListener 后 setState，
/// 不再依赖任何具体内核的 Stream 类型。
abstract class PlayerController extends ChangeNotifier {
  /// Flutter Texture 的 id，用 Texture(textureId:) 渲染画面。
  int? get textureId;

  /// 视频显示宽高比（宽/高）。null 表示未知（UI 回退铺满）。
  double? get aspectRatio;

  Duration get position;
  Duration get duration;
  bool get playing;
  bool get initialized;
  String? get error;
  double get speed;

  List<AudioTrackInfo> get audioTracks;
  String? get currentAudioTrackId;

  Future<void> open(
    String source, {
    required bool isNetwork,
    Duration initialPosition = Duration.zero,
  });

  Future<void> play();
  Future<void> pause();
  Future<void> playOrPause();
  Future<void> seek(Duration position);
  Future<void> setRate(double rate);
  Future<void> selectAudioTrack(AudioTrackInfo track);

  @override
  Future<void> dispose();
}

/// 基于 Android ExoPlayer 的实现。
///
/// 原生侧为每个实例分配 playerId + textureId；Dart 侧每 200ms 轮询一次
/// 状态并在变化时通知，避免高频 MethodChannel 调用拖慢 UI。
class ExoPlayerController extends PlayerController {
  ExoPlayerController({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(_channelName);

  static const _channelName = 'com.wrz.reading_flutter/player';

  final MethodChannel _channel;

  int? _playerId;
  int? _textureId;
  double? _aspectRatio;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _playing = false;
  bool _initialized = false;
  String? _error;
  double _speed = 1.0;
  List<AudioTrackInfo> _audioTracks = const <AudioTrackInfo>[];
  String? _currentAudioTrackId;
  Timer? _pollTimer;
  bool _disposed = false;

  @override
  int? get textureId => _textureId;

  @override
  double? get aspectRatio => _aspectRatio;

  @override
  Duration get position => _position;

  @override
  Duration get duration => _duration;

  @override
  bool get playing => _playing;

  @override
  bool get initialized => _initialized;

  @override
  String? get error => _error;

  @override
  double get speed => _speed;

  @override
  List<AudioTrackInfo> get audioTracks => _audioTracks;

  @override
  String? get currentAudioTrackId => _currentAudioTrackId;

  @override
  Future<void> open(
    String source, {
    required bool isNetwork,
    Duration initialPosition = Duration.zero,
  }) async {
    if (source.trim().isEmpty) {
      _error = '媒体地址为空';
      notifyListeners();
      return;
    }
    // 切换片源时清掉上一个视频的比例，避免新视频未就绪前沿用旧宽高比。
    _aspectRatio = null;
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>('create', {
        'source': source,
        'isNetwork': isNetwork,
        'initialPositionMs': initialPosition.inMilliseconds,
      });
      _playerId = map?['playerId'] as int?;
      _textureId = map?['textureId'] as int?;
      if (_playerId == null) {
        throw StateError('ExoPlayer 创建失败');
      }
      await _poll();
      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
        unawaited(_poll());
      });
    } catch (e) {
      _error = '视频加载失败：$e';
      _initialized = false;
      notifyListeners();
    }
  }

  Future<void> _poll() async {
    final id = _playerId;
    if (id == null || _disposed) return;
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>('getState', {
        'playerId': id,
      });
      if (map == null || _disposed) return;
      final newPosition =
          Duration(milliseconds: (map['positionMs'] as num?)?.toInt() ?? 0);
      final newDuration =
          Duration(milliseconds: (map['durationMs'] as num?)?.toInt() ?? 0);
      final newPlaying = map['playing'] as bool? ?? false;
      final newInitialized = map['initialized'] as bool? ?? false;
      final newError = map['error'] as String?;
      final newSpeed = (map['speed'] as num?)?.toDouble() ?? 1.0;
      final rawTracks = (map['audioTracks'] as List?) ?? const [];
      final tracks = rawTracks
          .whereType<Map>()
          .map(
            (t) => AudioTrackInfo(
              id: t['id'] as String? ?? '',
              title: t['title'] as String?,
              language: t['language'] as String?,
              channels: t['channels'] as String?,
            ),
          )
          .toList();
      final newTrackId = map['currentAudioTrackId'] as String?;
      final newAspectRatio = computeVideoAspectRatio(
        (map['videoWidth'] as num?)?.toInt() ?? 0,
        (map['videoHeight'] as num?)?.toInt() ?? 0,
        (map['rotationDegrees'] as num?)?.toInt() ?? 0,
      );

      var changed = false;
      // 进度条 5fps 足够；小于 150ms 的抖动忽略，避免频繁 rebuild。
      if ((newPosition - _position).inMilliseconds.abs() >= 120) {
        _position = newPosition;
        changed = true;
      }
      if (newDuration != _duration) {
        _duration = newDuration;
        changed = true;
      }
      if (newPlaying != _playing) {
        _playing = newPlaying;
        changed = true;
      }
      if (newInitialized != _initialized) {
        _initialized = newInitialized;
        changed = true;
      }
      if (newError != _error) {
        _error = newError;
        changed = true;
      }
      if (newSpeed != _speed) {
        _speed = newSpeed;
        changed = true;
      }
      final oldAspect = _aspectRatio;
      final aspectChanged = (oldAspect == null) != (newAspectRatio == null) ||
          (oldAspect != null &&
              newAspectRatio != null &&
              (oldAspect - newAspectRatio).abs() > 0.001);
      if (aspectChanged) {
        _aspectRatio = newAspectRatio;
        changed = true;
      }
      if (newTrackId != _currentAudioTrackId ||
          _trackIds(tracks) != _trackIds(_audioTracks)) {
        _currentAudioTrackId = newTrackId;
        _audioTracks = tracks;
        changed = true;
      }
      if (changed) notifyListeners();
    } catch (_) {
      // 轮询失败不打断播放，下次继续。
    }
  }

  List<String> _trackIds(List<AudioTrackInfo> tracks) =>
      tracks.map((t) => t.id).toList();

  Future<void> _call(String method, [Map<String, dynamic>? args]) async {
    final id = _playerId;
    if (id == null || _disposed) return;
    try {
      await _channel.invokeMethod<void>(method, {
        'playerId': id,
        ...?args,
      });
    } catch (_) {
      // 控制指令失败不应崩溃 UI。
    }
  }

  @override
  Future<void> play() => _call('play');

  @override
  Future<void> pause() => _call('pause');

  @override
  Future<void> playOrPause() => _call('playOrPause');

  @override
  Future<void> seek(Duration position) =>
      _call('seek', {'positionMs': position.inMilliseconds});

  @override
  Future<void> setRate(double rate) => _call('setRate', {'rate': rate});

  @override
  Future<void> selectAudioTrack(AudioTrackInfo track) =>
      _call('selectAudioTrack', {'id': track.id});

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    // 先取出 playerId：_call() 会因 _disposed 提前返回，释放必须直连通道，
    // 否则原生 ExoPlayer 不会被 stop/release，退出页面后声音仍在播放。
    final id = _playerId;
    _pollTimer?.cancel();
    _disposed = true;
    if (id != null) {
      try {
        await _channel.invokeMethod<void>('dispose', {'playerId': id});
      } catch (_) {
        // 释放失败不应崩溃 UI；原生侧仍有机会在 Activity 销毁时兜底。
      }
    }
    super.dispose();
  }
}
