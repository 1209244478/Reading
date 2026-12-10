import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/router/app_router.dart';
import 'core/shell/display_rotation.dart';
import 'core/theme/app_theme.dart';
import 'features/cast/cast_receiver_service.dart';

/// 应用根组件。主题跟随系统，路由由 go_router 统一管理。
/// 同时托管全局投屏接收服务：App 生命周期内始终接收，不随页面切换停止。
class ReadingApp extends ConsumerStatefulWidget {
  const ReadingApp({super.key});

  @override
  ConsumerState<ReadingApp> createState() => _ReadingAppState();
}

class _ReadingAppState extends ConsumerState<ReadingApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 触发全局接收服务创建；首次 read 后自动开启接收端。
    ref.read(castReceiverServiceProvider);
    _refreshRotation();
  }

  /// 读取屏幕旋转角，供横屏导航停靠到充电口侧。
  Future<void> _refreshRotation() async {
    final rotation = await DisplayRotation.read();
    if (!mounted) return;
    ref.read(screenRotationProvider.notifier).state = rotation;
  }

  @override
  void didChangeMetrics() {
    // 屏幕旋转会触发 metrics 变化，重新读取旋转角。
    super.didChangeMetrics();
    _refreshRotation();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(castReceiverServiceProvider).onResume();
      _refreshRotation();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    return MaterialApp.router(
      title: '妙妙小工具',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ThemeMode.system,
      routerConfig: router,
      builder: (context, child) {
        // 全局字号不随系统缩放剧烈变化，保证 TV 大屏一致性。
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(
              textScaler:
                  TextScaler.linear(mq.textScaler.scale(1).clamp(0.9, 1.3))),
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
  }
}
