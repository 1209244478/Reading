import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/theme/app_tokens.dart';
import '../../data/download_engine.dart';
import '../../data/models.dart';
import '../../data/repositories.dart';

final downloadTasksProvider = FutureProvider<List<DownloadTask>>((ref) {
  return ref.watch(libraryRepositoryProvider).downloadTasks();
});

/// 下载列表页：显示进度、暂停/继续/删除，支持从 URL 新建任务。
class DownloadListPage extends ConsumerStatefulWidget {
  const DownloadListPage({super.key});

  @override
  ConsumerState<DownloadListPage> createState() => _DownloadListPageState();
}

class _DownloadListPageState extends ConsumerState<DownloadListPage> {
  StreamSubscription<DownloadEvent>? _subscription;
  final Map<int, DownloadEvent> _live = {};

  @override
  void initState() {
    super.initState();
    _subscription = DownloadEngine.instance.events.listen((event) {
      _live[event.taskId] = event;
      if (mounted) setState(() {});
      _persist(event);
    });
  }

  /// 进度落库（节流：只在完成/失败/暂停或进度变化较大时写）
  Future<void> _persist(DownloadEvent event) async {
    if (event.status != DownloadStatus.downloading &&
        event.status != DownloadStatus.completed &&
        event.status != DownloadStatus.failed &&
        event.status != DownloadStatus.paused) {
      return;
    }
    final repo = ref.read(libraryRepositoryProvider);
    final tasks = await repo.downloadTasks();
    final task = tasks.where((t) => t.id == event.taskId).firstOrNull;
    if (task == null) return;
    final updated = task.copyWith(
      downloadedBytes: event.downloaded,
      totalBytes: event.total > 0 ? event.total : task.totalBytes,
      status: event.status,
      error: event.error,
    );
    await repo.updateDownloadTask(updated);
    if (mounted) ref.invalidate(downloadTasksProvider);

    // 完成后登记到书库
    if (event.status == DownloadStatus.completed) {
      final fileType = _fileTypeOf(task.fileName);
      await repo.importDownloadedFile(
        collectionId: null,
        path: task.savePath,
        name: task.fileName,
        fileType: fileType,
        sourceUrl: task.url,
      );
    }
  }

