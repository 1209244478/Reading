import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../bridge/core_facade.dart';
import '../../core/theme/app_tokens.dart';

/// 投屏控制页：投屏成功后停留在此页，并从内核持续读取播放状态。
///
/// 控制状态不在页面内保存，而是由 Rust 内核持有；因此返回播放器或重启 App
/// 后重新进入本页，依然能继续控制当前投屏。
class CastControlPage extends ConsumerStatefulWidget {
  const CastControlPage({super.key});

  @override
  ConsumerState<CastControlPage> createState() => _CastControlPageState();
}

class _CastControlPageState extends ConsumerState<CastControlPage> {
  Timer? _timer;
  Map<String, dynamic>? _status;
  bool _scrubbing = false;
  int? _scrubMs;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _refresh() {
    final core = ref.read(coreProvider);
    if (!core.castAvailable) {
      if (mounted) setState(() => _error = 'Rust 内核未加载');
      return;
    }
    final status = core.castStatus();
    if (!mounted) return;
    setState(() {
      _status = status;
      if (!_scrubbing) _scrubMs = null;
      _error = null;
    });
  }

  int get _position =>
      (_status?['position_ms'] as num?)?.toInt() ?? _scrubMs ?? 0;
  int get _duration => (_status?['duration_ms'] as num?)?.toInt() ?? 0;
  bool get _playing => (_status?['state'] as String?) == 'PLAYING';

  Future<void> _command(Future<bool> Function(CoreFacade core) action) async {
    final ok = await action(ref.read(coreProvider));
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('控制失败，请检查接收设备')),
      );
    }
    _refresh();
  }

  Future<void> _seek(int ms) async {
    final target = ms.clamp(0, _duration > 0 ? _duration : ms);
    await _command((core) async => core.castSeek(target));
  }

  void _stop() {
    final core = ref.read(coreProvider);
    core.castStop();
    core.castStopStream();
    if (mounted) context.pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pos = _scrubbing ? (_scrubMs ?? _position) : _position;
    final active = _status != null;

    return Scaffold(
      appBar: AppBar(
        title: const Text('投屏控制'),
        actions: [
          IconButton(
            tooltip: '刷新状态',
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
        ],
      ),
      body: _error != null
          ? Center(child: Text(_error!))
          : !active
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.cast_outlined, size: 72),
                      const SizedBox(height: AppTokens.spaceMd),
                      const Text('当前没有进行中的投屏'),
                      const SizedBox(height: AppTokens.spaceLg),
                      FilledButton(
                        onPressed: () => context.pop(),
                        child: const Text('返回'),
                      ),
                    ],
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.all(AppTokens.spaceLg),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(AppTokens.spaceMd),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.cast_connected,
                                      color: theme.colorScheme.primary),
                                  const SizedBox(width: AppTokens.spaceSm),
                                  Text(
                                      '投屏中 · ${_status?['state'] ?? 'UNKNOWN'}',
                                      style: theme.textTheme.titleMedium),
                                ],
                              ),
                              const SizedBox(height: AppTokens.spaceSm),
                              Text(
                                '${_format(pos)} / ${_format(_duration)}',
                                style: theme.textTheme.bodyLarge,
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: AppTokens.spaceLg),
                      Slider(
                        value: _duration > 0
                            ? pos.clamp(0, _duration).toDouble()
                            : 0,
                        max: _duration > 0 ? _duration.toDouble() : 1,
                        onChanged: _duration > 0
                            ? (value) => setState(() {
                                  _scrubbing = true;
                                  _scrubMs = value.toInt();
                                })
                            : null,
                        onChangeEnd: (value) {
                          _scrubbing = false;
                          unawaited(_seek(value.toInt()));
                        },
                      ),
                      const SizedBox(height: AppTokens.spaceMd),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          IconButton(
                            tooltip: '快退 10 秒',
                            icon: const Icon(Icons.replay_10, size: 36),
                            onPressed: () => unawaited(_seek(pos - 10000)),
                          ),
                          IconButton(
                            tooltip: _playing ? '暂停' : '播放',
                            icon: Icon(
                              _playing ? Icons.pause_circle : Icons.play_circle,
                              size: 48,
                            ),
                            onPressed: () => unawaited(_command(
                              (core) async =>
                                  _playing ? core.castPause() : core.castPlay(),
                            )),
                          ),
                          IconButton(
                            tooltip: '快进 10 秒',
                            icon: const Icon(Icons.forward_10, size: 36),
                            onPressed: () => unawaited(_seek(pos + 10000)),
                          ),
                        ],
                      ),
                      const Spacer(),
                      OutlinedButton.icon(
                        onPressed: _stop,
                        icon: const Icon(Icons.stop_circle_outlined),
                        label: const Text('结束投屏'),
                      ),
                    ],
                  ),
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
