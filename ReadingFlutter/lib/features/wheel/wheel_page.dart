import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_tokens.dart';
import '../../data/models.dart';
import '../../data/repositories.dart';

/// 转盘首页 = 我的转盘列表，支持按标签筛选。
class WheelPage extends ConsumerStatefulWidget {
  const WheelPage({super.key});

  @override
  ConsumerState<WheelPage> createState() => _WheelPageState();
}

class _WheelPageState extends ConsumerState<WheelPage> {
  final Set<String> _selectedTags = {};

  @override
  Widget build(BuildContext context) {
    final wheelsAsync = ref.watch(wheelsProvider);
    final tagsAsync = ref.watch(wheelTagsProvider);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('我的转盘'),
        actions: [
          IconButton(
            tooltip: '转盘模板',
            icon: const Icon(Icons.grid_view_outlined),
            onPressed: () => context.push('/wheel/templates'),
          ),
          IconButton(
            tooltip: '新建转盘',
            icon: const Icon(Icons.add_circle_outline),
            onPressed: () => context.push('/wheel/edit/new'),
          ),
        ],
      ),
      body: wheelsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('加载失败: $e')),
        data: (wheels) {
          final tags = tagsAsync.value ?? const <String>[];
          final visible = _selectedTags.isEmpty
              ? wheels
              : wheels
                  .where((w) => _selectedTags.every(w.tags.contains))
                  .toList();

          return Column(
            children: [
              if (tags.isNotEmpty)
                SizedBox(
                  height: 56,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceMd),
                    scrollDirection: Axis.horizontal,
                    itemCount: tags.length + 1,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return FilterChip(
                          label: const Text('全部'),
                          selected: _selectedTags.isEmpty,
                          onSelected: (_) => setState(() => _selectedTags.clear()),
                        );
                      }
                      final tag = tags[index - 1];
                      return FilterChip(
                        label: Text('# $tag'),
                        selected: _selectedTags.contains(tag),
                        onSelected: (_) => setState(() {
                          if (_selectedTags.contains(tag)) {
                            _selectedTags.remove(tag);
                          } else {
                            _selectedTags.add(tag);
                          }
                        }),
                      );
                    },
                  ),
                ),
              Expanded(
                child: visible.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.autorenew_outlined,
                                size: 72, color: theme.colorScheme.outline),
                            const SizedBox(height: AppTokens.spaceMd),
                            Text(wheels.isEmpty ? '还没有转盘' : '这个标签下没有转盘'),
                            const SizedBox(height: AppTokens.spaceLg),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                FilledButton.icon(
                                  onPressed: () => context.push('/wheel/edit/new'),
                                  icon: const Icon(Icons.add),
                                  label: const Text('新建转盘'),
                                ),
                                const SizedBox(width: AppTokens.spaceSm),
                                OutlinedButton.icon(
                                  onPressed: () => context.push('/wheel/templates'),
                                  icon: const Icon(Icons.grid_view_outlined),
                                  label: const Text('挑个模板'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.all(AppTokens.spaceMd),
                        itemCount: visible.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (context, index) =>
                            _WheelCard(wheel: visible[index]),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _WheelCard extends StatelessWidget {
  const _WheelCard({required this.wheel});

  final Wheel wheel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final optionCount = wheel.layers.fold<int>(0, (sum, l) => sum + l.options.length);
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          child: Text(
            wheel.emoji.isEmpty ? '🎲' : wheel.emoji,
            style: const TextStyle(fontSize: 24),
          ),
        ),
        title: Text(wheel.title, style: theme.textTheme.titleMedium),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (wheel.subtitle.isNotEmpty) Text(wheel.subtitle),
            const SizedBox(height: 4),
            Text('${wheel.layers.length} 个子转盘 · $optionCount 个选项'),
            if (wheel.tags.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(
                  spacing: 4,
                  children: wheel.tags
                      .map((t) => Chip(
                            label: Text(t),
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ))
                      .toList(),
                ),
              ),
          ],
        ),
        trailing: IconButton(
          tooltip: '编辑',
          icon: const Icon(Icons.edit_outlined),
          onPressed: () => context.push('/wheel/edit/${wheel.id}'),
        ),
        onTap: () => context.push('/wheel/view/${wheel.id}'),
        onLongPress: () async {
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('删除转盘'),
              content: Text('确定删除「${wheel.title}」吗？'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('取消')),
                FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('删除')),
              ],
            ),
          );
          if (confirmed != true || !context.mounted) return;
          final container = ProviderScope.containerOf(context);
          await container.read(libraryRepositoryProvider).deleteWheel(wheel.id!);
          if (!context.mounted) return;
          container.invalidate(wheelsProvider);
          container.invalidate(wheelTagsProvider);
        },
      ),
    );
  }
}
