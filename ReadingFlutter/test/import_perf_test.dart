import 'package:flutter_test/flutter_test.dart';

import 'package:reading_flutter/data/repositories.dart';

/// 导入路径的正确性与性能回归测试（纯逻辑，不依赖 sqflite 原生实现）。
/// 覆盖：批量构建去重语义、兜底封面、大批量 O(n) 耗时。
void main() {
  List<Map<String, dynamic>> entries(int n) => List.generate(n, (i) => {
        'name': '第${i + 1}话',
        'path': '/lib/第${i + 1}话.jpg',
        'kind': i % 3 == 0 ? 'image' : 'video',
        'size': 1024,
      });

  /// 复刻 importEntries 的去重 + 构建流程（DB 写入用 List 代替）。
  List<Map<String, dynamic>> simulateImport(
    List<String> existing,
    List<Map<String, dynamic>> input,
  ) {
    final seen = existing.toSet();
    String fallback = '';
    for (final e in input) {
      if (e['kind'] == 'image') {
        fallback = e['path'] as String;
        break;
      }
    }
    final rows = <Map<String, dynamic>>[];
    for (final e in input) {
      final path = e['path'] as String;
      if (!seen.add(path)) continue;
      rows.add(LibraryRepository.buildImportRow(e,
          collectionId: null, fallbackCover: fallback, now: 0));
    }
    return rows;
  }

  test('批量导入去重语义：存量重复 + 本批重复都只入库一次', () {
    final first = simulateImport([], entries(3));
    final again = [
      ...entries(3), // 与存量重复
      ...entries(3), // 本批内重复
      {'name': '新', 'path': '/lib/新.jpg', 'kind': 'image'},
    ];
    final rows = simulateImport(
        first.map((r) => r['path'] as String).toList(), again);
    expect(rows.length, 1, reason: '只有全新路径应被插入');
    expect(rows.single['path'], '/lib/新.jpg');
  });

  test('非图片条目使用本批第一张图片作兜底封面', () {
    final data = [
      {'name': 'a', 'path': '/lib/1.jpg', 'kind': 'image'},
      {'name': 'b', 'path': '/lib/2.mp4', 'kind': 'video'},
    ];
    final rows = simulateImport([], data);
    expect(rows[1]['file_type'], 'video');
    expect(rows[1]['cover_path'], '/lib/1.jpg');
  });

  test('显式封面路径优先于兜底', () {
    final data = [
      {'name': 'a', 'path': '/lib/1.jpg', 'kind': 'image'},
      {
        'name': 'b',
        'path': '/lib/2.mp4',
        'kind': 'video',
        'cover_path': '/custom/cover.jpg'
      },
    ];
    final rows = simulateImport([], data);
    expect(rows[1]['cover_path'], '/custom/cover.jpg');
  });

  test('大批量构建 20000 条在 1 秒内完成（O(n) 复杂度）', () {
    final sw = Stopwatch()..start();
    final rows = simulateImport([], entries(20000));
    sw.stop();
    expect(rows.length, 20000);
    expect(sw.elapsedMilliseconds, lessThan(1000),
        reason: '去重与行构建应为线性复杂度');
  });
}
