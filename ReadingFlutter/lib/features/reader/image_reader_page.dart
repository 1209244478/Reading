import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider/path_provider.dart';

import '../../bridge/core_facade.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/responsive.dart';
import '../../data/cache_paths.dart';
import '../../data/cover_service.dart';
import '../../data/database.dart';
import '../../data/models.dart';
import '../../data/repositories.dart';
import '../../data/saf_storage.dart';
import '../collection/collection_detail_page.dart' show comicsProvider;
import 'reader_chapters.dart';

final comicProvider = FutureProvider.family<Comic?, int>((ref, id) async {
  final db = await AppDatabase.instance.database;
  final rows = await db.query('comics', where: 'id = ?', whereArgs: [id]);
  if (rows.isEmpty) return null;
  return Comic.fromMap(rows.first);
});

/// 图片漫画阅读器 V1：单目录图片序列，支持左右/上下翻页、缩放、自动播放、进度保存。
/// V2 将接入 PDF/EPUB 与视频播放器（平台原生）。
class ImageReaderPage extends ConsumerStatefulWidget {
  const ImageReaderPage({
    super.key,
    required this.comicId,
    this.resolvedPath,
  });
  final int comicId;

  /// 分发页已解析好的本地路径（SAF URI 会先解析到缓存）。
  /// 不传时直接读库里的 path，兼容桌面/旧数据。
  final String? resolvedPath;

  @override
  ConsumerState<ImageReaderPage> createState() => _ImageReaderPageState();
}

class _ImageReaderPageState extends ConsumerState<ImageReaderPage> {
  PageController _pageController = PageController();
  final _previewController = ScrollController();
  int _current = 0;
  bool _showControls = false;

  /// 当前章节展示的图片（PageView 的数据源）。
  List<String> _images = [];
  final List<String> _allImages = [];
  List<ReaderChapter> _chapters = [];
  int _activeChapter = 0;
  String _pageOrder = 'asc';
  bool _horizontal = true;
  Comic? _comic;
  String? _error;
  DateTime? _lastTapAt;
  Timer? _tapTimer;
  Offset? _downPos;
  int? _downPointer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final comic = await ref.read(comicProvider(widget.comicId).future);
    if (comic == null || !mounted) return;
    setState(() => _comic = comic);
    _horizontal = comic.horizontal;

