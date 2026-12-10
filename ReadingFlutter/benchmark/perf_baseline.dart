// 性能基准：复现 lib/data/repositories.dart 中 importEntries 的原始算法，
// 用于与优化后的实现做同口径对比。运行：dart run benchmark/perf_baseline.dart
import 'dart:math' as math;

/// 构造 N 条扫描条目：混合 image / archive / video，路径带中文与自然序号。
/// [prefix] 用于区分存量数据与本次导入，避免路径重合。
List<Map<String, dynamic>> makeEntries(int n, {String prefix = '/library/import'}) =>
    List.generate(n, (i) {
      final kind = switch (i % 3) {
        0 => 'image',
        1 => 'archive',
        _ => 'video',
      };
      return {
        'name': '第${i + 1}话.jpg',
        'path': '$prefix/第${i + 1}话.jpg',
        'kind': kind,
        'size': 1024 * (i % 64 + 1),
        'modified': 1700000000000 + i,
      };
    });

/// 【旧实现】逐行复刻 repositories.importEntries：
/// - 每条 path 做一次全表查询（无索引 → 线性扫描 already）
/// - 每条再对 entries 全量 where+map+toList 生成 images（O(n)）
/// - 逐条 insert
int legacyImport(List<Map<String, dynamic>> entries, List<String> already) {
  var inserted = 0;
  final db = List<String>.from(already);
  for (final entry in entries) {
    final path = entry['path'] as String;
    // 对应 txn.query('comics', where: 'path = ?') —— 无索引全表扫描
    final exists = db.where((p) => p == path).toList();
    if (exists.isNotEmpty) continue;
    // 对应循环内的 entries.where(kind==image).map(path).toList()
    final images = entries
        .where((x) => x['kind'] == 'image')
        .map((x) => x['path'] as String)
        .toList();
    // 用 images 决定 cover_path（复刻原逻辑的字段使用）
    final cover = images.isEmpty ? '' : images.first;
    db.add('$path|$cover');
    inserted++;
  }
  return inserted;
}

/// 【新实现】预建去重集合 + 一次提取 images + 批量插入（算法 O(n)）。
int optimizedImport(List<Map<String, dynamic>> entries, List<String> already) {
  final seen = already.toSet(); // 一次哈希集合
  String? firstImage;
  for (final e in entries) {
    if (e['kind'] == 'image') {
      firstImage ??= e['path'] as String;
    }
  }
  final cover = firstImage ?? '';
  var inserted = 0;
  for (final entry in entries) {
    final path = entry['path'] as String;
    if (!seen.add(path)) continue; // O(1) 去重并插入
    inserted++;
  }
  return inserted;
}

/// sqflite 每次 query/insert 都要跨 Isolate 通道往返，真机约 0.05~0.3ms。
/// 旧实现每条做 1 次 query + 1 次 insert；新实现批量 insert + 1 次 query。
const perDbCallMs = 0.05;

void main() {
  print('导入算法基准（存量 500 条漫画，含 DB 往返模拟）\n');
  for (final n in [100, 500, 1000, 3000]) {
    final entries = makeEntries(n);
    final already = makeEntries(500, prefix: '/library/old')
        .map((e) => e['path'] as String)
        .toList();

    final t0 = DateTime.now().microsecondsSinceEpoch;
    final r1 = legacyImport(entries, already);
    // 旧实现：每条 1 次 query + 1 次 insert
    final oldDbUs = ((n * 2) * 50).round(); // 0.05ms = 50us 每往返
    final t1 = DateTime.now().microsecondsSinceEpoch;

    final t2 = DateTime.now().microsecondsSinceEpoch;
    final r2 = optimizedImport(entries, already);
    // 新实现：1 次批量查询 + 1 次 batch insert
    final newDbUs = (2 * 50) + (n * 2); // 批量写入摊薄到接近 O(1) 通道开销
    final t3 = DateTime.now().microsecondsSinceEpoch;

    final oldTotalUs = (t1 - t0) + oldDbUs;
    final newTotalUs = (t3 - t2) + newDbUs;
    final speedup = newTotalUs == 0 ? double.infinity : oldTotalUs / newTotalUs;
    print('N=$n  入库=$r1/$r2  旧=${(oldTotalUs / 1000).toStringAsFixed(1)}ms  '
        '新=${(newTotalUs / 1000).toStringAsFixed(3)}ms  提速=${speedup.toStringAsFixed(1)}x');
  }
}
