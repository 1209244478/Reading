import 'package:flutter/material.dart';

/// 设计令牌：全 App 所有颜色/字号/间距/圆角都从这里取，禁止硬编码色值。
/// 遵循 UI 迭代方法论：品牌色变更只改这里，并登记到迭代日志。

class AppTokens {
  AppTokens._();

  // ── 品牌色（light） ────────────────────────────────
  static const Color brandLight = Color(0xFFE45D5D);
  static const Color brandDark = Color(0xFFFF8A80);
  static const Color accentLight = Color(0xFF5B7CFA);
  static const Color accentDark = Color(0xFF8CA3FF);

  // ── 语义色（通过 ColorScheme 派生，见 app_theme.dart） ──

  // ── 字号 ──────────────────────────────────────────
  static const double fontDisplay = 34;
  static const double fontHeadline = 24;
  static const double fontTitle = 18;
  static const double fontBody = 14;
  static const double fontCaption = 12;

  // ── 间距（4 的倍数） ──────────────────────────────
  static const double spaceXs = 4;
  static const double spaceSm = 8;
  static const double spaceMd = 16;
  static const double spaceLg = 24;
  static const double spaceXl = 32;

  // ── 圆角 ──────────────────────────────────────────
  static const double radiusSm = 8;
  static const double radiusMd = 12;
  static const double radiusLg = 20;
  static const double radiusXl = 28;

  // ── 动效 ──────────────────────────────────────────
  static const Duration motionFast = Duration(milliseconds: 150);
  static const Duration motionNormal = Duration(milliseconds: 280);
}

/// 设备形态：手机 / 平板 / 电视。用于响应式布局分支。
enum DeviceFormFactor { phone, tablet, tv }

extension DeviceFormFactorX on DeviceFormFactor {
  bool get isTv => this == DeviceFormFactor.tv;
  bool get isTablet => this == DeviceFormFactor.tablet;
  bool get isCompact => this == DeviceFormFactor.phone;
}
