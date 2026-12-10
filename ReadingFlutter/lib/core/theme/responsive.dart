import 'package:flutter/material.dart';

/// 响应式布局辅助：统一横屏 / 平板 / TV 判断，供各页面横屏适配使用。
/// 参考原应用：横屏时走左右分栏、网格列数增加、底部栏让位给侧边导航。
class Responsive {
  const Responsive._();

  static bool isLandscape(BuildContext context) =>
      MediaQuery.orientationOf(context) == Orientation.landscape;

  static bool isTablet(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= 600;

  static bool isTv(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= 1200;

  /// 书架合集网格列数：横屏/平板增加列数，利用横向空间。
  static int shelfColumns(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final landscape = isLandscape(context);
    if (width >= 1200) return landscape ? 7 : 6;
    if (width >= 600) return landscape ? 5 : 4;
    return landscape ? 4 : 3;
  }

  /// 合集内漫画网格列数：横屏/平板增加列数。
  static int comicColumns(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final landscape = isLandscape(context);
    if (width >= 1200) return 9;
    if (width >= 600) return landscape ? 6 : 5;
    return landscape ? 4 : 3;
  }
}
