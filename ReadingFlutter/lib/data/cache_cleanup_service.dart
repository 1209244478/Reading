import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'cache_paths.dart';
import 'models.dart';
import 'saf_storage.dart';

/// 只清理可再生的临时缓存：压缩包解压图片、SAF 按需读取文件。
/// 不碰下载列表、remote_import 与旧版 import_* 副本（那些是用户内容本体）。
class CacheCleanupService {
  CacheCleanupService({Future<Directory> Function()? tempDirectory})
      : _tempDirectory = tempDirectory ?? getTemporaryDirectory;

  final Future<Directory> Function() _tempDirectory;

  Future<Directory> _sub(String name) async {
    final temp = await _tempDirectory();
    return Directory('${temp.path}${Platform.pathSeparator}$name');
  }

  Future<Directory> archiveRoot() => _sub(AppCachePaths.archive);
  Future<Directory> safRoot() => _sub(AppCachePaths.saf);

  /// 目录总字节数；目录不存在返回 0。
  static Future<int> sizeOf(Directory dir) async {
    if (!await dir.exists()) return 0;
    var total = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        try {
          total += await entity.length();
        } on FileSystemException {
          // 忽略读不到的文件，不让清理流程整体失败。
        }
      }
    }
    return total;
  }

  /// 删除目录并返回释放的字节数。
  static Future<int> clear(Directory dir) async {
    if (!await dir.exists()) return 0;
    final freed = await sizeOf(dir);
    try {
      await dir.delete(recursive: true);
    } on FileSystemException {
      // 个别文件被占用时，尽力删掉其余内容。
      await for (final entity
          in dir.list(recursive: true, followLinks: false)) {
        try {
          await entity.delete(recursive: true);
        } on FileSystemException {
          // 跳过被占用项。
        }
      }
    }
    return freed;
  }

  /// 全部可再生缓存占用。
  Future<int> totalSize() async =>
      (await sizeOf(await archiveRoot())) + (await sizeOf(await safRoot()));

  /// 清空全部可再生缓存，返回释放字节数。
  Future<int> clearAll() async =>
      (await clear(await archiveRoot())) + (await clear(await safRoot()));

  /// 单部漫画的可再生缓存条目（解压目录 + SAF 临时文件）。
  /// v2 缓存 key 为 `v2_<id>_<stamp>`，同时兼容旧版 `<id>_<stamp>`。
  Future<List<FileSystemEntity>> _comicCacheEntries(Comic comic) async {
    final entries = <FileSystemEntity>[];
    final archive = await archiveRoot();
    if (comic.id != null && await archive.exists()) {
      final prefixes = ['v2_${comic.id}_', '${comic.id}_'];
      await for (final entity in archive.list(followLinks: false)) {
        if (entity is Directory &&
            prefixes.any((p) => _nameOf(entity).startsWith(p))) {
          entries.add(entity);
        }
      }
    }

    if (SafUri.isSaf(comic.path)) {
      final saf = await safRoot();
      if (await saf.exists()) {
        final prefix =
            'saf_${comic.path.hashCode.toUnsigned(32).toRadixString(16)}';
        await for (final entity in saf.list(followLinks: false)) {
          if (entity is! File) continue;
          final name = _nameOf(entity);
          if (!name.startsWith(prefix)) continue;
          final rest = name.substring(prefix.length);
          // 避免误删 saf_ab12 与 saf_ab123 这类同前缀文件。
          if (rest.isNotEmpty && !rest.startsWith('.')) continue;
          entries.add(entity);
        }
      }
    }
    return entries;
  }

  /// 该漫画已占用的缓存字节数（合集卡片展示用）。
  Future<int> sizeOfComic(Comic comic) async {
    var total = 0;
    for (final entity in await _comicCacheEntries(comic)) {
      total += entity is Directory
          ? await sizeOf(entity)
          : await _fileSize(entity as File);
    }
    return total;
  }

  /// 清理单部漫画的可再生缓存：
  /// - `comic_archive/<id>_*`：该漫画的 zip 解压目录；
  /// - `saf_cache/saf_<uriHash>.*`：该漫画的 SAF 临时读取文件。
  Future<int> clearComic(Comic comic) async {
    var freed = 0;
    for (final entity in await _comicCacheEntries(comic)) {
      if (entity is Directory) {
        freed += await clear(entity);
      } else if (entity is File) {
        final size = await _fileSize(entity);
        try {
          await entity.delete();
          freed += size;
        } on FileSystemException {
          // 被占用则跳过。
        }
      }
    }
    return freed;
  }

  static String _nameOf(FileSystemEntity entity) =>
      entity.path.split(Platform.pathSeparator).last;

  static Future<int> _fileSize(File file) async {
    try {
      return await file.length();
    } on FileSystemException {
      return 0;
    }
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

final cacheCleanupProvider =
    Provider<CacheCleanupService>((ref) => CacheCleanupService());
