import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/theme/app_tokens.dart';
import '../../core/theme/responsive.dart';
import '../../data/cache_cleanup_service.dart';
import '../../data/local_import_service.dart';
import '../../data/models.dart';
import '../../data/repositories.dart';
import '../../data/saf_storage.dart';
import '../reader/reader_chapters.dart' show naturalCompareText;
import '../shelf/shelf_page.dart' show collectionsProvider;

final comicsProvider =
    FutureProvider.family<List<Comic>, int>((ref, collectionId) async {
  final repo = ref.watch(libraryRepositoryProvider);
  if (collectionId == -1) return repo.allComics();
  if (collectionId == -2) return repo.comicsInCollection(null);
  return repo.comicsInCollection(collectionId);
});

/// 合集详情：漫画列表 + 本地导入 + 批量操作（含移动到其它合集）。
class CollectionDetailPage extends ConsumerStatefulWidget {
  const CollectionDetailPage({
    super.key,
    required this.collectionId,
    required this.collectionName,
  });

  final int collectionId;
  final String collectionName;

  @override
  ConsumerState<CollectionDetailPage> createState() =>
      _CollectionDetailPageState();
}

class _MoveTarget {
  const _MoveTarget(this.id, this.label);
  final int? id;
  final String label;
}

class _CollectionDetailPageState extends ConsumerState<CollectionDetailPage> {
  bool _selectMode = false;
  final Set<int> _selected = <int>{};
  String _sortMode = 'recent';

  List<Comic> _sorted(List<Comic> comics) {
    final list = List<Comic>.from(comics);
    switch (_sortMode) {
      case 'name':
        list.sort((a, b) => naturalCompareText(a.title, b.title));
      case 'added':
        list.sort((a, b) => (b.id ?? 0).compareTo(a.id ?? 0));
      case 'progress':
        list.sort((a, b) => b.progress.compareTo(a.progress));
      case 'size':
        list.sort((a, b) => b.fileSize.compareTo(a.fileSize));
      default:
        list.sort((a, b) => b.lastRead.compareTo(a.lastRead));
    }
    return list;
  }

