import 'package:flutter_test/flutter_test.dart';

import 'package:reading_flutter/bridge/core_facade.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Dart 降级内核', () {
    test('自然排序：第2话排在第10话之前', () {
      final facade = CoreFacade(preferNative: false);
      expect(facade.naturalCompare('第2话', '第10话'), lessThan(0));
      expect(facade.naturalCompare('第10话', '第2话'), greaterThan(0));
      final list = ['第10话', '第2话', '第1话'];
      list.sort(facade.naturalCompare);
      expect(list, ['第1话', '第2话', '第10话']);
    });

    test('权重为 0 的选项不会被抽中', () {
      final facade = CoreFacade(preferNative: false);
      final picked = facade.weightedPick([
        {'label': '禁用', 'weight': 0},
        {'label': '唯一', 'weight': 1},
      ], seed: 1);
      expect(picked['label'], '唯一');
    });

    test('全部禁用返回空结果', () {
      final facade = CoreFacade(preferNative: false);
      final picked = facade.weightedPick([
        {'label': 'A', 'weight': 0},
      ], seed: 1);
      expect(picked['index'], isNull);
    });

    test('随机数在指定范围内', () {
      final facade = CoreFacade(preferNative: false);
      final nums = facade.randomInts(min: 1, max: 6, count: 50, seed: 7);
      expect(nums.length, 50);
      expect(nums.every((n) => n >= 1 && n <= 6), isTrue);
    });

    test('相同种子结果一致', () {
      final a = CoreFacade(preferNative: false).randomInts(min: 1, max: 100, count: 10, seed: 99);
      final b = CoreFacade(preferNative: false).randomInts(min: 1, max: 100, count: 10, seed: 99);
      expect(a, b);
    });
  });
}
