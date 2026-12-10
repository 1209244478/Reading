import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';

import '../../bridge/core_facade.dart';

/// EPUB 章节。content 是剥离标签后的可读文本（V2 先做纯文本阅读，
/// 保留图片/样式的富文本渲染放 V3）。
class EpubChapter {
  EpubChapter({required this.title, required this.content, required this.index});
  final String title;
  final String content;
  final int index;
}

/// 轻量 EPUB 解析器：解 zip → 找 OPF → 按 spine 顺序读章节 XHTML。
/// 纯 Dart 实现，Android/iOS/TV 通用，不依赖原生插件。
class EpubParser {
  /// 解析错误时抛出 FormatException。
  /// 优先 Rust 内核解析（zip 解压 + OPF/spine + HTML 清洗全在原生，同步返回）；
  /// 原生库不可用时降级为 Dart compute（后台 Isolate），不阻塞 UI。
  static Future<List<EpubChapter>> parse(String path) async {
    // 1) 优先 Rust FFI
    final facade = CoreFacade();
    facade.probe();
    final native = facade.parseEpub(path);
    if (native != null && native.isNotEmpty) {
      return native
          .map((m) => EpubChapter(
                title: (m['title'] as String?) ?? '',
                content: (m['content'] as String?) ?? '',
                index: (m['index'] as num?)?.toInt() ?? 0,
              ))
          .toList(growable: false);
    }

    // 2) Dart 降级：读文件 + 后台 Isolate 解析
    final file = await _readFile(path);
    final sent = await compute(_parseBytes, file);
    return sent
        .map((m) => EpubChapter(
              title: m['title']!,
              content: m['content']!,
              index: int.parse(m['index']!),
            ))
        .toList(growable: false);
  }

  /// 同步解析核心，供 compute 在后台 Isolate 调用。
  /// 返回值是 List<Map> 而非 List<EpubChapter>，保证跨 Isolate 传输稳定。
  static List<Map<String, String>> _parseBytes(List<int> file) {
    final chapters = parseBytesCore(file);
    return chapters
        .map((c) => {'title': c.title, 'content': c.content, 'index': '${c.index}'})
        .toList();
  }

  /// 纯同步解析（不涉及 isolate），供测试与复用。
  static List<EpubChapter> parseBytesCore(List<int> file) {
    final archive = ZipDecoder().decodeBytes(file);
    if (archive.isEmpty) throw const FormatException('EPUB 文件为空');

    // 1. 找 container.xml 里的 OPF 路径
    final container = _findEntry(archive, 'META-INF/container.xml');
    if (container == null) throw const FormatException('缺少 META-INF/container.xml');
    final containerText = utf8.decode(container.content as List<int>, allowMalformed: true);
    final opfPath = _extractAttr(containerText, 'full-path') ??
        (throw const FormatException('container.xml 缺少 full-path'));

    // 2. 读 OPF，解析 manifest(id→href) 与 spine(顺序)
    final opfEntry = _findEntry(archive, opfPath) ??
        archive.files.firstWhere(
          (f) => f.name.toLowerCase().endsWith('.opf'),
          orElse: () => throw const FormatException('找不到 OPF 文件'),
        );
    final opfText = utf8.decode(opfEntry.content as List<int>, allowMalformed: true);

    final manifest = _parseManifest(opfText);
    final spineIds = _parseSpine(opfText);
    final opfDir = _dirOf(opfPath);

    // 一次构建文件名索引：原来每个章节都线性扫描整个 zip 文件列表（O(章节×文件)）。
    final byName = <String, ArchiveFile>{};
    final byBase = <String, ArchiveFile>{};
    for (final f in archive.files) {
      byName.putIfAbsent(f.name, () => f);
      final slash = f.name.lastIndexOf('/');
      byBase.putIfAbsent(slash < 0 ? f.name : f.name.substring(slash + 1), () => f);
    }

    final chapters = <EpubChapter>[];
    for (var i = 0; i < spineIds.length; i++) {
      final href = manifest[spineIds[i]];
      if (href == null) continue;
      final fullPath = _joinPath(opfDir, Uri.decodeComponent(href));
      final entry = byName[fullPath] ??
          byBase[href.split('/').last] ??
          _emptyEntry();
      final html = utf8.decode(entry.content as List<int>, allowMalformed: true);
      final title = _extractTag(html, 'title') ?? '第 ${i + 1} 章';
      final text = _stripHtml(html);
      if (text.trim().isEmpty) continue;
      chapters.add(EpubChapter(title: title, content: text, index: i));
    }

    if (chapters.isEmpty) {
      throw const FormatException('EPUB 中没有可阅读的章节');
    }
    return chapters;
  }