  void _showSortSheet() {
    const options = <MapEntry<String, String>>[
      MapEntry('recent', '最近阅读'),
      MapEntry('name', '名称'),
      MapEntry('added', '添加时间'),
      MapEntry('progress', '阅读进度'),
      MapEntry('size', '文件大小'),
    ];
    showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(AppTokens.spaceMd),
              child: Text('排序方式', style: TextStyle(fontSize: 18)),
            ),
            ...options.map(
              (o) => ListTile(
                title: Text(o.value),
                trailing: _sortMode == o.key
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(ctx, o.key),
              ),
            ),
          ],
        ),
      ),
    ).then((value) {
      if (value != null && mounted) setState(() => _sortMode = value);
    });
  }

  bool get _isAll => widget.collectionId == -1;
  bool get _isUnclassified => widget.collectionId == -2;
  bool get _isVirtual => _isAll || _isUnclassified;

  @override
  Widget build(BuildContext context) {
    final comicsAsync = ref.watch(comicsProvider(widget.collectionId));
    final titleLines = ref.watch(titleLinesProvider).valueOrNull ?? 2;
    final columns = Responsive.comicColumns(context);
    // 横屏时摄像头挖孔/系统栏会占据左右或底部安全区；本页是独立 push 路由，
    // 没有 AppShell 的 Rail 帮我们避让，网格需要自己叠加系统安全区，
    // 否则列表元素会贴到摄像头/屏幕边缘。
    final viewPadding = MediaQuery.paddingOf(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.collectionName),
        actions: [
          // 编辑模式：隐藏导入/重命名/删除合集，只保留完成与删除漫画。
          if (_selectMode) ...[
            TextButton(
              onPressed: () => setState(() {
                _selectMode = false;
                _selected.clear();
              }),
              child: const Text('完成'),
            ),
            IconButton(
              tooltip: '清理选中漫画的缓存',
              icon: const Icon(Icons.cleaning_services_outlined),
              onPressed: _selected.isEmpty ? null : _clearSelectedCache,
            ),
            IconButton(
              tooltip: '删除选中漫画',
              icon: const Icon(Icons.delete_outline),
              onPressed: _selected.isEmpty ? null : () => _deleteSelectedComics(),
            ),
          ] else ...[
            IconButton(
              tooltip: '排序',
              icon: const Icon(Icons.sort),
              onPressed: _showSortSheet,
            ),
            if (!_isVirtual) ...[
              IconButton(
                tooltip: '导入本地文件',
              icon: const Icon(Icons.file_upload_outlined),
              onPressed: () => _importLocal(context, ref),
            ),
            IconButton(
              tooltip: '远程扫码导入',
              icon: const Icon(Icons.qr_code_scanner),
              onPressed: () => context.push(
                  '/remote-import/${widget.collectionId}',
                  extra: widget.collectionName),
            ),
            IconButton(
              tooltip: '重命名',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => _rename(context, ref),
            ),
            IconButton(
              tooltip: '删除合集',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => _delete(context, ref),
            ),
            ],
          ],
        ],
      ),
      body: comicsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('加载失败: $e')),
        data: (comics) {
          final sorted = _sorted(comics);
          if (comics.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.photo_library_outlined, size: 72),
                  const SizedBox(height: AppTokens.spaceMd),
                  const Text('这里还没有漫画'),
                ],
              ),
            );
          }
          return GridView.builder(
            padding: EdgeInsets.only(
              left: AppTokens.spaceMd + viewPadding.left,
              right: AppTokens.spaceMd + viewPadding.right,
              top: AppTokens.spaceMd,
              bottom: AppTokens.spaceMd + viewPadding.bottom,
            ),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              childAspectRatio:
                  DisplaySettings.titleLinesToCardAspect(titleLines),
              crossAxisSpacing: AppTokens.spaceMd,
              mainAxisSpacing: AppTokens.spaceMd,
            ),
            itemCount: sorted.length,
            itemBuilder: (context, index) {
              final comic = sorted[index];
              // 每次进入/返回页面都重新统计，避免显示过期缓存大小。
              final cacheFuture =
                  ref.read(cacheCleanupProvider).sizeOfComic(comic);
              return _ComicTile(
                comic: comic,
                cacheFuture: cacheFuture,
                titleLines: titleLines,
                selected: _selected.contains(comic.id),
                onTap: () {
                  final id = comic.id;
                  if (id == null) return;
                  if (!_selectMode) {
                    context.push('/reader/$id');
                    return;
                  }
                  setState(() {
                    if (_selected.contains(id)) {
                      _selected.remove(id);
                    } else {
                      _selected.add(id);
                    }
                  });
                },
                onLongPress: comic.id == null
                    ? null
                    : () => setState(() {
                          _selectMode = true;
                          _selected.add(comic.id!);
                        }),
              );
            },
          );
        },
      ),
      floatingActionButton: _selectMode
          ? FloatingActionButton.extended(
              onPressed: _selected.isEmpty ? null : _moveSelected,
              icon: const Icon(Icons.drive_file_move),
              label: Text('移动到（${_selected.length}）'),
            )
          : null,
    );
  }

  Future<void> _moveSelected() async {
    final collections = (ref.read(collectionsProvider).valueOrNull ?? [])
        .where((c) => (c.id ?? 0) > 0)
        .toList();
    final target = await showModalBottomSheet<_MoveTarget>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(AppTokens.spaceMd),
              child: Text('移动到', style: TextStyle(fontSize: 18)),
            ),
            if (collections.isEmpty)
              const ListTile(
                title: Text('还没有可移动到的合集'),
                enabled: false,
              ),
            ...collections.map(
              (c) => ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(c.name),
                onTap: () => Navigator.pop(ctx, _MoveTarget(c.id, c.name)),
              ),
            ),
          ],
        ),
      ),
    );
    if (target == null || !mounted) return;
    final ids = _selected.toList();
    await ref.read(libraryRepositoryProvider).moveComics(ids, target.id);
    ref.invalidate(comicsProvider(widget.collectionId));
    ref.invalidate(comicsProvider(-1));
    ref.invalidate(comicsProvider(-2));
    for (final c in collections) {
      final id = c.id;
      if (id != null) ref.invalidate(comicsProvider(id));
    }
    ref.invalidate(collectionsProvider);
    if (mounted) {
      setState(() {
        _selectMode = false;
        _selected.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已移动 ${ids.length} 项到「${target.label}」')),
      );
    }
  }

  /// 清理选中漫画的 zip 解压缓存与 SAF 读取缓存；下次打开会自动重建。
  Future<void> _clearSelectedCache() async {
    final comics =
        ref.read(comicsProvider(widget.collectionId)).valueOrNull ?? [];
    final targets = comics
        .where((c) => c.id != null && _selected.contains(c.id))
        .toList();
    if (targets.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理缓存'),
        content: Text('将清除选中的 ${targets.length} 部漫画的解压/读取缓存，\n'
            '漫画本身不会被删除，下次打开会自动重建缓存。'),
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

    final service = ref.read(cacheCleanupProvider);
    var freed = 0;
    for (final comic in targets) {
      freed += await service.clearComic(comic);
    }
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(freed == 0
              ? '选中的漫画没有可清理的缓存'
              : '已清理 ${CacheCleanupService.formatBytes(freed)} 缓存'),
        ),
      );
    }
  }

  Future<void> _deleteSelectedComics() async {
    final ids = _selected.toList();
    if (ids.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除漫画'),
        content: Text('确定删除选中的 ${ids.length} 部漫画？此操作不可恢复。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await ref.read(libraryRepositoryProvider).deleteComics(ids);
    final collections = (ref.read(collectionsProvider).valueOrNull ?? []);
    ref.invalidate(comicsProvider(widget.collectionId));
    ref.invalidate(comicsProvider(-1));
    ref.invalidate(comicsProvider(-2));
    for (final c in collections) {
      final id = c.id;
      if (id != null) ref.invalidate(comicsProvider(id));
    }
    ref.invalidate(collectionsProvider);
    if (mounted) {
      setState(() {
        _selectMode = false;
        _selected.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已删除 ${ids.length} 部漫画')),
      );
    }
  }

  Future<void> _importLocal(BuildContext context, WidgetRef ref) async {
    final mode = await showModalBottomSheet<_ImportMode>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(AppTokens.spaceMd),
              child: Text('导入本地漫画',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ),
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: const Text('选择文件（可多选）'),
              subtitle: const Text('图片 / 压缩包 / PDF / EPUB / 视频'),
              onTap: () => Navigator.pop(ctx, _ImportMode.files),
            ),
            ListTile(
              leading: const Icon(Icons.folder_open_outlined),
              title: const Text('选择文件夹'),
              subtitle: const Text('整个漫画目录；手机受权限限制时请改用“选择文件”'),
              onTap: () => Navigator.pop(ctx, _ImportMode.directory),
            ),
          ],
        ),
      ),
    );
    if (mode == null || !context.mounted) return;

    final service = ref.read(localImportServiceProvider);
    try {
      final int count;
      if (mode == _ImportMode.files) {
        if (Platform.isAndroid) {
          // Android 走 SAF：持久化 URI 授权，只引用不复制。
          final picked = await ref.read(safStorageProvider).pickFiles();
          if (picked.isEmpty || !context.mounted) return;
          count = await _showImportProgress(
            context,
            (_) => service.importSafFiles(
              files: picked,
              collectionId: widget.collectionId,
            ),
          );
        } else {
          // 桌面端仍可用真实路径，保留原复制式导入。
          final docs = await getApplicationDocumentsDirectory();
          final root = Directory('${docs.path}/library')
            ..createSync(recursive: true);
          final result = await FilePicker.platform.pickFiles(
            allowMultiple: true,
            type: FileType.custom,
            allowedExtensions: LocalImportService.supportedExtensions,
            dialogTitle: '选择漫画文件（可多选）',
          );
          if (result == null || !context.mounted) return;
          count = await _showImportProgress(
            context,
            (onProgress) => service.importPickedFiles(
              files: result.files,
              collectionId: widget.collectionId,
              libraryRoot: root,
              onProgress: onProgress,
            ),
          );
        }
      } else {
        final path = await FilePicker.platform.getDirectoryPath(
          dialogTitle: '选择漫画文件夹',
        );
        if (path == null || !context.mounted) return;
        count = await _showImportProgress(
          context,
          (_) => service.importDirectory(
              path: path, collectionId: widget.collectionId),
        );
      }

      ref.invalidate(comicsProvider(widget.collectionId));
      ref.invalidate(comicsProvider(-1));
      ref.invalidate(comicsProvider(-2));
      ref.invalidate(collectionsProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(count == 0 ? '没有新文件可导入' : '已导入 $count 个项目')),
        );
      }
    } on LocalImportException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('导入失败：$e')));
      }
    }
  }

  Future<int> _showImportProgress(
    BuildContext context,
    Future<int> Function(void Function(int done, int total) onProgress) action,
  ) async {
    final notifier = ValueNotifier<String>('正在准备文件…');
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: ValueListenableBuilder<String>(
            valueListenable: notifier,
            builder: (_, text, __) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(width: AppTokens.spaceMd),
                Text(text),
              ],
            ),
          ),
        ),
      ),
    );
    try {
      return await action(
          (done, total) => notifier.value = '正在复制 $done/$total');
    } finally {
      notifier.dispose();
      if (context.mounted) Navigator.of(context).pop();
    }
  }

  Future<void> _rename(BuildContext context, WidgetRef ref) async {
    final controller = TextEditingController(text: widget.collectionName);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名合集'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('保存')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final name = controller.text.trim();
    if (name.isEmpty) return;
    await ref
        .read(libraryRepositoryProvider)
        .renameCollection(widget.collectionId, name);
    ref.invalidate(collectionsProvider);
    if (context.mounted) context.pop();
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除合集'),
        content: const Text('漫画会移到「未分类」，不会被删除。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await ref
        .read(libraryRepositoryProvider)
        .deleteCollection(widget.collectionId);
    ref.invalidate(collectionsProvider);
    ref.invalidate(comicsProvider(-1));
    ref.invalidate(comicsProvider(-2));
    if (context.mounted) context.pop();
  }
}

