import 'dart:io';

/// 阅读页章节：由图片的**直接父目录**划分，不递归合并子目录图片。
/// 例如「第二章/cover.png」与「第二章/上/1.png」分属两个章节。
class ReaderChapter {
  const ReaderChapter({
    required this.name,
    required this.path,
    required this.indices,
  });

  /// 展示名，如「第二章 / 上」；根目录图片显示为「默认章节」。
  final String name;

  /// 相对解压根目录的目录路径，根目录为空串。
  final String path;

  /// 该章节图片在全局（自然排序后）列表中的索引。
  final List<int> indices;

  int get count => indices.length;
}

/// 与内核 natural_cmp 对齐的自然排序：第2章 < 第10章。
int naturalCompareText(String a, String b) {
  var i = 0;
  var j = 0;
  bool isDigit(int c) => c >= 48 && c <= 57;
  while (i < a.length && j < b.length) {
    final ac = a.codeUnitAt(i);
    final bc = b.codeUnitAt(j);
    if (isDigit(ac) && isDigit(bc)) {
      var ai = i;
      var bj = j;
      while (ai < a.length && isDigit(a.codeUnitAt(ai))) ai++;
      while (bj < b.length && isDigit(b.codeUnitAt(bj))) bj++;
      final an = int.tryParse(a.substring(i, ai)) ?? 0;
      final bn = int.tryParse(b.substring(j, bj)) ?? 0;
      if (an != bn) return an.compareTo(bn);
      i = ai;
      j = bj;
      continue;
    }
    if (ac != bc) return ac.compareTo(bc);
    i++;
    j++;
  }
  return i == a.length && j == b.length ? 0 : (i == a.length ? -1 : 1);
}

String _relativeDir(String imagePath, String root) {
  final normalized = imagePath.replaceAll(Platform.pathSeparator, '/');
  final rootPrefix = root.replaceAll(Platform.pathSeparator, '/');
  final prefix = rootPrefix.endsWith('/') ? rootPrefix : '$rootPrefix/';
  final rel = normalized.startsWith(prefix)
      ? normalized.substring(prefix.length)
      : normalized;
  final slash = rel.lastIndexOf('/');
  return slash < 0 ? '' : rel.substring(0, slash);
}

/// 按图片的直接父目录切分章节。
/// [imagePaths] 应已按完整路径自然排序；同一目录的图片即使不连续也会归到同一章。
/// 根目录（无子目录）的图片归入「默认章节」。
List<ReaderChapter> splitIntoChapters(List<String> imagePaths, String root) {
  if (imagePaths.isEmpty) return const <ReaderChapter>[];
  final grouped = <String, List<int>>{};
  for (var i = 0; i < imagePaths.length; i++) {
    final dir = _relativeDir(imagePaths[i], root);
    grouped.putIfAbsent(dir, () => <int>[]).add(i);
  }
  final dirs = grouped.keys.toList()..sort(naturalCompareText);
  return dirs
      .map(
        (dir) => ReaderChapter(
          name: dir.isEmpty ? '默认章节' : dir.replaceAll('/', ' / '),
          path: dir,
          indices: List<int>.unmodifiable(grouped[dir]!),
        ),
      )
      .toList(growable: false);
}

/// 应用正序/倒序到章节索引；章节之间的顺序不变。
List<int> orderedIndices(ReaderChapter chapter, String pageOrder) {
  if (pageOrder == 'desc') return chapter.indices.reversed.toList();
  return List<int>.from(chapter.indices);
}
