import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reading_flutter/data/models.dart';
import 'package:reading_flutter/data/wheel_catalog.dart';
import 'package:reading_flutter/features/wheel/wheel_pick_policy.dart';

void main() {
  group('转盘数据模型 V3', () {
    test('旧版单行 options_json 能升级为单子转盘，开关取默认值', () {
      final legacy = {
        'id': 7,
        'title': '旧转盘',
        'emoji': '😀',
        'options_json': jsonEncode([
          {'label': 'A', 'weight': 2},
          {'label': 'B', 'weight': 3},
        ]),
        'spin_seconds': 5,
        'created_at': 123,
      };
      final wheel = Wheel.fromMap(legacy);
      expect(wheel.layers.length, 1);
      expect(wheel.options.map((o) => o.label), ['A', 'B']);
      expect(wheel.allowDuplicates, isTrue);
      expect(wheel.useWeight, isTrue);
      expect(wheel.showWeight, isFalse);
      expect(wheel.tags, isEmpty);
    });

    test('全字段往返序列化不丢表情、标签、子转盘和开关', () {
      final wheel = Wheel(
        title: '聚餐全流程',
        subtitle: '三步决定',
        emoji: '🎉',
        layers: [
          WheelLayer(
            title: '去哪儿',
            emoji: '📍',
            options: [WheelOption(label: '我家', emoji: '🏠', weight: 2)],
          ),
          WheelLayer(
            title: '吃什么',
            emoji: '🍜',
            options: [WheelOption(label: '火锅', emoji: '🥘', disabled: true)],
          ),
        ],
        spinSeconds: 8,
        allowDuplicates: false,
        useWeight: false,
        showWeight: true,
        createdAt: 999,
        tags: const ['聚会', '多转盘'],
      );
      final restored = Wheel.fromMap(wheel.toMap()..['id'] = 1);
      expect(restored.title, '聚餐全流程');
      expect(restored.subtitle, '三步决定');
      expect(restored.emoji, '🎉');
      expect(restored.layers.length, 2);
      expect(restored.layers[0].options.first.displayLabel, '🏠 我家');
      expect(restored.layers[1].options.first.disabled, isTrue);
      expect(restored.allowDuplicates, isFalse);
      expect(restored.useWeight, isFalse);
      expect(restored.showWeight, isTrue);
      expect(restored.tags, ['聚会', '多转盘']);
    });

    test('withId 保留创建时间，避免编辑后列表顺序跳动', () {
      final wheel = Wheel(
        title: 'X',
        options: [WheelOption(label: 'A')],
        createdAt: 42,
      ).withId(9, 42);
      expect(wheel.id, 9);
      expect(wheel.createdAt, 42);
    });
  });

  group('转盘抽取策略', () {
    Wheel buildWheel({bool useWeight = true, bool allowDuplicates = true}) => Wheel(
          title: 'T',
          layers: [
            WheelLayer(
              title: 'L',
              options: [
                WheelOption(label: 'A', weight: 1),
                WheelOption(label: 'B', weight: 9, emoji: '🎯'),
                WheelOption(label: 'C', weight: 5, disabled: true),
              ],
            ),
          ],
          useWeight: useWeight,
          allowDuplicates: allowDuplicates,
          createdAt: 0,
        );

    test('临时禁用和默认禁用的选项权重归零', () {
      final policy = WheelPickPolicy(buildWheel(), buildWheel().layers.first, {1});
      expect(policy.weights, [1, 0, 0]);
      expect(policy.remainingCount, 1);
      expect(policy.pickOptions[1]['label'], '🎯 B');
    });

    test('关闭使用权重后所有可用选项等概率', () {
      final wheel = buildWheel(useWeight: false);
      final policy = WheelPickPolicy(wheel, wheel.layers.first, {});
      expect(policy.weights, [1, 1, 0]);
    });

    test('扇区大小仅在同时使用权重和显示权重时按权重划分', () {
      Wheel withFlags({required bool use, required bool show}) => Wheel(
            title: 'T',
            layers: [
              WheelLayer(
                title: 'L',
                options: [
                  WheelOption(label: 'A', weight: 1),
                  WheelOption(label: 'B', weight: 3),
                  WheelOption(label: 'C', weight: 2),
                ],
              )
            ],
            useWeight: use,
            showWeight: show,
            createdAt: 0,
          );

      // 使用权重 + 显示权重 -> 扇区按权重
      final both = withFlags(use: true, show: true);
      expect(
          WheelPickPolicy(both, both.layers.first, {}).displayWeights, [1, 3, 2]);
      // 使用权重但隐藏权重 -> 扇区等分（抽取仍按权重）
      final hidden = withFlags(use: true, show: false);
      expect(
          WheelPickPolicy(hidden, hidden.layers.first, {}).displayWeights,
          [1, 1, 1]);
      expect(WheelPickPolicy(hidden, hidden.layers.first, {}).weights, [1, 3, 2]);
      // 关闭使用权重 -> 无论显示权重与否都等分
      final noWeight = withFlags(use: false, show: true);
      expect(
          WheelPickPolicy(noWeight, noWeight.layers.first, {}).displayWeights,
          [1, 1, 1]);
    });

    test('等权时命中第一扇区中心为 90 度、第二扇区为 270 度', () {
      final wheel = Wheel(
        title: 'T',
        layers: [
          WheelLayer(
            title: 'L',
            options: [WheelOption(label: 'A'), WheelOption(label: 'B')],
          )
        ],
        useWeight: false,
        createdAt: 0,
      );
      final policy = WheelPickPolicy(wheel, wheel.layers.first, {});
      expect(policy.angleOffsetForIndex(0).toStringAsFixed(4), '1.5708');
      expect(policy.angleOffsetForIndex(1).toStringAsFixed(4), '4.7124');
    });

    test('允许重复时禁用集合不随抽取变化（由页面控制）', () {
      final wheel = buildWheel(allowDuplicates: true);
      expect(wheel.allowDuplicates, isTrue);
      expect(WheelPickPolicy(wheel, wheel.layers.first, {}).remainingCount, 2);
    });
  });

  group('转盘模板', () {
    test('内置模板含多子转盘与表情选项，且按分类分组', () {
      final templates = defaultWheelTemplates();
      expect(templates.length, greaterThanOrEqualTo(10));
      expect(
        templates.map((t) => t.category).toSet(),
        containsAll(['热门', '美食', '娱乐', '学习', '生活', '决策']),
      );
      final multi = templates.firstWhere((t) => t.name == '聚餐全流程');
      expect(multi.layers.length, 3);
      expect(multi.layers.first.options.first.emoji, isNotEmpty);
    });

    test('从模板创建的是深拷贝，修改新转盘不污染模板', () {
      final template = defaultWheelTemplates().first;
      final wheel = template.toWheel();
      wheel.layers.first.options.first =
          wheel.layers.first.options.first.copyWith(label: '改过了');
      expect(template.layers.first.options.first.label, isNot('改过了'));
      expect(wheel.id, isNull);
    });

    test('模板按标签筛选语义正确', () {
      final templates = defaultWheelTemplates();
      final selected = {'美食'};
      final visible = templates.where((t) => selected.every(t.tags.contains)).toList();
      expect(visible, isNotEmpty);
      expect(visible.every((t) => t.tags.contains('美食')), isTrue);
    });
  });
}