enum _ImportMode { files, directory }

class _ComicTile extends StatelessWidget {
  const _ComicTile({
    required this.comic,
    required this.cacheFuture,
    required this.titleLines,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final Comic comic;
  final Future<int> cacheFuture;
  final int titleLines;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Card(
        clipBehavior: Clip.antiAlias,
        shape: selected
            ? RoundedRectangleBorder(
                side: BorderSide(color: theme.colorScheme.primary, width: 2),
              )
            : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  comic.coverPath.isNotEmpty &&
                          File(comic.coverPath).existsSync()
                      ? Image.file(
                          File(comic.coverPath),
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) =>
                              const Icon(Icons.broken_image_outlined),
                        )
                      : Container(
                          color: theme.colorScheme.surfaceContainerHighest,
                          child: const Icon(Icons.image_outlined, size: 40),
                        ),
                  if (selected)
                    const Align(
                      alignment: Alignment.topRight,
                      child: Padding(
                        padding: EdgeInsets.all(6),
                        child: Icon(Icons.check_circle,
                            color: Colors.white, size: 28),
                      ),
                    ),
                ],
              ),
            ),
            FutureBuilder<int>(
              future: cacheFuture,
              initialData: 0,
              builder: (context, snapshot) {
                final source = File(comic.path);
                final sizeText = comic.fileSize > 0
                    ? CacheCleanupService.formatBytes(comic.fileSize)
                    : (source.existsSync()
                        ? CacheCleanupService.formatBytes(source.lengthSync())
                        : '未知');
                final cacheBytes = snapshot.data ?? 0;
                final cacheText = cacheBytes > 0
                    ? CacheCleanupService.formatBytes(cacheBytes)
                    : '0 B';
                final hint = theme.colorScheme.onSurfaceVariant;
                return Flexible(
                  child: SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.all(AppTokens.spaceSm),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(comic.title,
                              maxLines: titleLines == 0 ? null : titleLines,
                              overflow: titleLines == 0
                                  ? null
                                  : TextOverflow.ellipsis),
                          const SizedBox(height: 2),
                          Text('$sizeText · 缓存 $cacheText',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 10, color: hint)),
                          const SizedBox(height: 2),
                          Text(DisplaySettings.progressText(comic),
                              style: TextStyle(fontSize: 10, color: hint)),
                          const SizedBox(height: 4),
                          LinearProgressIndicator(value: comic.progress),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
