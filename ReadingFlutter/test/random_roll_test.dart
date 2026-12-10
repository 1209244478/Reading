import 'package:flutter_test/flutter_test.dart';
import 'package:reading_flutter/features/random/random_page.dart';

void main() {
  group('随机数/抛硬币滚动节奏', () {
    test('默认滚动 10 次，间隔 200ms', () {
      expect(rollRhythm.times, 10);
      expect(rollRhythm.interval, const Duration(milliseconds: 200));
      expect(rollRhythm.totalDuration, const Duration(seconds: 2));
    });

    test('第 10 次才算最终结果，前 9 次仍在滚动', () {
      for (var i = 1; i < 10; i++) {
        expect(rollRhythm.isFinal(i), false, reason: '第 $i 次还在滚动');
      }
      expect(rollRhythm.isFinal(10), true);
      expect(rollRhythm.isFinal(11), true);
    });
  });
}
