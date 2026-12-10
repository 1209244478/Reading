import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_tokens.dart';
import '../../core/theme/responsive.dart';
import '../../core/tv/tv_widgets.dart';
import '../../data/models.dart';
import '../../data/repositories.dart';

/// 书架首页：合集网格 + 导入入口 + 搜索。
class ShelfPage extends ConsumerStatefulWidget {
  const ShelfPage({super.key});

  @override
  ConsumerState<ShelfPage> createState() => _ShelfPageState();
}

class _ShelfPageState extends ConsumerState<ShelfPage> {
  final _searchController = TextEditingController();
  String _query = '';
  bool _selectMode = false;
  final Set<int> _selected = {};

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final collectionsAsync = ref.watch(collectionsProvider);
    final columns = Responsive.shelfColumns(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('我的书架'),
        actions: [
          if (_selectMode)
            TextButton(
              onPressed: () => setState(() {
                _selectMode = false;
                _selected.clear();
              }),
              child: const Text('完成'),
            ),
        ],
      ),
      body: collectionsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('加载失败: $e')),
        data: (all) {
          // 查询串的小写只算一次，避免每个合集重复 toLowerCase。
          final q = _query.toLowerCase();
          final visible =
              q.isEmpty ? all : all.where((c) => c.name.toLowerCase().contains(q)).toList();
          if (visible.isEmpty) {
            return _EmptyShelf(onImport: _showCreateDialog);
          }
          return GridView.builder(
            padding: const EdgeInsets.all(AppTokens.spaceMd),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              childAspectRatio: 0.78,
              crossAxisSpacing: AppTokens.spaceMd,
              mainAxisSpacing: AppTokens.spaceMd,
            ),
            itemCount: visible.length,
            itemBuilder: (context, index) => _CollectionCard(
              collection: visible[index],
              selectMode: _selectMode,
              selected: _selected.contains(visible[index].id),
              onTap: () {
                if (_selectMode) {
                  final id = visible[index].id;
                  if (id == null || id <= 0) return;
                  setState(() {
                    if (_selected.contains(id)) {
                      _selected.remove(id);
                    } else {
                      _selected.add(id);
                    }
                  });
                  return;
                }
                context.push('/collection/${visible[index].id}',
                    extra: visible[index].name);
              },
              onLongPress: () {
                if ((visible[index].id ?? 0) <= 0) return;
                setState(() => _selectMode = true);
              },
            ),
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _showCreateDialog,
        child: const Icon(Icons.add),
      ),
    );
  }

  void _showCreateDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建合集'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: '输入合集名称'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () async {
              final name = controller.text.trim();
              if (name.isEmpty) return;
              await ref.read(libraryRepositoryProvider).createCollection(name);
              ref.invalidate(collectionsProvider);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('创建'),
          ),
        ],
      ),
    );
  }
}

final collectionsProvider = FutureProvider<List<Collection>>((ref) async {
  final repo = ref.watch(libraryRepositoryProvider);
  final real = await repo.watchCollections();
  // 「全部」包含未分类漫画，数量用 COUNT(*) 单次查询；
  // 旧实现调用 allComics() 反序列化整张表只为取 length，数据量大时浪费明显。
  final total = await repo.countComics();
  return [
    Collection(id: -1, name: '全部', createdAt: 0, comicCount: total),
    ...real,
  ];
});

class _CollectionCard extends StatelessWidget {
  const _CollectionCard({
    required this.collection,
    required this.selectMode,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final Collection collection;
  final bool selectMode;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isTv = MediaQuery.sizeOf(context).width >= 1200;
    final content = Semantics(
      selected: selected,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        child: Card(
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            side: selected
                ? BorderSide(color: theme.colorScheme.primary, width: 2)
                : BorderSide.none,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Container(
                  color: theme.colorScheme.surfaceContainerHighest,
                  child: const Icon(Icons.auto_stories_outlined, size: 48),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(AppTokens.spaceSm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      collection.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: AppTokens.spaceXs),
                    Text(
                      '${collection.comicCount} 本',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return isTv ? TvFocusCard(child: content, onTap: onTap) : content;
  }
}

class _EmptyShelf extends StatelessWidget {
  const _EmptyShelf({required this.onImport});
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.local_library_outlined,
              size: 72, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: AppTokens.spaceMd),
          const Text('书架空空如也'),
          const SizedBox(height: AppTokens.spaceSm),
          Text(
            '点击右下角按钮，创建一个新的合集',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
          const SizedBox(height: AppTokens.spaceLg),
          FilledButton.icon(
            onPressed: onImport,
            icon: const Icon(Icons.create_new_folder_outlined),
            label: const Text('新建合集'),
          ),
        ],
      ),
    );
  }
}
