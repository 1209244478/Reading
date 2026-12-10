import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models.dart';
import '../../data/saf_storage.dart';
import 'epub_reader_page.dart';
import 'image_reader_page.dart';
import 'pdf_reader_page.dart';
import 'video_player_page.dart';

/// 阅读器分发页：按 comic.fileType 构建对应阅读器。
/// 路由表只需登记一个 /reader/:id，类型变化不影响导航。
/// SAF 引用式导入的条目 path 是 content:// URI：
/// - 视频直接交给 ExoPlayer 读取，零复制；
/// - 图片 / zip / PDF / EPUB 仍需解析到缓存文件再由 Rust/Dart 读取。
class ReaderDispatchPage extends ConsumerStatefulWidget {
  const ReaderDispatchPage({super.key, required this.comicId});
  final int comicId;

  @override
  ConsumerState<ReaderDispatchPage> createState() => _ReaderDispatchPageState();
}

class _ReaderDispatchPageState extends ConsumerState<ReaderDispatchPage> {
  String? _resolvedUri;
  Future<String>? _resolveFuture;

  Future<String> _resolve(String uri, String name, int expectedSize) {
    if (_resolvedUri == uri && _resolveFuture != null) return _resolveFuture!;
    _resolvedUri = uri;
    _resolveFuture = ref.read(safStorageProvider).resolvePath(
          uri,
          name: name,
          expectedSize: expectedSize,
        );
    return _resolveFuture!;
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(comicProvider(widget.comicId));
    return async.when(
      loading: () =>
          const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (e, _) => Scaffold(body: Center(child: Text('加载失败: $e'))),
      data: (comic) {
        if (comic == null) {
          return const Scaffold(body: Center(child: Text('漫画不存在')));
        }
        final path = comic.path;
        // ExoPlayer 可直接读取 content:// URI，视频无需解析/复制。
        final isVideo = comic.fileType.toLowerCase() == 'video';
        if (!SafUri.isSaf(path) || isVideo) {
          return _buildReader(comic, path);
        }
        return FutureBuilder<String>(
          future: _resolve(path, comic.title, comic.fileSize),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Scaffold(
                appBar: AppBar(title: Text(comic.title)),
                body: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      '无法读取原文件：${snapshot.error}\n'
                      '可能是授权被撤销或文件已移动，请重新导入。',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              );
            }
            if (!snapshot.hasData) {
              return const Scaffold(
                  body: Center(child: CircularProgressIndicator()));
            }
            return _buildReader(comic, snapshot.data!);
          },
        );
      },
    );
  }

  Widget _buildReader(Comic comic, String path) {
    final type = comic.fileType.toLowerCase();
    if (type == 'pdf') {
      return PdfReaderPage(path: path, title: comic.title);
    }
    if (type == 'epub' || type == 'mobi') {
      return EpubReaderPage(
        path: path,
        title: comic.title,
        initialChapter: comic.readProgress,
        comicId: comic.id,
      );
    }
    if (type == 'video') {
      return VideoPlayerPage(
        path: path,
        title: comic.title,
        comicId: comic.id!,
        initialPosition: comic.videoPosition,
        fileSize: comic.fileSize,
      );
    }
    // image 与 archive 都走图片阅读器
    return ImageReaderPage(comicId: comic.id!, resolvedPath: path);
  }
}
