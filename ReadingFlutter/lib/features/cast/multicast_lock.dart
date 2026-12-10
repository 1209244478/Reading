import 'dart:io';

import 'package:flutter/services.dart';

/// Android 上加入 Wi-Fi 组播组才能收到 DLNA SSDP 的 M-SEARCH。
/// iOS / macOS 由系统直接支持组播，无需额外处理。
class MulticastLock {
  static const MethodChannel _channel =
      MethodChannel('com.wrz.reading_flutter/multicast');
  static bool _acquired = false;

  static Future<bool> acquire() async {
    if (!Platform.isAndroid || _acquired) return true;
    try {
      _acquired = await _channel.invokeMethod<bool>('acquire') ?? false;
    } catch (_) {
      _acquired = false;
    }
    return _acquired;
  }

  static Future<void> release() async {
    if (!Platform.isAndroid || !_acquired) return;
    try {
      await _channel.invokeMethod<void>('release');
    } catch (_) {
      // 释放失败不影响接收端关闭。
    }
    _acquired = false;
  }
}
