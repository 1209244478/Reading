import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_tokens.dart';
import '../../data/repositories.dart';
import 'epub_parser.dart';

/// EPUB 阅读器 V2：按章节浏览纯文本，支持章节跳转与字号调节。
class EpubReaderPage extends ConsumerStatefulWidget {
  const EpubReaderPage({
    super.key,
    required this.path,
    required this.title,
    this.initialChapter = 0,
    this.comicId,
  });

  final String path;
  final String title;
  final int initialChapter;
  final int? comicId;

  @override
  ConsumerState<EpubReaderPage> createState() => _EpubReaderPageState();
}

class _EpubReaderPageState extends ConsumerState<EpubReaderPage> {
  /// dispose 阶段 ref 可能已回收，进入时就保存仓库引用。
  late final LibraryRepository _repo;
  List<EpubChapter> _chapters = [];
  int _current = 0;
  double _fontSize = AppTokens.fontBody;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _repo = ref.read(libraryRepositoryProvider);
    _load();
  }

  Future<void> _load() async {
    try {
      final chapters = await EpubParser.parse(widget.path);
      if (!mounted) return;
      setState(() {
        _chapters = chapters;
        _current = chapters.isEmpty
            ? 0
            : widget.initialChapter.clamp(0, chapters.length - 1);
        _loading = false;
      });
      await _saveProgress();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  /// EPUB 进度 = 当前章节索引，total = 章节数；退出/切章都写库。
  Future<void> _saveProgress() async {
    final id = widget.comicId;
    if (id == null || _chapters.isEmpty) return;
    await _repo.updateProgress(id, _current, total: _chapters.length);
  }

  @override
  void dispose() {
    unawaited(_saveProgress());
    super.dispose();
  }

  void _showChapterList() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => ListView.builder(
        itemCount: _chapters.length,
        itemBuilder: (_, i) => ListTile(
          title: Text(_chapters[i].title),
          selected: i == _current,
          onTap: () {
            setState(() => _current = i);
            unawaited(_saveProgress());
            Navigator.pop(ctx);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          IconButton(
            tooltip: '缩小字号',
            icon: const Icon(Icons.text_decrease),
            onPressed: () => setState(() => _fontSize = (_fontSize - 2).clamp(12, 30)),
          ),
          IconButton(
            tooltip: '放大字号',
            icon: const Icon(Icons.text_increase),
            onPressed: () => setState(() => _fontSize = (_fontSize + 2).clamp(12, 30)),
          ),
          IconButton(
            tooltip: '章节目录',
            icon: const Icon(Icons.list_alt),
            onPressed: _showChapterList,
          ),
        ],
      ),
      body: _buildBody(theme),
      bottomNavigationBar: _chapters.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceMd),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton.icon(
                      onPressed: _current > 0
                          ? () {
                              setState(() => _current--);
                              unawaited(_saveProgress());
                            }
                          : null,
                      icon: const Icon(Icons.chevron_left),
                      label: const Text('上一章'),
                    ),
                    Text('${_current + 1}/${_chapters.length}'),
                    TextButton.icon(
                      onPressed: _current < _chapters.length - 1
                          ? () {
                              setState(() => _current++);
                              unawaited(_saveProgress());
                            }
                          : null,
                      icon: const Icon(Icons.chevron_right),
                      label: const Text('下一章'),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(child: Text('EPUB 解析失败：$_error'));
    }
    final chapter = _chapters[_current];
    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppTokens.spaceLg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(chapter.title, style: theme.textTheme.headlineMedium),
          const SizedBox(height: AppTokens.spaceLg),
          SelectableText(
            chapter.content,
            style: TextStyle(fontSize: _fontSize, height: 1.7),
          ),
        ],
      ),
    );
  }
}