  static Future<List<int>> _readFile(String path) async {
    final f = await File(path).readAsBytes();
    return f;
  }

  static ArchiveFile? _findEntry(Archive archive, String name) {
    for (final f in archive.files) {
      if (f.name == name || f.name.endsWith('/$name')) return f;
    }
    return null;
  }

  static ArchiveFile _emptyEntry() => ArchiveFile('', 0, <int>[]);

  /// 提取 ZIP 内相对路径（统一用 / 分隔）。
  static String _dirOf(String path) {
    final i = path.lastIndexOf('/');
    return i < 0 ? '' : path.substring(0, i);
  }

  static String _joinPath(String dir, String file) {
    if (dir.isEmpty) return file;
    return '$dir/$file';
  }

  /// <item id="x" href="..." .../> → {x: href}
  static Map<String, String> _parseManifest(String opf) {
    final result = <String, String>{};
    final re = RegExp(r'<item\b[^>]*>', caseSensitive: false);
    for (final m in re.allMatches(opf)) {
      final tag = m.group(0)!;
      final id = _extractAttr(tag, 'id');
      final href = _extractAttr(tag, 'href');
      if (id != null && href != null) result[id] = href;
    }
    return result;
  }

  /// <itemref idref="x" .../> → [x, ...]
  static List<String> _parseSpine(String opf) {
    final result = <String>[];
    final re = RegExp(r'<itemref\b[^>]*>', caseSensitive: false);
    for (final m in re.allMatches(opf)) {
      final idref = _extractAttr(m.group(0)!, 'idref');
      if (idref != null) result.add(idref);
    }
    return result;
  }

  // 正则只编译一次，避免每章节重复编译（EPUB 常有上百章）。
  static final RegExp _reScript = RegExp(r'<script[\s\S]*?</script>', caseSensitive: false);
  static final RegExp _reStyle = RegExp(r'<style[\s\S]*?</style>', caseSensitive: false);
  static final RegExp _reBr = RegExp(r'<br\s*/?>', caseSensitive: false);
  static final RegExp _reP = RegExp(r'</p>', caseSensitive: false);
  static final RegExp _reTag = RegExp(r'<[^>]+>');
  static final RegExp _reBlankLines = RegExp(r'\n{3,}');
  static final Map<String, RegExp> _attrCache = {};
  static final Map<String, RegExp> _tagCache = {};

  static String? _extractAttr(String text, String name) {
    final re = _attrCache.putIfAbsent(
        name,
        () => RegExp('$name\\s*=\\s*["\']([^"\']+)["\']', caseSensitive: false));
    return re.firstMatch(text)?.group(1);
  }

  static String? _extractTag(String html, String tag) {
    final re = _tagCache.putIfAbsent(
        tag,
        () => RegExp('<$tag[^>]*>(.*?)</$tag>', caseSensitive: false, dotAll: true));
    final m = re.firstMatch(html);
    return m?.group(1)?.trim();
  }

  /// 去 HTML 标签、还原常见实体、压缩空行。
  static String _stripHtml(String html) {
    var text = html.replaceAll(_reScript, '');
    text = text.replaceAll(_reStyle, '');
    text = text.replaceAll(_reBr, '\n');
    text = text.replaceAll(_reP, '\n\n');
    text = text.replaceAll(_reTag, '');
    text = text
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'");
    text = text.replaceAll(_reBlankLines, '\n\n');
    return text.trim();
  }
}
