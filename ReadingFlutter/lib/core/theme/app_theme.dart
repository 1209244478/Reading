import 'package:flutter/material.dart';
import 'app_tokens.dart';

/// 全局主题：由设计令牌驱动，支持系统深色模式。
class AppTheme {
  AppTheme._();

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final brand = isDark ? AppTokens.brandDark : AppTokens.brandLight;
    final accent = isDark ? AppTokens.accentDark : AppTokens.accentLight;

    final scheme = ColorScheme.fromSeed(
      seedColor: brand,
      brightness: brightness,
      secondary: accent,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        titleTextStyle: TextStyle(
          fontSize: AppTokens.fontTitle,
          fontWeight: FontWeight.w500,
          color: scheme.onSurface,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: scheme.surfaceContainerHighest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(88, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTokens.radiusMd),
          ),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        elevation: 0,
        backgroundColor: scheme.surfaceContainerLow,
      ),
      textTheme: TextTheme(
        displayLarge: TextStyle(fontSize: AppTokens.fontDisplay, fontWeight: FontWeight.w500),
        headlineMedium: TextStyle(fontSize: AppTokens.fontHeadline, fontWeight: FontWeight.w500),
        titleLarge: TextStyle(fontSize: AppTokens.fontTitle, fontWeight: FontWeight.w500),
        bodyLarge: const TextStyle(fontSize: AppTokens.fontBody),
        bodyMedium: const TextStyle(fontSize: AppTokens.fontBody),
        labelSmall: const TextStyle(fontSize: AppTokens.fontCaption),
      ),
    );
  }
}
