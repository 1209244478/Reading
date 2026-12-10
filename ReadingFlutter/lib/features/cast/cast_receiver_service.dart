import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../bridge/core_facade.dart';
import '../../core/router/app_router.dart';
import 'multicast_lock.dart';
import 'receive_player_page.dart';

/// 全局投屏接收服务。
///
/// 接收端不再依赖「接收投屏」设置页：App 一启动就开启 WrzCast + DLNA
/// 接收，并在任意页面持续轮询内核媒体状态；收到 load 后从根路由打开播放页。
/// 这样在后台或其他 Tab 也能接收投屏。只有用户显式关闭才停止。
class CastReceiverService extends ChangeNotifier {
  CastReceiverService(this._ref) {
    _start();
  }

  final Ref _ref;
  Timer? _pollTimer;

  /// 全局开关：默认开启，设置页可关闭。
  bool enabled = true;
  bool _running = false;

  /// 本地视频播放期间临时挂起接收端：退出播放页后自动恢复。
  bool _suspended = false;

  /// 串行队列：suspend / resume / setEnabled 都会改内核端口与 Dart 状态，
  /// 且中间有 await。若交错执行，suspend 的 await 后半段会覆盖 resume 刚
  /// 启动的结果，导致接收端永久卡在「已挂起」。这里把三者串成一条链。
  Future<void> _tail = Future<void>.value();
  int? _port;
  Map<String, dynamic>? _info;

  String _name = '妙妙小工具';
  String? _lastUri;
  String? _dismissedUri;
  bool _playerOpened = false;

  bool get running => _running;
  int? get port => _port;
  Map<String, dynamic>? get info => _info;

  void _start() {
    // 延迟到首帧后再 probe 内核，避免 FFI 初始化竞态。
    unawaited(Future<void>.delayed(
        const Duration(milliseconds: 300), () => setEnabled(enabled)));
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  /// 把状态变更串行化，返回的是串联后的 Future，便于测试/调用方等待。
  Future<void> _enqueue(Future<void> Function() task) {
    final next = _tail.then((_) async {
      try {
        await task();
      } catch (e) {
        debugPrint('CastReceiverService task failed: $e');
      }
    });
    // 即使 task 抛错也不能让后续任务卡死。
    _tail = next.catchError((_) {});
    return next;
  }

  Future<void> _enableUnlocked() async {
    if (!enabled || _running || _suspended) return;
    final core = _ref.read(coreProvider);
    if (!core.castAvailable) return;
    await MulticastLock.acquire();
    final port = core.castStartReceiver(_name);
    _running = port != null;
    if (!_running) await MulticastLock.release();
    _port = port;
    _poll();
  }

  Future<void> setEnabled(bool value, {String? name}) => _enqueue(() async {
        enabled = value;
        if (name != null && name.trim().isNotEmpty) _name = name.trim();
        final core = _ref.read(coreProvider);
        if (!value) {
          core.castStopReceiver();
          await MulticastLock.release();
          _running = false;
          _port = null;
          _info = null;
          _dismissedUri = null;
          _lastUri = null;
          _playerOpened = false;
          notifyListeners();
          return;
        }
        if (_suspended) {
          // 本地播放仍在进行，只记下「用户想开启」，等 resume 时真正启动。
          notifyListeners();
          return;
        }
        if (_running) {
          // 名称变更时重启接收端以更新对外宣告。
          core.castStopReceiver();
          _running = false;
        }
        await _enableUnlocked();
        notifyListeners();
      });

  /// 本地播放开始：关闭 WrzCast/DLNA 监听，避免本机同时播放两路视频、
  /// 也避免远端控制把本地播放页拽走。
  Future<void> suspend() => _enqueue(() async {
        if (_suspended) return;
        _suspended = true;
        if (_running) {
          _ref.read(coreProvider).castStopReceiver();
          await MulticastLock.release();
          _running = false;
          _port = null;
          _info = null;
          _playerOpened = false;
          _lastUri = null;
        }
        notifyListeners();
      });

  /// 本地播放结束：恢复全局接收。
  Future<void> resume() => _enqueue(() async {
        if (!_suspended) return;
        _suspended = false;
        if (enabled) await _enableUnlocked();
        notifyListeners();
      });

  /// App 从后台回到前台时重新获取组播锁（系统可能在休眠时回收）。
  Future<void> onResume() async {
    if (enabled && _running && !_suspended) await MulticastLock.acquire();
  }

  void _poll() {
    if (!enabled || !_running || _suspended) return;
    final info = _ref.read(coreProvider).castReceiverInfo();
    _info = info;
    notifyListeners();
    final uri = info?['uri'] as String? ?? '';
    final state = info?['state'] as String? ?? '';
    if (uri.isEmpty || state == 'STOPPED') {
      _playerOpened = false;
      _lastUri = null;
      if (uri.isEmpty) _dismissedUri = null;
      return;
    }
    // 新媒体到达时清除“已关闭”标记。
    if (uri != _dismissedUri && _dismissedUri != null) _dismissedUri = null;
    if (_playerOpened || uri == _lastUri || uri == _dismissedUri) return;
    _lastUri = uri;
    _playerOpened = true;
    unawaited(_openPlayer(uri, info));
  }

  Future<void> _openPlayer(String uri, Map<String, dynamic>? info) async {
    final router = _ref.read(routerProvider);
    await router.push('/cast/receive-player', extra: {
      'uri': uri,
      'title': ReceiveMedia.titleOf(uri),
      'positionMs': info?['position_ms'] ?? 0,
    });
    // 播放器退出：记住该 URI，防止同一媒体被反复拉起。
    _dismissedUri = uri;
    _playerOpened = false;
    _lastUri = null;
  }

  /// 接收播放器主动关闭时调用（由播放器页通知）。
  /// 必须在路由 pop 完成后调用，否则会被轮询再次拉起。
  void notePlayerClosed(String uri) {
    _dismissedUri = uri;
    _playerOpened = false;
    _lastUri = null;
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _ref.read(coreProvider).castStopReceiver();
    unawaited(MulticastLock.release());
    super.dispose();
  }
}

/// 全局 Provider：由 ReadingApp 首次 watch 时创建，App 生命周期内常驻。
final castReceiverServiceProvider =
    ChangeNotifierProvider<CastReceiverService>((ref) {
  final service = CastReceiverService(ref);
  ref.onDispose(service.dispose);
  return service;
});
