import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:reading_flutter/features/wheel/wheel_spin_page.dart';

void main() {
  group('转盘扇区命中测试', () {
    const radius = 100.0;
    const weights = [1, 1, 1, 1];

    int? at(double canvasAngle, {double rotation = 0}) {
      final screenAngle = canvasAngle + rotation;
      return WheelHitTest.indexAt(
        dx: math.cos(screenAngle) * 50,
        dy: math.sin(screenAngle) * 50,
        radius: radius,
        rotation: rotation,
        weights: weights,
      );
    }

    test('四等分扇区：上下左右分别命中正确下标', () {
      expect(at(-math.pi / 4), 0); // 右上
      expect(at(math.pi / 4), 1); // 右下
      expect(at(3 * math.pi / 4), 2); // 左下
      expect(at(5 * math.pi / 4), 3); // 左上
    });

    test('旋转后命中仍位于同一画布扇区', () {
      final rotation = math.pi / 2;
      expect(at(-math.pi / 4, rotation: rotation), 0);
      expect(at(math.pi / 4, rotation: rotation), 1);
      expect(at(3 * math.pi / 4, rotation: rotation), 2);
    });

    test('圆外点不命中，负半径不命中', () {
      expect(
        WheelHitTest.indexAt(
            dx: 200, dy: 0, radius: radius, rotation: 0, weights: weights),
        isNull,
      );
      expect(
        WheelHitTest.indexAt(
            dx: 0, dy: 0, radius: -1, rotation: 0, weights: weights),
        isNull,
      );
    });

    test('权重为 0 的扇区不参与命中', () {
      final result = WheelHitTest.indexAt(
        dx: math.cos(-math.pi / 4) * 50,
        dy: math.sin(-math.pi / 4) * 50,
        radius: radius,
        rotation: 0,
        weights: [0, 1, 1],
      );
      // 只有一个扇区占满整圈，任意角度都命中该扇区（下标 1）。
      expect(result, 1);
    });
  });
}
