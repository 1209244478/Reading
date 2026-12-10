import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reading_flutter/data/cache_cleanup_service.dart';
import 'package:reading_flutter/data/cache_paths.dart';
import 'package:reading_flutter/data/models.dart';

void main() {
  late Directory temp;
  late CacheCleanupService service;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cache_cleanup_test_');
    service = CacheCleanupService(tempDirectory: () async => temp);
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  Future<File> writeFile(String relative, int length) async {
    final file = File('${temp.path}${Platform.pathSeparator}$relative');
    await file.create(recursive: true);
    await file.writeAsBytes(List<int>.filled(length, 7));
    return file;
  }

  bool exists(String relative) =>
      File('${temp.path}${Platform.pathSeparator}$relative').existsSync();

  test('统计与清理全部缓存：zip 解压目录 + SAF 读取缓存', () async {
    await writeFile('${AppCachePaths.archive}/1_abc/page1.jpg', 100);
    await writeFile('${AppCachePaths.archive}/2_def/page1.jpg', 50);
    await writeFile('${AppCachePaths.saf}/saf_deadbeef.zip', 200);

    expect(await service.totalSize(), 350);
    expect(await service.clearAll(), 350);
    expect(await service.totalSize(), 0);
    expect(
      Directory('${temp.path}${Platform.pathSeparator}${AppCachePaths.archive}')
          .existsSync(),
      false,
    );
  });

  test('缓存不存在时统计与清理都返回 0，不抛异常', () async {
    expect(await service.totalSize(), 0);
    expect(await service.clearAll(), 0);
  });

  test('清理选中漫画只删它自己的解压目录，其他漫画不受影响', () async {
    await writeFile('${AppCachePaths.archive}/7_a/p.jpg', 10);
    await writeFile('${AppCachePaths.archive}/7_b/p.jpg', 20);
    await writeFile('${AppCachePaths.archive}/8_a/p.jpg', 40);
    final comic = Comic(
      id: 7,
      title: '漫画A',
      path: '/sdcard/a.zip',
      lastRead: 0,
    );

    expect(await service.clearComic(comic), 30);
    expect(exists('${AppCachePaths.archive}/8_a/p.jpg'), true);
    expect(await service.totalSize(), 40);
  });

  test('SAF 缓存按 URI 哈希精确匹配，不误删同前缀文件', () async {
    const uri = 'content://provider/42';
    final prefix = 'saf_${uri.hashCode.toUnsigned(32).toRadixString(16)}';
    await writeFile('${AppCachePaths.saf}/$prefix.zip', 50);
    await writeFile('${AppCachePaths.saf}/${prefix}x.zip', 70);
    await writeFile('${AppCachePaths.saf}/saf_other.zip', 90);
    final comic = Comic(
      id: 3,
      title: 'x',
      path: uri,
      lastRead: 0,
    );

    expect(await service.clearComic(comic), 50);
    expect(exists('${AppCachePaths.saf}/${prefix}x.zip'), true);
    expect(exists('${AppCachePaths.saf}/saf_other.zip'), true);
    expect(await service.totalSize(), 160);
  });

  test('兼容 v2 前缀的解压缓存目录', () async {
    await writeFile('${AppCachePaths.archive}/v2_7_stamp/p.jpg', 25);
    await writeFile('${AppCachePaths.archive}/8_stamp/p.jpg', 40);
    final comic = Comic(
      id: 7,
      title: '漫画A',
      path: '/sdcard/a.zip',
      lastRead: 0,
    );

    expect(await service.sizeOfComic(comic), 25);
    expect(await service.clearComic(comic), 25);
    expect(await service.totalSize(), 40);
  });

  test('formatBytes 按量级展示', () {
    expect(CacheCleanupService.formatBytes(512), '512 B');
    expect(CacheCleanupService.formatBytes(2048), '2.0 KB');
    expect(CacheCleanupService.formatBytes(3 * 1024 * 1024), '3.0 MB');
  });
}