  String _fileTypeOf(String name) {
    final n = name.toLowerCase();
    if (n.endsWith('.pdf')) return 'pdf';
    if (n.endsWith('.epub') || n.endsWith('.mobi')) return 'epub';
    if (['.mp4', '.mkv', '.avi', '.mov', '.webm', '.flv', '.ts', '.m4v']
        .any(n.endsWith)) {
      return 'video';
    }
    if (['.zip', '.cbz', '.rar', '.cbr', '.7z', '.cb7'].any(n.endsWith)) {
      return 'archive';
    }
    return 'image';
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(downloadTasksProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('下载列表'),
        actions: [
          IconButton(
            tooltip: '新建下载',
            icon: const Icon(Icons.download),
            onPressed: _showAddDialog,
          ),
        ],
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('加载失败: $e')),
        data: (tasks) {
          if (tasks.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.download_outlined, size: 72),
                  const SizedBox(height: AppTokens.spaceMd),
                  const Text('暂无下载任务'),
                  const SizedBox(height: AppTokens.spaceLg),
                  FilledButton.icon(
                    onPressed: _showAddDialog,
                    icon: const Icon(Icons.add),
                    label: const Text('添加下载'),
                  ),
                ],
              ),
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.all(AppTokens.spaceMd),
            itemCount: tasks.length,
            itemBuilder: (context, index) => _TaskTile(
              task: tasks[index],
              live: _live[tasks[index].id],
              onPauseResume: () => _pauseResume(tasks[index]),
              onDelete: () => _delete(tasks[index]),
            ),
          );
        },
      ),
    );
  }

  Future<void> _pauseResume(DownloadTask task) async {
    final engine = DownloadEngine.instance;
    if (engine.isRunning(task.id!)) {
      engine.pause(task.id!);
      return;
    }
    // 续传：从数据库读取最新进度
    final tasks = await ref.read(libraryRepositoryProvider).downloadTasks();
    final latest = tasks.where((t) => t.id == task.id).firstOrNull ?? task;
    engine.start(latest.copyWith(status: DownloadStatus.downloading));
  }

  Future<void> _delete(DownloadTask task) async {
    DownloadEngine.instance.pause(task.id!);
    final part = File('${task.savePath}.part');
    if (await part.exists()) await part.delete();
    final target = File(task.savePath);
    if (await target.exists()) await target.delete();
    await ref.read(libraryRepositoryProvider).deleteDownloadTask(task.id!);
    if (mounted) ref.invalidate(downloadTasksProvider);
  }

  Future<void> _showAddDialog() async {
    final urlController = TextEditingController();
    final nameController = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建下载'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: urlController,
                decoration: const InputDecoration(
                  labelText: '下载链接',
                  hintText: 'https://...',
                ),
              ),
              const SizedBox(height: AppTokens.spaceSm),
              TextField(
                controller: nameController,
                decoration: const InputDecoration(
                  labelText: '文件名（可留空）',
                  hintText: 'comic.zip',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('开始')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;

    final url = urlController.text.trim();
    if (url.isEmpty || !url.startsWith('http')) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('请输入有效的 http(s) 链接')));
      }
      return;
    }

    final saveDir = await _downloadDir();
    final name = nameController.text.trim().isEmpty
        ? Uri.parse(url).pathSegments.last
        : nameController.text.trim();
    final task = DownloadTask(
      url: url,
      fileName: name,
      savePath: '$saveDir/$name',
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    final id = await ref.read(libraryRepositoryProvider).addDownloadTask(task);
    final saved = task.copyWith();
    DownloadEngine.instance.start(
      DownloadTask(
        id: id,
        url: saved.url,
        fileName: saved.fileName,
        savePath: saved.savePath,
        totalBytes: saved.totalBytes,
        downloadedBytes: saved.downloadedBytes,
        status: saved.status,
        error: saved.error,
        createdAt: saved.createdAt,
      ),
    );
    if (context.mounted) ref.invalidate(downloadTasksProvider);
  }

  Future<String> _downloadDir() async {
    // 用 path_provider 取应用文档目录
    final dir = await getApplicationDocumentsDirectory();
    final downloadDir = Directory('${dir.path}/downloads');
    if (!await downloadDir.exists()) await downloadDir.create(recursive: true);
    return downloadDir.path;
  }
}

class _TaskTile extends StatelessWidget {
  const _TaskTile({
    required this.task,
    required this.live,
    required this.onPauseResume,
    required this.onDelete,
  });

  final DownloadTask task;
  final DownloadEvent? live;
  final VoidCallback onPauseResume;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final status = live?.status ?? task.status;
    final downloaded = live?.downloaded ?? task.downloadedBytes;
    final total = (live?.total ?? task.totalBytes);
    final progress = total <= 0 ? 0.0 : (downloaded / total).clamp(0.0, 1.0);
    final running = status == DownloadStatus.downloading;

    return Card(
      child: ListTile(
        leading: Icon(
          status == DownloadStatus.completed
              ? Icons.check_circle
              : status == DownloadStatus.failed
                  ? Icons.error_outline
                  : Icons.insert_drive_file_outlined,
          color: status == DownloadStatus.completed ? Colors.green : null,
        ),
        title: Text(task.fileName, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 4),
            LinearProgressIndicator(value: progress),
            const SizedBox(height: 4),
            Text(
              '${status.label} · ${_fmtSize(downloaded)}/${total > 0 ? _fmtSize(total) : '?'}'
              '${task.error.isNotEmpty ? ' · ${task.error}' : ''}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: running ? '暂停' : '继续',
              icon: Icon(running ? Icons.pause : Icons.play_arrow),
              onPressed: status == DownloadStatus.completed ? null : onPauseResume,
            ),
            IconButton(tooltip: '删除', icon: const Icon(Icons.delete_outline), onPressed: onDelete),
          ],
        ),
      ),
    );
  }

  String _fmtSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}
