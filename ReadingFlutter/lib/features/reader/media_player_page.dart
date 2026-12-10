import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'player_controller.dart';
import 'player_device_settings.dart';

/// 双击手势分区，纯逻辑便于单测。
enum SeekZone { rewind, playPause, forward }

/// 竖直滑动区域：左侧调亮度、右侧调音量。
enum _VerticalAdjust { none, brightness, volume }

class PlayerGesture {
  static const double edgeRatio = 0.32;

  static SeekZone zoneFor(double x, double width) {
    if (width <= 0) return SeekZone.playPause;
    if (x < width * edgeRatio) return SeekZone.rewind;
    if (x > width * (1 - edgeRatio)) return SeekZone.forward;
    return SeekZone.playPause;
  }
}

/// 统一的视频播放页内核：本地文件与接收投屏流共用同一套手势、控制栏、
/// 音轨切换与锁屏逻辑，避免两个页面各写一份导致行为不一致。
///
/// 内核为 Android ExoPlayer（见 [ExoPlayerController]），本地 SAF 视频
/// 直接读取 content:// URI，无需复制到缓存。
class MediaPlayerPage extends StatefulWidget {
  const MediaPlayerPage({
    super.key,
    required this.source,
    required this.title,
    required this.isNetwork,
    this.initialPosition = Duration.zero,
    this.onProgress,
    this.onLocalSeek,
    this.onBeforeExit,
    this.actionBuilder,
    this.onPlayerReady,
    this.statusLabel,
    this.leadingActions = const [],
  });

  /// 本地路径 / content:// URI 或 http(s) 地址。
  final String source;
  final String title;
  final bool isNetwork;
  final Duration initialPosition;

  /// 约每秒回调一次，供接收端回写进度 / 本地页记录位置。
  final void Function(Duration position, Duration duration, bool playing)?
      onProgress;

  /// 用户在播放器内主动 seek（双击/滑动/进度条/按钮）时回调。
  final void Function(Duration position)? onLocalSeek;

  /// 退出前回调（返回键、系统返回、关闭按钮都会触发）。
  final Future<void> Function(Duration position)? onBeforeExit;

  /// 额外顶部操作按钮，如投屏入口。
  final List<Widget> Function(
      PlayerController player, Duration position, Duration duration)?
      actionBuilder;

  /// 控制器创建完成后回调，供外部远程控制（接收投屏的 play/pause/seek）。
  final void Function(PlayerController player)? onPlayerReady;

  /// 状态标签，如接收端的 PLAYING / PAUSED_PLAYBACK。
  final String? statusLabel;

  /// 固定显示在标题前的按钮（如接收端的关闭按钮）。
  final List<Widget> leadingActions;

  @override
  State<MediaPlayerPage> createState() => _MediaPlayerPageState();
}

