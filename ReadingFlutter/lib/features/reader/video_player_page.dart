import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_tokens.dart';
import '../../data/repositories.dart';
import '../../data/saf_storage.dart';
import '../cast/cast_receiver_service.dart';
import 'media_player_page.dart';
import 'player_controller.dart';

/// 本地视频播放器：手势 / 自动隐藏 / 音轨 / 锁屏由 [MediaPlayerPage] 统一提供，
/// 本页只负责进度持久化与投屏入口。
class VideoPlayerPage extends ConsumerStatefulWidget {
  const VideoPlayerPage({
    super.key,
    required this.path,
    required this.title,
    required this.comicId,
    this.initialPosition = 0,
    this.fileSize = 0,
  });

  final String path;
  final String title;
  final int comicId;
  final int initialPosition;
  final int fileSize;

  @override
  ConsumerState<VideoPlayerPage> createState() => _VideoPlayerPageState();
}

class _VideoPlayerPageState extends ConsumerState<VideoPlayerPage> {
  int _lastPositionMs = 0;
  int _lastDurationMs = 0;
  int _lastSavedMs = 0;
  bool _casting = false;

  /// 在进入时就保存 service / repository 引用：dispose 阶段 ref 可能已被回收，
  /// 通过 ref.read 拿不到同一实例，导致 resume 丢失、进度保存失败。
  late final CastReceiverService _receiver;
  late final LibraryRepository _repository;

  @override
  void initState() {
    super.initState();
    _repository = ref.read(libraryRepositoryProvider);
    // 本地播放期间挂起全局接收端，退出后由 dispose 恢复。
    _receiver = ref.read(castReceiverServiceProvider);
    unawaited(_receiver.suspend());
  }

  @override
  void dispose() {
    unawaited(_receiver.resume());
    super.dispose();
  }

  /// 视频进度统一用毫秒：read_progress = 当前位置，total = 总时长。
  /// 合集卡片据此显示 01:23/45:67，进度条也能正确反映播放位置。
  Future<void> _saveProgress(int positionMs, {int? durationMs}) async {
    final total = durationMs ?? _lastDurationMs;
    await _repository.updateProgress(
      widget.comicId,
      positionMs,
      videoPosition: positionMs,
      total: total > 0 ? total : null,
    );
    _lastSavedMs = positionMs;
  }

  Future<void> _openCast(PlayerController player) async {
    if (_casting) return;
    _casting = true;
    final positionMs = _lastPositionMs > 0
        ? _lastPositionMs
        : player.position.inMilliseconds;
    await _saveProgress(positionMs);
    if (!mounted) {
      _casting = false;
      return;
    }
    // Rust 投屏流服务用 File::open 读真实路径，打不开 SAF 的 content:// URI。
    // 本地播放仍保持零复制；只有投屏时才把媒体物化到缓存。
    var streamPath = widget.path;
    if (SafUri.isSaf(streamPath)) {
      try {
        streamPath = await ref.read(safStorageProvider).resolvePath(
              streamPath,
              name: widget.title,
              expectedSize: widget.fileSize,
            );
      } catch (e) {
        _casting = false;
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('准备投屏文件失败：$e')),
          );
        }
        return;
      }
    }
    if (!mounted) {
      _casting = false;
      return;
    }
    final casted = await context.push<bool>(
      '/cast/devices',
      extra: {
        'path': streamPath,
        'title': widget.title,
        'positionMs': positionMs,
      },
    );
    _casting = false;
    if (casted == true && mounted) {
      // 本地立即暂停，改由接收端播放，并停留在投屏控制页。
      await player.pause();
      if (mounted) context.push('/cast/control');
    }
  }

  @override
  Widget build(BuildContext context) {
    return MediaPlayerPage(
      source: widget.path,
      title: widget.title,
      isNetwork: false,
      initialPosition: Duration(milliseconds: widget.initialPosition),
      onProgress: (position, duration, playing) {
        _lastPositionMs = position.inMilliseconds;
        _lastDurationMs = duration.inMilliseconds;
        // 周期性落库，避免系统返回键直接 pop 时 dispose 阶段写库失败丢进度。
        if (playing && (_lastPositionMs - _lastSavedMs).abs() >= 5000) {
          unawaited(_saveProgress(_lastPositionMs));
        }
      },
      onBeforeExit: (position) =>
          _saveProgress(position.inMilliseconds, durationMs: _lastDurationMs),
      actionBuilder: (player, position, duration) => [
        IconButton(
          tooltip: '投屏',
          icon: const Icon(Icons.cast, color: Colors.white),
          onPressed: () => _openCast(player),
        ),
      ],
      leadingActions: [
        Padding(
          padding: const EdgeInsets.only(left: AppTokens.spaceSm),
          child: Text('本地播放',
              style: TextStyle(
                color: Colors.white70,
                fontSize: AppTokens.fontCaption,
              )),
        ),
      ],
    );
  }
}
