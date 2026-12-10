import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reading_flutter/core/shell/display_rotation.dart';

void main() {
  group('横屏导航充电口侧映射', () {
    test('旋转90°时充电口在屏幕右，Rail 靠右', () {
      expect(chargePortOnRightByRotation(90), true);
    });

    test('旋转270°时充电口在屏幕左，Rail 靠左', () {
      expect(chargePortOnRightByRotation(270), false);
    });

    test('竖屏/未知角度返回 null 交由安全区兜底', () {
      expect(chargePortOnRightByRotation(0), null);
      expect(chargePortOnRightByRotation(180), null);
      expect(chargePortOnRightByRotation(-1), null);
    });
  });

  group('横屏内容安全区避让', () {
    const pad = EdgeInsets.only(left: 36, right: 12, top: 8, bottom: 16);

    test('Rail 靠右时只在左侧补挖孔安全区，Rail 宽度不受影响', () {
      final result = railContentSafePadding(
          railOnRight: true, viewPadding: pad);
      expect(result.left, 36);
      expect(result.right, 0);
      expect(result.top, 0);
      expect(result.bottom, 0);
    });

    test('Rail 靠左时只在右侧补挖孔安全区', () {
      final result = railContentSafePadding(
          railOnRight: false, viewPadding: pad);
      expect(result.left, 0);
      expect(result.right, 12);
      expect(result.top, 0);
      expect(result.bottom, 0);
    });
  });
}
