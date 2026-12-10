import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';

/// 屏幕旋转角（度）：0 / 90 / 180 / 270。
/// 由 ReadingApp 在启动与屏幕尺寸变化（旋转）时从原生层刷新。
final screenRotationProvider = StateProvider<int>((ref) => 0);

/// 读取原生 Display.getRotation()，返回 0/90/180/270。
class DisplayRotation {
  static const MethodChannel _channel =
      MethodChannel('com.wrz.reading_flutter/display');

  static Future<int> read() async {
    try {
      final value = await _channel.invokeMethod<int>('getRotation');
      return value ?? 0;
    } catch (_) {
      return 0;
    }
  }
}

/// 旋转角 → 充电口是否在屏幕右侧（纯逻辑，便于单测）。
/// 约定：设备充电口位于自然竖屏的底部（绝大多数手机/平板如此）。
/// - 90°：设备逆时针转，充电口转到屏幕右侧 → Rail 靠右。
/// - 270°：设备顺时针转，充电口转到屏幕左侧 → Rail 靠左。
/// 其它角度返回 null，交由调用方按摄像头挖孔安全区兜底。
bool? chargePortOnRightByRotation(int rotation) {
  if (rotation == 90) return true;
  if (rotation == 270) return false;
  return null;
}

/// 横屏导航 Rail 是否停靠在屏幕右侧（充电口侧）。
/// 先用旋转角判断，读不到时按左右安全区兜底：挖孔/摄像头一侧的对面即充电口侧。
bool chargePortOnRight(BuildContext context, int rotation) {
  final byRotation = chargePortOnRightByRotation(rotation);
  if (byRotation != null) return byRotation;
  final pad = MediaQuery.viewPaddingOf(context);
  if (pad.left > pad.right) return true;
  if (pad.right > pad.left) return false;
  return false; // 兜底默认左侧，与历史行为一致。
}

/// 横屏内容区的安全区补白：只在摄像头挖孔侧避让，另一侧留给 Rail。
/// Rail 靠右（充电口侧）→ 摄像头在左，补左；Rail 靠左 → 摄像头在右，补右。
/// 抽成纯函数便于单测，避免 NavigationRail 内部 SafeArea 把挖孔侧宽度吞进 Rail。
EdgeInsets railContentSafePadding({
  required bool railOnRight,
  required EdgeInsets viewPadding,
}) =>
    railOnRight
        ? EdgeInsets.only(left: viewPadding.left)
        : EdgeInsets.only(right: viewPadding.right);
