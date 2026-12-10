import 'package:flutter/material.dart';

/// TV 端「新粗野主义」设计令牌，对应旧项目 colors_tv.xml / TvColors。
/// 与手机端 Material 主题分离，通过 TvScope 局部应用。
class TvTokens {
  TvTokens._();

  static const Color ink = Color(0xFF111111);
  static const Color paper = Color(0xFFF4F1EA);
  static const Color muted = Color(0xFF8A8578);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color surfaceAlt = Color(0xFFE8E4DA);
  static const Color yellow = Color(0xFFFFD400);
  static const Color pink = Color(0xFFFF5C8A);
  static const Color cyan = Color(0xFF00D5C8);
  static const Color lime = Color(0xFFB8E632);
  static const Color orange = Color(0xFFFF8A3D);

  static const double focusScale = 1.045;
  static const double cardRadius = 4; // 粗野主义：近直角
  static const Duration focusMotion = Duration(milliseconds: 120);
}
