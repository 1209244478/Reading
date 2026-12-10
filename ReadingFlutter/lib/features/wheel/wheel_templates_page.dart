import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_tokens.dart';
import '../../data/models.dart';
import '../../data/repositories.dart';

/// 转盘模板库：按分类分组，点击模板进入编辑页，保存后才创建转盘。
class WheelTemplatesPage extends ConsumerWidget {
  const WheelTemplatesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(wheelTemplatesProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('转盘模板'),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh_outlined),
            onPressed: () => ref.invalidate(wheelTemplatesProvider),
          ),
        ],
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('加载失败: $e')),
        data: (templates) {
          if (templates.isEmpty) {
            return const Center(child: Text('暂无模板'));
          }
          final groups = <String, List<WheelTemplate>>{};
          for (final t in templates) {
            groups.putIfAbsent(t.category, () => []).add(t);
          }
          return ListView(
            padding: const EdgeInsets.all(AppTokens.spaceMd),
            children: [
              for (final entry in groups.entries) ...[
                Padding(
                  padding:
                      const EdgeInsets.symmetric(vertical: AppTokens.spaceSm),
                  child: Text(
                    entry.key,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                ...entry.value.map(
                  (t) => Card(
                    child: ListTile(
                      leading: CircleAvatar(
                        child:
                            Text(t.emoji, style: const TextStyle(fontSize: 22)),
                      ),
                      title: Text(t.name),
                      subtitle: Text(
                        [
                          if (t.subtitle.isNotEmpty) t.subtitle,
                          '${t.layers.length} 个子转盘',
                          if (t.tags.isNotEmpty)
                            t.tags.map((x) => '#$x').join(' '),
                        ].join(' · '),
                      ),
                      trailing: const Icon(Icons.edit_note_outlined),
                      onTap: () => context.push('/wheel/edit/template/${t.id}'),
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
