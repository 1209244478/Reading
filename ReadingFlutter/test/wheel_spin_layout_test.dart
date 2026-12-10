import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reading_flutter/features/wheel/wheel_spin_page.dart';

void main() {
  testWidgets('竖屏滚动列表中的转盘有明确的正方形尺寸', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              WheelSpinLayout.squareWheel(
                const SizedBox(
                  key: Key('wheel-area'),
                  width: double.infinity,
                  height: double.infinity,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final size = tester.getSize(find.byKey(const Key('wheel-area')));
    expect(size.width, greaterThan(100));
    expect(size.height, closeTo(size.width, 1));
  });

  testWidgets('窄屏时转盘宽度跟随屏幕且不超过屏幕宽', (tester) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              WheelSpinLayout.squareWheel(
                const SizedBox(
                  key: Key('wheel-area'),
                  width: double.infinity,
                  height: double.infinity,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final size = tester.getSize(find.byKey(const Key('wheel-area')));
    expect(size.width, lessThanOrEqualTo(320));
    expect(size.width, greaterThan(100));
    expect(size.height, closeTo(size.width, 1));
  });
}
