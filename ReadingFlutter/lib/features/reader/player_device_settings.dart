import 'package:flutter/services.dart';

/// 播放器亮度/音量控制：手势映射为纯逻辑便于单测，实际写入走原生通道。
///
/// 亮度只改当前 Activity 的窗口亮度（不需要 WRITE_SETTINGS 权限，
/// 退出页面后自动恢复系统亮度）；音量改 STREAM_MUSIC。
class PlayerDeviceSettings {
  PlayerDeviceSettings({MethodChannel? channel})
      : _channel = channel ??
            const MethodChannel('com.wrz.reading_flutter/player_settings');

  final MethodChannel _channel;

  static const double minBrightness = 0.05;
  static const double maxBrightness = 1.0;
  static const int minVolume = 0;
  static const int maxVolume = 100;

  /// 向上滑（dy 为负）增大；滑过一整屏高度约变化 (max-min)*dragFactor。
  static const double dragFactor = 1.2;

  static double adjust(
    double start,
    double accumulatedDy,
    double screenHeight, {
    required double min,
    required double max,
  }) {
    if (screenHeight <= 0) return start.clamp(min, max);
    final next = start - accumulatedDy / screenHeight * (max - min) * dragFactor;
    return next.clamp(min, max);
  }

  static double clampBrightness(double value) =>
      value.clamp(minBrightness, maxBrightness);

  static int clampVolume(int value) =>
      value.clamp(minVolume, maxVolume);

  Future<double?> getBrightness() async {
    try {
      final value = await _channel.invokeMethod<double>('getBrightness');
      return value == null ? null : clampBrightness(value);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> setBrightness(double value) async {
    try {
      await _channel.invokeMethod<void>('setBrightness', {
        'value': clampBrightness(value),
      });
    } on PlatformException {
      // 不支持时用 HUD 提示即可，不打断播放。
    } on MissingPluginException {
      // 桌面端没有原生通道。
    }
  }

  Future<int?> getVolume() async {
    try {
      final value = await _channel.invokeMethod<int>('getVolume');
      return value == null ? null : clampVolume(value);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> setVolume(int value) async {
    try {
      await _channel.invokeMethod<void>('setVolume', {
        'value': clampVolume(value),
      });
    } on PlatformException {
      // 忽略。
    } on MissingPluginException {
      // 忽略。
    }
  }
}