    final images = <String>[];
    final path = widget.resolvedPath ?? comic.path;
    final type = comic.fileType.toLowerCase();
    var chapterRoot = path;
    if (type == 'archive' ||
        ['.zip', '.cbz'].any((e) => path.toLowerCase().endsWith(e))) {
      // 压缩包漫画：Rust/Dart 解压图片到应用缓存目录后按目录读取。
      try {
        final cacheRoot = await _archiveCacheRoot();
        // SAF 缓存文件每次解析都会重写，不能用它的 mtime 做 key；
        // 用稳定的 URI 哈希，避免每次打开都重新解压同一压缩包。
        // v2 前缀：解压现在保留 zip 目录层级，旧版平铺缓存自动失效。
        final stamp = SafUri.isSaf(comic.path)
            ? comic.path.hashCode.toUnsigned(32).toRadixString(16)
            : File(path).statSync().modified.microsecondsSinceEpoch.toString();
        final key = 'v2_${comic.id ?? 0}_$stamp';
        final outDir = Directory('${cacheRoot.path}${Platform.pathSeparator}$key');
        chapterRoot = outDir.path;
        final hasCached = outDir.existsSync() &&
            outDir
                .listSync(recursive: true)
                .whereType<File>()
                .any((f) => _isImage(f.path));
        if (!hasCached) {
          images.addAll(await ref.read(coreProvider).extractArchive(path, outDir.path));
        } else {
          images.addAll(outDir
              .listSync(recursive: true)
              .whereType<File>()
              .map((f) => f.path)
              .where(_isImage)
              .toList()
            ..sort((a, b) => naturalCompareText(
                a.replaceAll('\\', '/'), b.replaceAll('\\', '/'))));
        }
      } catch (e) {
        debugPrint('解压压缩包漫画失败: $e');
        _error = '无法打开压缩包：仅支持 zip / cbz 格式的漫画';
      }
      if (images.isEmpty && _error == null) {
        _error = '压缩包里没有可显示的图片';
      }
    } else if (File(path).existsSync()) {
      final dir = Directory(path);
      if (await dir.exists()) {
        final files = dir.listSync(recursive: true).whereType<File>();
        images.addAll(files
            .where((f) => _isImage(f.path))
            .map((f) => f.path)
            .toList()
          ..sort((a, b) => naturalCompareText(
              a.replaceAll('\\', '/'), b.replaceAll('\\', '/'))));
      } else if (_isImage(path)) {
        images.add(path);
      }
    }
    if (!mounted) return;
    _allImages
      ..clear()
      ..addAll(images);
    _chapters = splitIntoChapters(images, chapterRoot);
    _pageOrder = comic.pageOrder == 'desc' ? 'desc' : 'asc';
    var global = comic.readProgress;
    if (global < 0 || global >= images.length) global = 0;
    var chapterIndex = 0;
    for (var i = 0; i < _chapters.length; i++) {
      if (_chapters[i].indices.contains(global)) {
        chapterIndex = i;
        break;
      }
    }
    _applyChapter(chapterIndex, global);
    setState(() {});
    // 进度分母用实际页数，卡片才能显示「当前/总数」。
    if (comic.id != null && comic.total != images.length) {
      await ref
          .read(libraryRepositoryProvider)
          .updateProgress(comic.id!, global, total: images.length);
    }
    // 压缩包解压后自动取第一张图片作封面；用户手动设置过的持久封面不覆盖。
    // 放在进度写库之后，最后一次 invalidate 同时刷新封面与总数。
    await _applyAutoCover(comic, images, type);
    if (comic.id != null && comic.total != images.length) {
      _invalidateComicLists(comic);
    }
  }

  /// 自动封面：zip 解压完成 / 首次打开目录时取第一张图。
  /// 已存在「cover_」开头的持久封面说明是用户设过的，不再覆盖。
  Future<void> _applyAutoCover(
    Comic comic,
    List<String> images,
    String fileType,
  ) async {
    if (comic.id == null || images.isEmpty) return;
    final coverName = comic.coverPath
        .split(Platform.pathSeparator)
        .last
        .toLowerCase();
    final isUserCover = coverName.startsWith('cover_');
    final exists = comic.coverPath.isNotEmpty && File(comic.coverPath).existsSync();
    if (exists && (isUserCover || fileType != 'archive')) return;

    final saved =
        await ref.read(coverServiceProvider).saveImageCover(comic.id!, images.first);
    if (saved.isEmpty) return;
    await ref.read(libraryRepositoryProvider).updateCover(comic.id!, saved);
    _invalidateComicLists(comic);
  }

  /// 把当前页设为封面，复制一份到持久目录，清缓存后仍可用。
  Future<void> _setCurrentPageAsCover() async {
    final comic = _comic;
    if (comic?.id == null || _images.isEmpty) return;
    final saved = await ref
        .read(coverServiceProvider)
        .saveImageCover(comic!.id!, _images[_current]);
    if (!mounted) return;
    if (saved.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('设置封面失败：图片已不存在')));
      return;
    }
    await ref.read(libraryRepositoryProvider).updateCover(comic.id!, saved);
    if (!mounted) return;
    _invalidateComicLists(comic);
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已将第 ${_current + 1} 页设为封面')));
  }

  bool _isImage(String path) {
    final p = path.toLowerCase();
    return ['.jpg', '.jpeg', '.png', '.webp', '.gif', '.bmp', '.heic', '.avif']
        .any(p.endsWith);
  }

  /// 页数变化后让合集卡片上的「当前/总数」立即刷新。
  void _invalidateComicLists(Comic comic) {
    ref.invalidate(comicProvider(widget.comicId));
    ref.invalidate(comicsProvider(comic.collectionId ?? 0));
    ref.invalidate(comicsProvider(-1));
  }

  /// 切换章节/排序后重建当前章节的页面列表。
  void _applyChapter(int chapterIndex, int globalIndex) {
    if (_chapters.isEmpty) return;
    final idx = chapterIndex.clamp(0, _chapters.length - 1);
    final chapter = _chapters[idx];
    final indices = orderedIndices(chapter, _pageOrder);
    _activeChapter = idx;
    _images = indices.map((i) => _allImages[i]).toList();
    final local = indices.indexOf(globalIndex);
    _current = local < 0 ? 0 : local;
    _pageController.dispose();
    _pageController = PageController(initialPage: _current);
  }

  /// 当前页在整本漫画（自然排序后）中的全局索引。
  int _currentGlobal() {
    if (_chapters.isEmpty || _images.isEmpty) return 0;
    final indices = orderedIndices(_chapters[_activeChapter], _pageOrder);
    if (_current < 0 || _current >= indices.length) return indices.first;
    return indices[_current];
  }

  void _showChapterSheet() {
    if (_chapters.isEmpty) return;
    if (_chapters.length == 1) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('这本漫画只有一个章节')));
      return;
    }
    showModalBottomSheet<int>(
      context: context,
      backgroundColor: const Color(0xFF222222),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('选择章节',
                  style: TextStyle(color: Colors.white, fontSize: 18)),
            ),
            ..._chapters.asMap().entries.map((entry) => ListTile(
                  leading: Icon(
                    entry.key == _activeChapter
                        ? Icons.check_circle
                        : Icons.folder_outlined,
                    color: Colors.white70,
                  ),
                  title: Text(entry.value.name,
                      style: const TextStyle(color: Colors.white)),
                  subtitle: Text('${entry.value.count} 页',
                      style: const TextStyle(color: Colors.white54)),
                  onTap: () => Navigator.pop(ctx, entry.key),
                )),
          ],
        ),
      ),
    ).then((idx) {
      if (idx == null || !mounted || idx == _activeChapter) return;
      setState(() => _applyChapter(idx, _chapters[idx].indices.first));
      _saveProgress();
    });
  }

  void _showOrderSheet() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF222222),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('图片排序',
                  style: TextStyle(color: Colors.white, fontSize: 18)),
            ),
            ListTile(
              leading: const Icon(Icons.arrow_upward, color: Colors.white70),
              title: const Text('正序（1 → N）',
                  style: TextStyle(color: Colors.white)),
              trailing: _pageOrder == 'asc'
                  ? const Icon(Icons.check, color: Colors.white)
                  : null,
              onTap: () => Navigator.pop(ctx, 'asc'),
            ),
            ListTile(
              leading: const Icon(Icons.arrow_downward, color: Colors.white70),
              title: const Text('倒序（N → 1）',
                  style: TextStyle(color: Colors.white)),
              trailing: _pageOrder == 'desc'
                  ? const Icon(Icons.check, color: Colors.white)
                  : null,
              onTap: () => Navigator.pop(ctx, 'desc'),
            ),
          ],
        ),
      ),
    );
    if (picked == null || picked == _pageOrder || !mounted) return;
    final global = _currentGlobal();
    setState(() {
      _pageOrder = picked;
      _applyChapter(_activeChapter, global);
    });
    final id = _comic?.id;
    if (id != null) {
      await ref.read(libraryRepositoryProvider).updatePageOrder(id, picked);
    }
  }

  /// 压缩包解压缓存目录：放应用临时目录，重启/版本变化后自动失效重建。
  Future<Directory> _archiveCacheRoot() async {
    final temp = await getTemporaryDirectory();
    return Directory(
        '${temp.path}${Platform.pathSeparator}${AppCachePaths.archive}');
  }

  void _saveProgress() {
    final comic = _comic;
    if (comic == null || comic.id == null || _chapters.isEmpty) return;
    ref.read(libraryRepositoryProvider).updateProgress(
          comic.id!,
          _currentGlobal(),
          total: _allImages.length,
        );
  }

  void _toggleDirection() {
    setState(() => _horizontal = !_horizontal);
    // 必须写全局页索引；_current 是当前章节的局部下标，会破坏进度显示。
    ref
        .read(libraryRepositoryProvider)
        .updateProgress(_comic!.id!, _currentGlobal());
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls) _scrollPreviewTo(_current);
  }

  /// 记录按下位置，用 Listener 绕开 InteractiveViewer 的手势竞技——
  /// InteractiveViewer 的 pan/scale 识别器会抢走GestureDetector 的 tap。
  void _onPointerDown(PointerDownEvent e) {
    _downPointer = e.pointer;
    _downPos = e.localPosition;
  }

  /// 点击翻页：参考原应用，左右翻页时点左侧 1/3 上一页、右侧 1/3 下一页，
  /// 上下翻页时点上 1/3 上一页、下 1/3 下一页；中间区域切换工具栏。
  /// 移动超过阈值视为拖动/缩放，不当成点击。单击/双击用计时器自行区分。
  void _onPointerUp(PointerUpEvent e) {
    if (_downPointer != e.pointer || _downPos == null) return;
    final moved = (e.localPosition - _downPos!).distance;
    _downPos = null;
    _downPointer = null;
    if (moved > 12) return; // 拖动/缩放，交给 InteractiveViewer / PageView

    final now = DateTime.now();
    final last = _lastTapAt;
    if (last != null && now.difference(last).inMilliseconds < 300) {
      // 双击：取消待执行的单击，切换控制栏。
      _lastTapAt = null;
      _tapTimer?.cancel();
      _tapTimer = null;
      _toggleControls();
      return;
    }
    _lastTapAt = now;
    // localPosition 是相对当前页 Listener（铺满整屏）的坐标，直接用 MediaQuery 的
    // 屏幕尺寸算比例。不能用 pageContext.findRenderObject()——PageView item 的
    // element 拿不到有效 RenderBox，会抛类型转换异常导致单击逻辑中断。
    final size = MediaQuery.sizeOf(context);
    if (size.width <= 0 || size.height <= 0) return;
    final ratio = _horizontal
        ? e.localPosition.dx / size.width
        : e.localPosition.dy / size.height;
    // 延迟到双击窗口结束再执行单击，避免把双击第一下误判成翻页。
    _tapTimer?.cancel();
    _tapTimer = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      if (ratio < 0.33) {
        _turnPage(false);
      } else if (ratio > 0.67) {
        _turnPage(true);
      } else {
        _toggleControls();
      }
    });
  }

  void _turnPage(bool next) {
    final count = _images.length;
    if (count < 2) return;
    final target = next
        ? (_current + 1) % count
        : (_current - 1 + count) % count;
    _pageController.animateToPage(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  void _jumpToPage(int index) {
    if (index < 0 || index >= _images.length) return;
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOut,
    );
  }

  /// 让底部预览条自动滚动，使当前页缩略图居中。
  void _scrollPreviewTo(int index) {
    if (!_previewController.hasClients || _images.isEmpty) return;
    const double itemWidth = 60;
    final viewport = _previewController.position.viewportDimension;
    final raw = index * itemWidth - (viewport - itemWidth) / 2;
    final min = _previewController.position.minScrollExtent;
    final max = _previewController.position.maxScrollExtent;
    _previewController.animateTo(
      raw.clamp(min, max).toDouble(),
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  void _showPageJumpDialog() {
    final count = _images.length;
    if (count == 0) return;
    final input = TextEditingController(text: '${_current + 1}');
    showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF222222),
        title: const Text('跳转到页码', style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: input,
          autofocus: true,
          keyboardType: TextInputType.number,
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            hintText: '1 - $count',
            hintStyle: const TextStyle(color: Colors.white54),
            enabledBorder: const UnderlineInputBorder(
              borderSide: BorderSide(color: Colors.white54),
            ),
          ),
          onSubmitted: (value) => Navigator.pop(ctx, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, input.text),
            child: const Text('确定'),
          ),
        ],
      ),
    ).then((value) {
      if (value == null) return;
      final page = int.tryParse(value.trim());
      if (page != null) _jumpToPage(page - 1);
    });
  }

  Widget _previewThumb(int index, {bool compact = false}) {
    final current = index == _current;
    return GestureDetector(
      onTap: () => _jumpToPage(index),
      child: Container(
        width: compact ? 38 : 54,
        height: compact ? 50 : 72,
        margin: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: current ? Colors.white : Colors.white24,
            width: current ? 2 : 1,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.file(
                File(_images[index]),
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const Center(
                  child: Icon(Icons.image_outlined,
                      color: Colors.white30, size: 20),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  color: Colors.black54,
                  padding: const EdgeInsets.only(top: 2, bottom: 1),
                  child: Text(
                    '${index + 1}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: current ? Colors.white : Colors.white70,
                      fontSize: 10,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _tapTimer?.cancel();
    _saveProgress();
    final comic = _comic;
    if (comic != null) _invalidateComicLists(comic);
    _pageController.dispose();
    _previewController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final landscape = Responsive.isLandscape(context);
    final pageView = PageView.builder(
      controller: _pageController,
      scrollDirection: _horizontal ? Axis.horizontal : Axis.vertical,
      itemCount: _images.length,
      onPageChanged: (index) {
        setState(() => _current = index);
        _saveProgress();
        _scrollPreviewTo(index);
      },
      itemBuilder: (context, index) => Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerUp: _onPointerUp,
        child: Container(
          color: Colors.black,
          child: InteractiveViewer(
            minScale: 1.0,
            maxScale: 4.0,
            child: Image.file(
              File(_images[index]),
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => const Center(
                child: Icon(Icons.broken_image_outlined, color: Colors.white54, size: 64),
              ),
            ),
          ),
        ),
      ),
    );

    if (_error != null && _images.isEmpty) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.broken_image_outlined,
                    color: Colors.white54, size: 64),
                const SizedBox(height: 16),
                Text(_error!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70)),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: () => context.pop(),
                  icon: const Icon(Icons.arrow_back, color: Colors.white),
                  label: const Text('返回', style: TextStyle(color: Colors.white)),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          pageView,
          if (_showControls)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Colors.black87, Colors.transparent],
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                  ),
                ),
                child: SafeArea(
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back, color: Colors.white),
                        onPressed: () => context.pop(),
                      ),
                      Expanded(
                        child: Text(
                          _comic?.title ?? '',
                          style: const TextStyle(color: Colors.white, fontSize: AppTokens.fontTitle),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: '设为封面',
                        icon: const Icon(Icons.photo_outlined,
                            color: Colors.white),
                        onPressed: _setCurrentPageAsCover,
                      ),
                      IconButton(
                        tooltip: '选择章节',
                        icon: const Icon(Icons.folder_outlined,
                            color: Colors.white),
                        onPressed: _showChapterSheet,
                      ),
                      IconButton(
                        tooltip: '图片排序',
                        icon: Icon(
                          _pageOrder == 'desc'
                              ? Icons.arrow_downward
                              : Icons.arrow_upward,
                          color: Colors.white,
                        ),
                        onPressed: _showOrderSheet,
                      ),
                      IconButton(
                        tooltip: '切换翻页方向',
                        icon: Icon(
                          _horizontal ? Icons.swap_horiz : Icons.swap_vert,
                          color: Colors.white,
                        ),
                        onPressed: _toggleDirection,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (_images.isEmpty)
            const Center(child: CircularProgressIndicator(color: Colors.white)),
          if (_showControls && _images.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Colors.transparent, Color(0xE6000000)],
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GestureDetector(
                        onTap: _showPageJumpDialog,
                        behavior: HitTestBehavior.opaque,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text(
                            '${_chapters.length > 1 ? '${_chapters[_activeChapter].name} · ' : ''}${_current + 1} / ${_images.length}',
                            style: const TextStyle(
                                color: Colors.white, fontSize: 14),
                          ),
                        ),
                      ),
                      SizedBox(
                        // 横屏垂直空间紧张，压缩预览条高度。
                        height: landscape ? 58 : 84,
                        child: ListView.builder(
                          controller: _previewController,
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          itemCount: _images.length,
                          itemBuilder: (ctx, i) =>
                              _previewThumb(i, compact: landscape),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
