import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../bridge/core_facade.dart';
import '../reader/media_player_page.dart';
import '../reader/player_controller.dart';

enum CastMediaKind { video, image, unsupported }

/// 接收媒体的类型与标题推导，纯逻辑便于单测。
class ReceiveMedia {
  static const videoExtensions = {
    'mp4',
    'mkv',
    'avi',
    'mov',
    'webm',
    'flv',
    'ts',
    'm4v',
  };
  static const imageExtensions = {
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'bmp',
    'heic',
    'avif',
  };

  static String extensionOf(String uri) {
    final path = Uri.tryParse(uri)?.path ?? uri;
    final i = path.lastIndexOf('.');
    return i < 0 || i == path.length - 1
        ? ''
        : path.substring(i + 1).toLowerCase();
  }

  static CastMediaKind kindOf(String uri) {
    final ext = extensionOf(uri);
    if (videoExtensions.contains(ext)) return CastMediaKind.video;
    if (imageExtensions.contains(ext)) return CastMediaKind.image;
    // WrzCast / DLNA 发送端的本地流地址常常没有扩展名，按视频处理。
    final lower = uri.toLowerCase();
    if (ext.isEmpty &&
        (lower.startsWith('http://') || lower.startsWith('https://'))) {
      return CastMediaKind.video;
    }
    return CastMediaKind.unsupported;
  }

  static String titleOf(String uri) {
    final path = Uri.tryParse(uri)?.path ?? uri;
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return '接收到的媒体';
    try {
      return Uri.decodeComponent(segments.last);
    } catch (_) {
      return segments.last;
    }
  }
}

/// WrzCast / DLNA 接收播放器：收到 load 后全屏展示媒体，并把播放进度回写给内核；
/// 退出时先停止内核媒体状态再释放播放器，避免叉号退出后音频仍在后台播放。
class ReceivePlayerPage extends ConsumerStatefulWidget {
  const ReceivePlayerPage({
    super.key,
    required this.uri,
    required this.title,
    this.initialPositionMs = 0,
  });

  final String uri;
  final String title;
  final int initialPositionMs;

  @override
  ConsumerState<ReceivePlayerPage> createState() => _ReceivePlayerPageState();
}

class _ReceivePlayerPageState extends ConsumerState<ReceivePlayerPage> {
  late String _uri;
  late int _initialPositionMs;
  PlayerController? _player;
  Timer? _timer;
  String? _error;
  bool _isImage = false;
  String _state = 'TRANSITIONING';
  bool _exiting = false;

  /// 本地双击/滑动跳转后的保护期：这段时间内忽略远端进度回写，
  /// 否则内核里尚未更新的旧位置会立刻把播放拽回跳转前。
  DateTime? _localSeekAt;
  static const _localSeekGuard = Duration(seconds: 3);

  @override
  void initState() {
    super.initState();
    _uri = widget.uri;
    _initialPositionMs = widget.initialPositionMs;
    _isImage = ReceiveMedia.kindOf(_uri) == CastMediaKind.image;
    if (ReceiveMedia.kindOf(_uri) == CastMediaKind.unsupported) {
      _error = '接收端暂不支持该格式：${ReceiveMedia.extensionOf(_uri)}';
    }
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void _tick() {
    if (!mounted || _exiting) return;
    final info = ref.read(coreProvider).castReceiverInfo();
    if (info == null) return;

    final uri = info['uri'] as String? ?? '';
    if (uri.isEmpty) {
      // 发送端明确停止，关闭接收页面。
      _stopAndPop();
      return;
    }
    final position = (info['position_ms'] as num?)?.toInt() ?? 0;
    if (uri != _uri) {
      _uri = uri;
      _initialPositionMs = position;
      final kind = ReceiveMedia.kindOf(uri);
      setState(() {
        _error = kind == CastMediaKind.unsupported
            ? '接收端暂不支持该格式：${ReceiveMedia.extensionOf(uri)}'
            : null;
        _isImage = kind == CastMediaKind.image;
      });
      return;
    }

    final state = info['state'] as String? ?? 'TRANSITIONING';
    if (state != _state && mounted) setState(() => _state = state);

    final player = _player;
    if (player == null || _isImage) return;
    final playing = player.playing;
    if (state == 'PLAYING' && !playing) {
      unawaited(player.play());
    } else if ((state == 'PAUSED_PLAYBACK' || state == 'STOPPED') && playing) {
      unawaited(player.pause());
    }
    // 本地跳转保护期内，不按远端位置纠偏；同时把新位置立即回写内核，
    // 让发送端看到的是跳转后的进度。
    final guardUntil = _localSeekAt?.add(_localSeekGuard);
    if (guardUntil != null && DateTime.now().isBefore(guardUntil)) return;
    if ((position - player.position.inMilliseconds).abs() > 1500) {
      unawaited(player.seek(Duration(milliseconds: position)));
    }
  }

  /// 用户本地跳转：记录保护期并立刻把新位置同步给内核/发送端。
  void _onLocalSeek(Duration position) {
    _localSeekAt = DateTime.now();
    ref.read(coreProvider).castReceiverProgress(
          positionMs: position.inMilliseconds,
          durationMs: _player?.duration.inMilliseconds ?? 0,
          playing: _player?.playing ?? true,
        );
  }

  /// 本地关闭：先清空内核媒体状态，使接收设置页不会再次拉起播放器。
  Future<void> _stopMedia() async {
    ref.read(coreProvider).castReceiverStopMedia();
  }

  void _stopAndPop() {
    if (_exiting) return;
    _exiting = true;
    _timer?.cancel();
    unawaited(_stopMedia());
    if (mounted) context.pop();
  }

  @override
  void dispose() {
    _exiting = true;
    _timer?.cancel();
    unawaited(_stopMedia());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                ),
                const SizedBox(height: 16),
                FilledButton(onPressed: _stopAndPop, child: const Text('关闭')),
              ],
            ),
          ),
        ),
      );
    }

    if (_isImage) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            Image.network(
              _uri,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => const Center(
                child: Text('图片加载失败', style: TextStyle(color: Colors.white)),
              ),
            ),
            Positioned(
              top: MediaQuery.of(context).padding.top + 8,
              right: 12,
              child: IconButton(
                tooltip: '退出接收',
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: _stopAndPop,
              ),
            ),
          ],
        ),
      );
    }

    return MediaPlayerPage(
      // URI 变化时强制重建播放器，避免复用旧解码器。
      key: ValueKey(_uri),
      source: _uri,
      title: widget.title,
      isNetwork: true,
      initialPosition: Duration(milliseconds: _initialPositionMs),
      statusLabel: _state,
      onPlayerReady: (player) => _player = player,
      onProgress: (position, duration, playing) {
        ref.read(coreProvider).castReceiverProgress(
              positionMs: position.inMilliseconds,
              durationMs: duration.inMilliseconds,
              playing: playing,
            );
      },
      onLocalSeek: _onLocalSeek,
      onBeforeExit: (_) => _stopMedia(),
      leadingActions: [
        IconButton(
          tooltip: '退出接收',
          icon: const Icon(Icons.close, color: Colors.white),
          onPressed: _stopAndPop,
        ),
      ],
    );
  }
}
