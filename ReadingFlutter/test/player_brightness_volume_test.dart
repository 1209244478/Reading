import 'package:flutter_test/flutter_test.dart';

import 'package:reading_flutter/features/reader/player_device_settings.dart';

void main() {
  group('播放器亮度/音量手势映射', () {
    test('向上滑增大、向下滑减小', () {
      const height = 800.0;
      final brighter = PlayerDeviceSettings.adjust(
        0.5,
        -200,
        height,
        min: PlayerDeviceSettings.minBrightness,
        max: PlayerDeviceSettings.maxBrightness,
      );
      final darker = PlayerDeviceSettings.adjust(
        0.5,
        200,
        height,
        min: PlayerDeviceSettings.minBrightness,
        max: PlayerDeviceSettings.maxBrightness,
      );
      expect(brighter, greaterThan(0.5));
      expect(darker, lessThan(0.5));
      expect(brighter, closeTo(0.785, 0.001));
    });

    test('音量按 0~100 映射并夹取', () {
      const height = 800.0;
      final up = PlayerDeviceSettings.adjust(
        50,
        -200,
        height,
        min: PlayerDeviceSettings.minVolume.toDouble(),
        max: PlayerDeviceSettings.maxVolume.toDouble(),
      );
      final down = PlayerDeviceSettings.adjust(
        10,
        400,
        height,
        min: PlayerDeviceSettings.minVolume.toDouble(),
        max: PlayerDeviceSettings.maxVolume.toDouble(),
      );
      expect(up.round(), 80);
      expect(down, PlayerDeviceSettings.minVolume.toDouble());
    });

    test('无效屏高与非法值不越界', () {
      expect(
        PlayerDeviceSettings.adjust(0.5, -100, 0,
            min: 0.05, max: 1),
        0.5,
      );
      expect(PlayerDeviceSettings.clampBrightness(0), 0.05);
      expect(PlayerDeviceSettings.clampBrightness(2), 1);
      expect(PlayerDeviceSettings.clampVolume(120), 100);
      expect(PlayerDeviceSettings.clampVolume(-3), 0);
    });
  });
}
