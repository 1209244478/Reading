import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../bridge/core_facade.dart';
import 'cover_service.dart';
import 'repositories.dart';
import 'saf_storage.dart';

/// 本地导入失败时给用户看的明确提示。
class LocalImportException implements Exception {
  const LocalImportException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 把系统文件选择器返回的临时路径，转成应用自己的持久文件，再入库。
///
/// Android 的 SAF 选择结果通常只是插件缓存路径，App 重启后可能失效；
/// 因此这里先复制到 `getApplicationDocumentsDirectory()/library/import_*`，
/// 再交给 Rust/Dart 扫描器统一识别图片、压缩包、PDF、EPUB、视频。
class LocalImportService {
  LocalImportService(this._core, this._repository, this._cover);

  final CoreFacade _core;
  final LibraryRepository _repository;
  final CoverService _cover;

  /// 与 CoreFacade 扫描器保持一致的支持格式。
  static const List<String> supportedExtensions = [
    'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp', 'heic', 'avif',
    'zip', 'cbz', 'rar', 'cbr', '7z', 'cb7',
    'pdf', 'epub', 'mobi',
    'mp4', 'mkv', 'avi', 'mov', 'webm', 'flv', 'ts', 'm4v',
  ];

  /// 文件名清洗：去掉路径分隔符和 Windows 禁止字符，避免写入失败。
  static String safeFileName(String name) {
    final cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|\r\n]'), '_').trim();
    return cleaned.isEmpty ? 'unnamed' : cleaned;
  }

  static String extensionOf(String name) {
    final i = name.lastIndexOf('.');
    return i < 0 || i == name.length - 1 ? '' : name.substring(i + 1).toLowerCase();
  }

  /// 导入多选文件。返回真正入库的条目数。
  Future<int> importPickedFiles({
    required List<PlatformFile> files,
    required int? collectionId,
    required Directory libraryRoot,
    void Function(int done, int total)? onProgress,
  }) async {
    final usable = files
        .where((f) => f.path != null && f.path!.isNotEmpty)
        .where((f) => supportedExtensions.contains(extensionOf(f.name)))
        .toList();
    if (usable.isEmpty) {
      throw const LocalImportException('没有选中可导入的漫画文件');
    }

    final stamp = DateTime.now().microsecondsSinceEpoch;
    final importDir = Directory('${libraryRoot.path}${Platform.pathSeparator}import_$stamp');
    await importDir.create(recursive: true);

    final used = <String>{};
    var done = 0;
    for (final file in usable) {
      final base = safeFileName(file.name);
      var name = base;
      if (used.contains(name.toLowerCase())) {
        name = '${used.length + 1}_$base';
      }
      used.add(name.toLowerCase());
      try {
        await File(file.path!).copy('${importDir.path}${Platform.pathSeparator}$name');
      } on FileSystemException {
        // 单个文件失败不影响整批导入。
      }
      done++;
      onProgress?.call(done, usable.length);
    }

    final entries = await _core.scanDirectory(importDir.path);
    if (entries.isEmpty) {
      throw const LocalImportException('选中的文件无法读取或格式不受支持');
    }
    await _attachVideoCovers(entries);
    return _repository.importEntries(collectionId, entries);
  }

  /// SAF 引用式导入：只把 content:// URI 存库，不复制文件内容。
  /// 类型按文件名后缀判断（授权后可按需读取，导入时无需扫描整个文件）。
  Future<int> importSafFiles({
    required List<SafPickedFile> files,
    required int? collectionId,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final entries = <Map<String, dynamic>>[];
    for (final file in files) {
      final kind = SafUri.kindOf(file.name);
      if (kind == null || !SafUri.isSaf(file.uri)) continue;
      entries.add({
        'name': file.name,
        'path': file.uri,
        'kind': kind,
        'size': file.size,
        'modified': now,
      });
    }
    if (entries.isEmpty) {
      throw const LocalImportException('没有选中可导入的漫画文件');
    }
    await _attachVideoCovers(entries);
    return _repository.importEntries(collectionId, entries);
  }

  /// 视频条目在入库前截封面并记录时长（毫秒），修复合集页进度分母为 0。
  /// 原生侧封面通道已切到线程池，这里并发发起；分批处理避免一次压入过多调用。
  Future<void> _attachVideoCovers(List<Map<String, dynamic>> entries) async {
    final videos = <(Map<String, dynamic>, String)>[];
    for (final entry in entries) {
      if (entry['kind'] != 'video') continue;
      final source = entry['path'] as String? ?? '';
      if (source.isEmpty) continue;
      videos.add((entry, source));
    }
    if (videos.isEmpty) return;

    const batchSize = 4;
    for (var start = 0; start < videos.length; start += batchSize) {
      final end = (start + batchSize).clamp(0, videos.length);
      final batch = videos.sublist(start, end);
      await Future.wait(batch.map((item) async {
        final (entry, source) = item;
        // 单个视频截帧失败不影响其它条目。
        final result = await _cover.generateVideoCover(source);
        if (result == null) return;
        if (result.coverPath.isNotEmpty) entry['cover_path'] = result.coverPath;
        if (result.durationMs > 0) entry['total'] = result.durationMs;
      }));
    }
  }

  /// 导入真实目录（桌面端、或 Android 上可直接读取的目录）。
  Future<int> importDirectory({
    required String path,
    required int? collectionId,
  }) async {
    final dir = Directory(path);
    if (!await dir.exists()) {
      throw const LocalImportException('无法读取该文件夹，请改用“选择文件”多选');
    }
    final entries = await _core.scanDirectory(path);
    if (entries.isEmpty) {
      throw const LocalImportException('该文件夹没有可导入的文件，或系统未授权读取');
    }
    await _attachVideoCovers(entries);
    return _repository.importEntries(collectionId, entries);
  }
}

final localImportServiceProvider = Provider<LocalImportService>((ref) {
  return LocalImportService(
    ref.read(coreProvider),
    ref.read(libraryRepositoryProvider),
    ref.read(coverServiceProvider),
  );
});
