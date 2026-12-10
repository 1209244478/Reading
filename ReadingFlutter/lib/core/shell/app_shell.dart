import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../theme/app_tokens.dart';
import '../theme/responsive.dart';
import '../tv/tv_theme.dart';
import '../tv/tv_widgets.dart';
import 'display_rotation.dart';

/// TV 模式全局快捷键：返回键（遥控器 ESC）由系统处理，
/// 这里只澄清 TV 需要使用焦点导航而非触摸。
class TvFocusRoot extends StatelessWidget {
  const TvFocusRoot({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: const {
        // 遥控器 OK 键在 Flutter 中映射为 select
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      },
      child: FocusTraversalGroup(
        policy: OrderedTraversalPolicy(),
        child: child,
      ),
    );
  }
}

/// 应用导航壳：手机/平板用底部 NavigationBar，TV 用左侧 NavigationRail（遥控器友好）。
class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  static const _destinations = [
    (path: '/shelf', icon: Icons.local_library_outlined, active: Icons.local_library, label: '书架'),
    (path: '/wheel', icon: Icons.autorenew_outlined, active: Icons.autorenew, label: '转盘'),
    (path: '/random', icon: Icons.shuffle_outlined, active: Icons.shuffle, label: '随机'),
    (path: '/settings', icon: Icons.settings_outlined, active: Icons.settings, label: '设置'),
  ];

  int get _currentIndex {
    final idx = _destinations.indexWhere((d) => location.startsWith(d.path));
    return idx < 0 ? 0 : idx;
  }

  void _onNavigate(BuildContext context, int index) {
    if (index == _currentIndex) return;
    context.go(_destinations[index].path);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final formFactor = _formFactorOf(context);
    final isTv = formFactor == DeviceFormFactor.tv;
    // 参考原应用：手机/平板横屏时垂直空间紧张，改用窄导航Rail，
    // 把底部让给内容；竖屏仍用底部 NavigationBar。TV 沿用专用粗野主义侧栏。
    final useRail = isTv || Responsive.isLandscape(context);

    // 横屏 Rail 停靠到设备物理充电口一侧：设备左右翻转时 Rail 随之换边。
    final onRight = useRail && !isTv
        ? chargePortOnRight(context, ref.watch(screenRotationProvider))
        : false;
    final body = isTv
        ? TvFocusRoot(child: _tvBody(context))
        : useRail
            ? _phoneRailBody(context, railOnRight: onRight)
            : child;
    return Scaffold(
      body: body,
      bottomNavigationBar: useRail
          ? null
          : NavigationBar(
              selectedIndex: _currentIndex,
              onDestinationSelected: (i) => _onNavigate(context, i),
              destinations: _destinations
                  .map((d) => NavigationDestination(
                        icon: Icon(d.icon),
                        selectedIcon: Icon(d.active),
                        label: d.label,
                      ))
                  .toList(),
            ),
    );
  }

  /// 横屏手机/平板的紧凑导航：扁平图标 + 文字，宽度固定不挤占内容。
  /// [railOnRight] 决定 Rail 停靠左还是右，用于始终贴近设备物理充电口侧。
  Widget _phoneRailBody(BuildContext context, {required bool railOnRight}) {
    // NavigationRail 内部固定 SafeArea(left: true, right: false)（LTR），
    // 即使把它放到右侧，也会把左侧摄像头/系统栏安全区吞进自身宽度，
    // 造成 rotation=90° 时 Rail 明显比 270° 宽、内容区被挤窄。
    // 这里先移除左右 padding，再只把安全区补到真正需要避让摄像头的内容侧。
    final rail = MediaQuery.removePadding(
      context: context,
      removeLeft: true,
      removeRight: true,
      child: NavigationRail(
        selectedIndex: _currentIndex,
        onDestinationSelected: (i) => _onNavigate(context, i),
        labelType: NavigationRailLabelType.all,
        groupAlignment: -0.9,
        destinations: _destinations
            .map((d) => NavigationRailDestination(
                  icon: Icon(d.icon),
                  selectedIcon: Icon(d.active),
                  label: Text(d.label),
                ))
            .toList(),
      ),
    );
    final divider = const VerticalDivider(width: 1, thickness: 1);
    // Rail 靠右（充电口侧）时摄像头挖孔在左，内容左侧避让；靠左时反之。
    final contentPadding = railContentSafePadding(
      railOnRight: railOnRight,
      viewPadding: MediaQuery.viewPaddingOf(context),
    );
    final content = Expanded(
      child: Padding(padding: contentPadding, child: child),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: railOnRight
          ? [content, divider, rail]
          : [rail, divider, content],
    );
  }

  Widget _tvBody(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          width: 220,
          color: TvTokens.paper,
          padding: const EdgeInsets.all(AppTokens.spaceMd),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppTokens.spaceLg),
                child: Text(
                  '妙妙小工具',
                  style: TextStyle(
                    color: TvTokens.ink,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              ..._destinations.asMap().entries.map((entry) => Padding(
                    padding: const EdgeInsets.only(bottom: AppTokens.spaceSm),
                    child: TvActionChip(
                      label: entry.value.label,
                      icon: entry.key == _currentIndex
                          ? entry.value.active
                          : entry.value.icon,
                      accent: TvTokens.yellow,
                      autofocus: entry.key == 0,
                      onPressed: () => _onNavigate(context, entry.key),
                    ),
                  )),
            ],
          ),
        ),
        Container(width: 4, color: TvTokens.ink),
        Expanded(child: child),
      ],
    );
  }

  /// 宽度 >= 1200 视为 TV；>= 600 视为平板。
  DeviceFormFactor _formFactorOf(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (width >= 1200) return DeviceFormFactor.tv;
    if (width >= 600) return DeviceFormFactor.tablet;
    return DeviceFormFactor.phone;
  }
}
