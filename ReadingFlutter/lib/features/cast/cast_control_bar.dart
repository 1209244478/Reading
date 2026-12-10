import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../bridge/core_facade.dart';
import '../../core/theme/app_tokens.dart';

/// 投屏控制条：悬浮在播放器上，显示当前投屏状态与控制按钮。
/// 只在视频播放器检测到「已投屏」时显示。
class CastControlBar extends ConsumerStatefulWidget {
  const CastControlBar({super.key, this.onStop});
  final VoidCallback? onStop;

  @override
  ConsumerState<CastControlBar> createState() => _CastControlBarState();
}

class _CastControlBarState extends ConsumerState<CastControlBar> {
  Timer? _timer;
  Map<String, dynamic>? _status;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  void _refresh() {
    final status = ref.read(coreProvider).castStatus();
    if (mounted) setState(() => _status = status);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = _status?['state'] as String? ?? 'UNKNOWN';
    final pos = (_status?['position_ms'] as num?)?.toInt() ?? 0;
    final dur = (_status?['duration_ms'] as num?)?.toInt() ?? 0;
    final playing = state == 'PLAYING';

    return Container(
      margin: const EdgeInsets.all(AppTokens.spaceMd),
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.spaceMd,
        vertical: AppTokens.spaceSm,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh.withValues(alpha: 0.95),
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      ),
      child: Row(
        children: [
          Icon(Icons.cast_connected, color: theme.colorScheme.primary, size: 20),
          const SizedBox(width: AppTokens.spaceSm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('投屏中 · $state', style: theme.textTheme.bodyMedium),
                Text(
                  '${_format(pos)} / ${_format(dur)}',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '快退 10 秒',
            icon: const Icon(Icons.replay_10),
            onPressed: () {
              ref.read(coreProvider).castSeek((pos - 10000).clamp(0, dur).toInt());
              _refresh();
            },
          ),
          IconButton(
            tooltip: playing ? '暂停' : '播放',
            icon: Icon(playing ? Icons.pause : Icons.play_arrow),
            onPressed: () {
              final core = ref.read(coreProvider);
              playing ? core.castPause() : core.castPlay();
              _refresh();
            },
          ),
          IconButton(
            tooltip: '快进 10 秒',
            icon: const Icon(Icons.forward_10),
            onPressed: () {
              ref.read(coreProvider).castSeek((pos + 10000).clamp(0, dur).toInt());
              _refresh();
            },
          ),
          IconButton(
            tooltip: '停止投屏',
            icon: const Icon(Icons.cast),
            onPressed: () {
              ref.read(coreProvider).castStop();
              ref.read(coreProvider).castStopStream();
              widget.onStop?.call();
            },
          ),
        ],
      ),
    );
  }

  String _format(int ms) {
    final total = ms ~/ 1000;
    final m = total ~/ 60;
    final s = total % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}