class _MediaPlayerPageState extends State<MediaPlayerPage>
    with WidgetsBindingObserver {
  late final PlayerController _player;
  late final PlayerDeviceSettings _deviceSettings;

  bool _locked = false;
  bool _showControls = true;
  bool _exiting = false;
  String? _feedback;
  double _speed = 1.0;

  /// 左侧亮度 0.05~1，右侧音量 0~100，滑动时按屏幕高度映射。
  double _brightness = 0.5;
  int _volume = 50;
  _VerticalAdjust _verticalMode = _VerticalAdjust.none;
  double _verticalStartValue = 0;
  double _verticalDy = 0;

  Timer? _hideTimer;
  Timer? _feedbackTimer;
  Timer? _progressTimer;
  Timer? _singleTapTimer;

  TapDownDetails? _doubleTapDown;
  Duration? _dragStartPosition;
  double _dragDx = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _player = ExoPlayerController();
    _player.addListener(_onPlayerChanged);
    _deviceSettings = PlayerDeviceSettings();
    _open();
    unawaited(_loadDeviceSettings());
    _progressTimer =
        Timer.periodic(const Duration(seconds: 1), (_) => _emitProgress());
    widget.onPlayerReady?.call(_player);
  }

  void _onPlayerChanged() {
    if (!mounted) return;
    // 内核倍速变化时同步 UI 按钮文字。
    final speed = _player.speed;
    if (speed != _speed) _speed = speed;
    setState(() {});
  }

  Future<void> _open() async {
    await _player.open(
      widget.source,
      isNetwork: widget.isNetwork,
      initialPosition: widget.initialPosition,
    );
    _startHideTimer();
  }

  @override
  void didUpdateWidget(covariant MediaPlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) {
      _open();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 退到后台立即暂停，杜绝后台继续播放（与 media_kit 的
    // pauseUponEnteringBackgroundMode 行为一致）。
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_player.pause());
    }
  }

  void _emitProgress() {
    if (!_player.initialized || !mounted) return;
    widget.onProgress?.call(
      _player.position,
      _player.duration,
      _player.playing,
    );
  }

  void _startHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && !_locked && _player.playing) {
        setState(() => _showControls = false);
      }
    });
  }

  /// 任意交互都重置隐藏计时。
  void _touch() {
    if (_locked || !mounted) return;
    if (!_showControls) setState(() => _showControls = true);
    _startHideTimer();
  }

  /// 单击切换控制栏显示/隐藏。延迟一帧执行，给双击留出识别窗口。
  void _onSingleTap() {
    if (_locked) return;
    _singleTapTimer?.cancel();
    _singleTapTimer = Timer(const Duration(milliseconds: 220), () {
      if (!mounted || _locked) return;
      setState(() => _showControls = !_showControls);
      if (_showControls) {
        _startHideTimer();
      } else {
        _hideTimer?.cancel();
      }
    });
  }

  void _showFeedback(String text) {
    if (!mounted) return;
    setState(() => _feedback = text);
    _feedbackTimer?.cancel();
    _feedbackTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _feedback = null);
    });
  }

  Duration _clamp(Duration target) {
    final duration = _player.duration;
    if (duration <= Duration.zero)
      return target < Duration.zero ? Duration.zero : target;
    if (target < Duration.zero) return Duration.zero;
    if (target > duration) return duration;
    return target;
  }

  Future<void> _togglePlay() async {
    final willPlay = !_player.playing;
    await _player.playOrPause();
    _showFeedback(willPlay ? '▶ 播放' : '❚❚ 暂停');
    _touch();
  }

  Future<void> _seekBy(Duration delta, {String? feedback}) async {
    final target = _clamp(_player.position + delta);
    await _player.seek(target);
    widget.onLocalSeek?.call(target);
    _showFeedback(
        feedback ?? '${delta.inSeconds >= 0 ? '+' : ''}${delta.inSeconds} 秒');
    _touch();
  }

  void _onDoubleTapDown(TapDownDetails details) {
    _doubleTapDown = details;
  }

  void _onDoubleTap() {
    _singleTapTimer?.cancel();
    final down = _doubleTapDown;
    if (down == null) return;
    final box = context.findRenderObject();
    if (box is! RenderBox) return;
    final x = box.globalToLocal(down.globalPosition).dx;
    final width = box.size.width;
    switch (PlayerGesture.zoneFor(x, width)) {
      case SeekZone.rewind:
        _seekBy(const Duration(seconds: -10), feedback: '« 快退 10 秒');
      case SeekZone.forward:
        _seekBy(const Duration(seconds: 10), feedback: '快进 10 秒 »');
      case SeekZone.playPause:
        _togglePlay();
    }
  }

  void _onDragStart(DragStartDetails details) {
    _dragStartPosition = _player.position;
    _dragDx = 0;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    final start = _dragStartPosition;
    if (start == null) return;
    _dragDx += details.primaryDelta ?? 0;
    final seconds = (_dragDx / 28).round();
    final target = _clamp(start + Duration(seconds: seconds));
    unawaited(_player.seek(target));
    widget.onLocalSeek?.call(target);
    final duration = _player.duration;
    _showFeedback(
      duration > Duration.zero
          ? '${_format(target)} / ${_format(duration)}'
          : _format(target),
    );
    _touch();
  }

  void _onDragEnd(DragEndDetails details) {
    _dragStartPosition = null;
    _dragDx = 0;
  }

  Future<void> _loadDeviceSettings() async {
    final brightness = await _deviceSettings.getBrightness();
    final volume = await _deviceSettings.getVolume();
    if (!mounted) return;
    setState(() {
      if (brightness != null) _brightness = brightness;
      if (volume != null) _volume = volume;
    });
  }

  void _onVerticalStart(DragStartDetails details, _VerticalAdjust mode) {
    if (_locked) return;
    _singleTapTimer?.cancel();
    _verticalMode = mode;
    _verticalStartValue = mode == _VerticalAdjust.brightness
        ? _brightness
        : _volume.toDouble();
    _verticalDy = 0;
  }

  void _onVerticalUpdate(DragUpdateDetails details) {
    final mode = _verticalMode;
    if (mode == _VerticalAdjust.none) return;
    _verticalDy += details.primaryDelta ?? 0;
    final height = MediaQuery.sizeOf(context).height;
    if (mode == _VerticalAdjust.brightness) {
      final next = PlayerDeviceSettings.adjust(
        _verticalStartValue,
        _verticalDy,
        height,
        min: PlayerDeviceSettings.minBrightness,
        max: PlayerDeviceSettings.maxBrightness,
      );
      _brightness = next;
      unawaited(_deviceSettings.setBrightness(next));
      _showFeedback('亮度 ${(next * 100).round()}%');
    } else {
      final next = PlayerDeviceSettings.adjust(
        _verticalStartValue,
        _verticalDy,
        height,
        min: PlayerDeviceSettings.minVolume.toDouble(),
        max: PlayerDeviceSettings.maxVolume.toDouble(),
      ).round();
      _volume = next;
      unawaited(_deviceSettings.setVolume(next));
      _showFeedback('音量 $next%');
    }
    _touch();
  }

  void _onVerticalEnd(DragEndDetails details) {
    _verticalMode = _VerticalAdjust.none;
    _verticalDy = 0;
  }

  void _toggleLock() {
    setState(() {
      _locked = !_locked;
      _showControls = !_locked;
    });
    if (_locked) {
      _hideTimer?.cancel();
    } else {
      _startHideTimer();
    }
  }

  Future<void> _exit() async {
    if (_exiting) return;
    _exiting = true;
    _hideTimer?.cancel();
    try {
      await widget.onBeforeExit?.call(_player.position);
    } catch (_) {
      // 保存进度失败不应阻塞退出。
    }
    // 先停声音再退路由，避免控制器异步释放期间仍在播放。
    await _player.pause();
    if (mounted) context.pop();
  }

  void _showAudioTrackPicker() {
    final tracks = _player.audioTracks;
    if (tracks.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前视频没有可切换的音轨')),
      );
      return;
    }
    final current = _player.currentAudioTrackId;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('选择音轨',
                  style: TextStyle(color: Colors.white, fontSize: 16)),
            ),
            ...tracks.map(
              (track) => ListTile(
                leading: Icon(
                  track.id == current
                      ? Icons.check_circle
                      : Icons.radio_button_unchecked,
                  color: Colors.white,
                ),
                title: Text(track.label,
                    style: const TextStyle(color: Colors.white)),
                onTap: () async {
                  await _player.selectAudioTrack(track);
                  if (sheetContext.mounted) Navigator.pop(sheetContext);
                  _touch();
                },
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _changeSpeed() {
    const speeds = [1.0, 1.5, 2.0, 0.75, 1.25];
    final index = speeds.indexOf(_speed);
    _speed = speeds[(index + 1) % speeds.length];
    unawaited(_player.setRate(_speed));
    _touch();
    setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // 系统返回键会直接 pop 路由而不经过 _exit，这里兜底保存进度 / 停流。
    try {
      unawaited(widget.onBeforeExit?.call(_player.position));
    } catch (_) {}
    _player.removeListener(_onPlayerChanged);
    unawaited(_player.dispose());
    _hideTimer?.cancel();
    _feedbackTimer?.cancel();
    _progressTimer?.cancel();
    _singleTapTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final position = _player.position;
    final duration = _player.duration;
    final playing = _player.playing;
    final initialized = _player.initialized;
    final error = _player.error;
    final textureId = _player.textureId;
    final aspectRatio = _player.aspectRatio;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  error,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                ),
              ),
            )
          else if (!initialized || textureId == null)
            const Center(child: CircularProgressIndicator(color: Colors.white))
          else if (aspectRatio != null && aspectRatio > 0)
            // 按视频真实宽高比居中显示，四周留黑边，避免 4:3 / 竖屏 / 21:9 被拉伸变形。
            Center(
              child: AspectRatio(
                aspectRatio: aspectRatio,
                child: Texture(textureId: textureId),
              ),
            )
          else
            // 比例未知（纯音频 / 未就绪）：保持原行为铺满，避免零尺寸不渲染。
            Positioned.fill(
              child: Texture(textureId: textureId),
            ),

          // 手势层：锁定后完全移除，避免误触。
          if (initialized && !_locked)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _onSingleTap,
                onDoubleTapDown: _onDoubleTapDown,
                onDoubleTap: _onDoubleTap,
                onHorizontalDragStart: _onDragStart,
                onHorizontalDragUpdate: _onDragUpdate,
                onHorizontalDragEnd: _onDragEnd,
                child: const SizedBox.expand(),
              ),
            ),

          // 左右边缘的竖直滑动：左侧亮度、右侧音量。
          if (initialized && !_locked)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width:
                  MediaQuery.sizeOf(context).width * PlayerGesture.edgeRatio,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onVerticalDragStart: (d) =>
                    _onVerticalStart(d, _VerticalAdjust.brightness),
                onVerticalDragUpdate: _onVerticalUpdate,
                onVerticalDragEnd: _onVerticalEnd,
                child: const SizedBox.expand(),
              ),
            ),
          if (initialized && !_locked)
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width:
                  MediaQuery.sizeOf(context).width * PlayerGesture.edgeRatio,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onVerticalDragStart: (d) =>
                    _onVerticalStart(d, _VerticalAdjust.volume),
                onVerticalDragUpdate: _onVerticalUpdate,
                onVerticalDragEnd: _onVerticalEnd,
                child: const SizedBox.expand(),
              ),
            ),

          if (_feedback != null)
            IgnorePointer(
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.72),
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Text(
                    _feedback!,
                    style: const TextStyle(color: Colors.white, fontSize: 18),
                  ),
                ),
              ),
            ),

          // 顶部控制栏：必须用 Positioned 限定高度，避免整屏遮挡手势。
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: AnimatedOpacity(
              opacity: _showControls && !_locked ? 1 : 0,
              duration: const Duration(milliseconds: 180),
              child: IgnorePointer(
                ignoring: !_showControls || _locked,
                child: Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Color(0xCC000000), Colors.transparent],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                  ),
                  padding: EdgeInsets.fromLTRB(
                      8, MediaQuery.of(context).padding.top + 4, 8, 40),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: '返回',
                        icon: const Icon(Icons.arrow_back, color: Colors.white),
                        onPressed: _exit,
                      ),
                      ...widget.leadingActions,
                      Expanded(
                        child: Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 16),
                        ),
                      ),
                      if (widget.statusLabel != null)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.white24,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            widget.statusLabel!,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 11),
                          ),
                        ),
                      IconButton(
                        tooltip: _player.audioTracks.isEmpty
                            ? '音轨（当前视频无可切换音轨）'
                            : '音轨选择',
                        icon: const Icon(Icons.audiotrack, color: Colors.white),
                        onPressed: _showAudioTrackPicker,
                      ),
                      TextButton(
                        onPressed: _changeSpeed,
                        child: Text('${_speed}x',
                            style: const TextStyle(color: Colors.white)),
                      ),
                      if (widget.actionBuilder != null)
                        ...widget.actionBuilder!(_player, position, duration),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // 底部控制栏：同样限定高度，避免整屏遮挡手势层。
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: AnimatedOpacity(
              opacity: _showControls && !_locked ? 1 : 0,
              duration: const Duration(milliseconds: 180),
              child: IgnorePointer(
                ignoring: !_showControls || _locked,
                child: Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Colors.transparent, Color(0xCC000000)],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                  ),
                  padding: EdgeInsets.fromLTRB(
                      16, 40, 16, MediaQuery.of(context).padding.bottom + 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          IconButton(
                            tooltip: '快退 10 秒',
                            icon: const Icon(Icons.replay_10,
                                color: Colors.white, size: 32),
                            onPressed: () => _seekBy(
                                const Duration(seconds: -10),
                                feedback: '« 快退 10 秒'),
                          ),
                          IconButton(
                            tooltip: playing ? '暂停' : '播放',
                            icon: Icon(
                              playing ? Icons.pause_circle : Icons.play_circle,
                              color: Colors.white,
                              size: 48,
                            ),
                            onPressed: _togglePlay,
                          ),
                          IconButton(
                            tooltip: '快进 10 秒',
                            icon: const Icon(Icons.forward_10,
                                color: Colors.white, size: 32),
                            onPressed: () => _seekBy(
                                const Duration(seconds: 10),
                                feedback: '快进 10 秒 »'),
                          ),
                        ],
                      ),
                      Slider(
                        value: duration > Duration.zero
                            ? position.inMilliseconds
                                .clamp(0, duration.inMilliseconds)
                                .toDouble()
                            : 0,
                        max: duration > Duration.zero
                            ? duration.inMilliseconds.toDouble()
                            : 1,
                        activeColor: Colors.redAccent,
                        inactiveColor: Colors.white38,
                        onChanged: initialized
                            ? (value) {
                                final target =
                                    Duration(milliseconds: value.toInt());
                                unawaited(_player.seek(target));
                                widget.onLocalSeek?.call(target);
                              }
                            : null,
                        onChangeEnd: (_) => _touch(),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(_format(position),
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 12)),
                          Text(_format(duration),
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 12)),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // 锁定按钮常驻；锁定后只保留它，防止误触退出/滑动。
          Positioned(
            top: 0,
            bottom: 0,
            right: 4,
            child: Center(
              child: IconButton(
                tooltip: _locked ? '解锁屏幕' : '锁定屏幕',
                icon: Icon(_locked ? Icons.lock : Icons.lock_open,
                    color: Colors.white),
                onPressed: _toggleLock,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _format(Duration d) {
    final hours = d.inHours;
    final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hours > 0
        ? '${hours.toString().padLeft(2, '0')}:$minutes:$seconds'
        : '$minutes:$seconds';
  }
}
