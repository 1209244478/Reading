import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:reading_flutter/data/models.dart';
import 'package:reading_flutter/features/wheel/wheel_pick_policy.dart';
import 'package:reading_flutter/features/wheel/wheel_spin_page.dart';

Wheel _wheel({bool allowDuplicates = true, bool useWeight = true}) => Wheel(
      title: '测试转盘',
      createdAt: 1,
      allowDuplicates: allowDuplicates,
      useWeight: useWeight,
      layers: [
        WheelLayer(
          title: '选项',
          options: [
            WheelOption(label: 'A', weight: 1),
            WheelOption(label: 'B', weight: 1),
            WheelOption(label: 'C', weight: 1),
          ],
        ),
      ],
    );

void main() {
  group('转盘从上一次角度继续旋转', () {
    test('下一次旋转至少 6 圈，且起点就是传入的当前角度', () {
      const current = 12.345;
      final end = WheelSpinGeometry.nextRotation(current: current, offset: 1.0);
      expect(end - current, greaterThanOrEqualTo(WheelSpinGeometry.turns));
      expect(end - current, lessThan(WheelSpinGeometry.turns + 2 * math.pi));
    });

    test('结束后指针停在目标扇区中心（模 2π 对齐）', () {
      const offset = 2.1;
      const current = 5.0;
      final end = WheelSpinGeometry.nextRotation(current: current, offset: offset);
      final circumference = 2 * math.pi;
      expect(
        (end % circumference - (-offset) % circumference).abs(),
        lessThan(1e-9),
      );
    });

    test('当前角度为 0 时与旧逻辑一致', () {
      final end = WheelSpinGeometry.nextRotation(current: 0, offset: 0);
      expect(end, closeTo(WheelSpinGeometry.turns, 1e-9));
    });
  });

  group('指针指向与随机偏移', () {
    test('指针偏移按扇区跨度的 1/4 计算，且不总在中心', () {
      final offset = WheelSpinGeometry.pointerOffset(
        centerOffset: 1.0,
        sectorSweep: 2.0,
        random: 0.5,
      );
      expect(offset, closeTo(1.25, 1e-9));
      final left = WheelSpinGeometry.pointerOffset(
          centerOffset: 1.0, sectorSweep: 2.0, random: -1);
      expect(left, closeTo(0.5, 1e-9));
    });

    test('旋转结束后指针指向选中的扇区（含随机偏移仍落在扇区内）', () {
      final wheel = _wheel();
      final policy = WheelPickPolicy(wheel, wheel.layers.first, {});
      final weights = policy.displayWeights;
      for (var i = 0; i < weights.length; i++) {
        for (final r in [-1.0, 0.0, 1.0]) {
          final offset = WheelSpinGeometry.pointerOffset(
            centerOffset: policy.angleOffsetForIndex(i),
            sectorSweep: policy.sectorSweepForIndex(i),
            random: r,
          );
          final end =
              WheelSpinGeometry.nextRotation(current: 3.7, offset: offset);
          expect(
            WheelSpinGeometry.pointerIndexAt(rotation: end, weights: weights),
            i,
            reason: '第 $i 个扇区、偏移 $r 后指针应指向自己',
          );
        }
      }
    });

    test('不等权扇区也能准确指向', () {
      final wheel = Wheel(
        title: '不等权',
        createdAt: 1,
        useWeight: true,
        layers: [
          WheelLayer(
            title: '选项',
            options: [
              WheelOption(label: 'A', weight: 1),
              WheelOption(label: 'B', weight: 5),
              WheelOption(label: 'C', weight: 2),
            ],
          )
        ],
      );
      final policy = WheelPickPolicy(wheel, wheel.layers.first, {});
      final weights = policy.displayWeights;
      for (var i = 0; i < weights.length; i++) {
        final offset = WheelSpinGeometry.pointerOffset(
          centerOffset: policy.angleOffsetForIndex(i),
          sectorSweep: policy.sectorSweepForIndex(i),
          random: 0.8,
        );
        final end = WheelSpinGeometry.nextRotation(current: 0, offset: offset);
        expect(
          WheelSpinGeometry.pointerIndexAt(rotation: end, weights: weights),
          i,
        );
      }
    });
  });

  group('禁用 / 已抽中扇区仍保留在盘面', () {
    test('displayWeights 保留所有扇区，weights 排除禁用与已抽中', () {
      final wheel = _wheel(allowDuplicates: false);
      final disabled = <int>{1};
      final picked = <int>{2};
      final policy = WheelPickPolicy(wheel, wheel.layers.first, disabled, picked);
      expect(policy.displayWeights, [1, 1, 1]);
      expect(policy.weights, [1, 0, 0]);
      expect(policy.remainingCount, 1);
    });

    test('命中测试覆盖禁用扇区', () {
      final policy = WheelPickPolicy(_wheel(), _wheel().layers.first, {1});
      final angle = policy.angleOffsetForIndex(1);
      final screenAngle = -math.pi / 2 + angle;
      final hit = WheelHitTest.indexAt(
        dx: math.cos(screenAngle) * 50,
        dy: math.sin(screenAngle) * 50,
        radius: 100,
        rotation: 0,
        weights: policy.displayWeights,
      );
      expect(hit, 1);
    });
  });
}
