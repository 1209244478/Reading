import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../bridge/core_facade.dart';
import '../../core/theme/app_tokens.dart';
import '../../data/cache_cleanup_service.dart';
import '../../data/models.dart';
import '../../data/repositories.dart';

/// 设置页。V1 只有主题与内核状态；下载/投屏入口在 V2/V3 启用。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  int? _cacheBytes;

  @override
  void initState() {
    super.initState();
    _refreshCacheSize();
  }

  Future<void> _refreshCacheSize() async {
    final bytes = await ref.read(cacheCleanupProvider).totalSize();
    if (mounted) setState(() => _cacheBytes = bytes);
  }

  Future<void> _showTitleLinesSheet(int current) async {
    const options = <int>[2, 3, 4, 0];
    final picked = await showModalBottomSheet<int>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(AppTokens.spaceMd),
              child: Text('漫画名显示行数',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ),
            ...options.map(
              (lines) => ListTile(
                title: Text(DisplaySettings.titleLinesLabel(lines)),
                trailing: current == lines
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(ctx, lines),
              ),
            ),
          ],
        ),
      ),
    );
    if (picked == null) return;
    final meta = picked == 0 ? 'all' : '$picked';
    await ref
        .read(libraryRepositoryProvider)
        .setMeta(DisplaySettings.titleLinesKey, meta);
    ref.invalidate(titleLinesProvider);
  }

  Future<void> _clearAllCache() async {
    final size = CacheCleanupService.formatBytes(_cacheBytes ?? 0);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理缓存'),
        content: Text('将清除约 $size 的 zip 解压与文件读取临时缓存。\n'
            '已下载的文件和导入的漫画不会被删除。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('清理')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final freed = await ref.read(cacheCleanupProvider).clearAll();
    await _refreshCacheSize();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(freed == 0
                ? '没有需要清理的缓存'
                : '已清理 ${CacheCleanupService.formatBytes(freed)} 缓存')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final core = ref.watch(coreProvider);
    final isDark = theme.brightness == Brightness.dark;
    final titleLines = ref.watch(titleLinesProvider).valueOrNull ?? 2;
    final cacheLabel = _cacheBytes == null
        ? '正在统计…'
        : '${CacheCleanupService.formatBytes(_cacheBytes!)} · zip 解压 / 文件读取缓存';

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.all(AppTokens.spaceMd),
        children: [
          _Section(title: '通用', children: [
            SwitchListTile(
              title: const Text('深色模式'),
              subtitle: const Text('跟随系统可在系统设置中修改'),
              value: isDark,
              onChanged: null, // V1 跟随系统；V2 加入用户覆盖
            ),
            ListTile(
              leading: const Icon(Icons.format_line_spacing),
              title: const Text('漫画名显示行数'),
              subtitle: Text(DisplaySettings.titleLinesLabel(titleLines)),
              onTap: () => _showTitleLinesSheet(titleLines),
            ),
            const ListTile(
              title: Text('转盘旋转时长'),
              subtitle: Text('在转盘编辑页调整'),
            ),
          ]),
          const SizedBox(height: AppTokens.spaceMd),
          _Section(title: '内核', children: [
            ListTile(
              title: const Text('Rust 内核状态'),
              subtitle: Text(
                  core.nativeReady ? '已加载 · 使用原生加速' : '未编译 · 使用 Dart 降级实现'),
              trailing: Icon(
                core.nativeReady ? Icons.check_circle : Icons.info_outline,
                color: core.nativeReady ? Colors.green : Colors.orange,
              ),
            ),
          ]),
          const SizedBox(height: AppTokens.spaceMd),
          _Section(title: '内容', children: [
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: const Text('下载列表'),
              subtitle: const Text('断点续传 · 进度管理'),
              onTap: () => context.push('/downloads'),
            ),
            ListTile(
              leading: const Icon(Icons.cleaning_services_outlined),
              title: const Text('清理全部缓存'),
              subtitle: Text(cacheLabel),
              onTap: _clearAllCache,
            ),
            ListTile(
              leading: const Icon(Icons.cast_connected),
              title: const Text('投屏控制'),
              subtitle: const Text('前进 / 后退 / 进度 / 暂停 / 结束投屏'),
              onTap: () => context.push('/cast/control'),
            ),
            ListTile(
              leading: const Icon(Icons.cast_outlined),
              title: const Text('接收投屏'),
              subtitle: const Text('WrzCast · 允许其他设备投屏到本机'),
              onTap: () => context.push('/cast/receiver'),
            ),
            ListTile(
              leading: const Icon(Icons.history),
              title: const Text('导入旧版数据'),
              subtitle: const Text('从旧版 Room 数据库迁移'),
              onTap: () => context.push('/migrate'),
            ),
          ]),
          const SizedBox(height: AppTokens.spaceLg),
          Center(
            child: Text(
              '妙妙小工具 · Rust + Flutter 重构版\nV2.0.0',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppTokens.spaceMd,
              AppTokens.spaceMd,
              AppTokens.spaceMd,
              AppTokens.spaceXs,
            ),
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
          ...children,
        ],
      ),
    );
  }
}
