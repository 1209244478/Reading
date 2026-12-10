import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'cache_paths.dart';

/// Android SAF 文件引用：只保存 content:// URI，不复制文件内容。
/// URI 通过 takePersistableUriPermission 持久化授权，App 重启后仍可读取。
class SafPickedFile {
  const SafPickedFile({
    required this.uri,
    required this.name,
    required this.size,
  });

  final String uri;
  final String name;
  final int size;

  factory SafPickedFile.fromMap(Map<dynamic, dynamic> map) => SafPickedFile(
        uri: map['uri'] as String? ?? '',
        name: map['name'] as String? ?? '',
        size: (map['size'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toMap() => {'uri': uri, 'name': name, 'size': size};
}

/// SAF 相关的纯逻辑，便于单元测试。
class SafUri {
  const SafUri._();

  static bool isSaf(String path) => path.startsWith('content://');

  static String extensionOf(String name) {
    final i = name.lastIndexOf('.');
    return i < 0 || i == name.length - 1
        ? ''
        : name.substring(i + 1).toLowerCase();
  }

  /// 与 LocalImportService.supportedExtensions 保持一致。
  static const imageExtensions = {
    'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp', 'heic', 'avif',
  };
  static const videoExtensions = {
    'mp4', 'mkv', 'avi', 'mov', 'webm', 'flv', 'ts', 'm4v',
  };
  static const archiveExtensions = {'zip', 'cbz', 'rar', 'cbr', '7z', 'cb7'};
  static const pdfExtensions = {'pdf'};
  static const epubExtensions = {'epub', 'mobi'};

  static String? kindOf(String name) {
    final ext = extensionOf(name);
    if (imageExtensions.contains(ext)) return 'image';
    if (videoExtensions.contains(ext)) return 'video';
    if (archiveExtensions.contains(ext)) return 'archive';
    if (pdfExtensions.contains(ext)) return 'pdf';
    if (epubExtensions.contains(ext)) return 'epub';
    return null;
  }

  /// 缓存文件名：同一 URI 始终映射到同一路径，重复打开只覆盖不堆积。
  static String cacheFileName(String uri, String name) {
    final ext = extensionOf(name);
    final safeUri = uri.hashCode.toUnsigned(32).toRadixString(16);
    return ext.isEmpty ? 'saf_$safeUri' : 'saf_$safeUri.$ext';
  }
}

/// SAF 平台通道封装。
class SafStorageService {
  SafStorageService({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('com.wrz.reading_flutter/saf');

  final MethodChannel _channel;

  /// 调用系统文件选择器并持久化授权。返回空列表表示用户取消。
  /// 非 Android 平台由调用方改用 FilePicker。
  Future<List<SafPickedFile>> pickFiles() async {
    final result = await _channel.invokeListMethod<dynamic>('pick');
    if (result == null) return const [];
    return result
        .whereType<Map<dynamic, dynamic>>()
        .map(SafPickedFile.fromMap)
        .where((f) => SafUri.isSaf(f.uri))
        .toList();
  }

  /// 按需把 URI 内容读到应用缓存文件，返回可供 Rust/阅读器使用的本地路径。
  /// 这是临时的读取缓存，不是导入副本；同一 URI 复用同一文件。
  /// 已缓存且大小与源文件一致时直接复用，避免每次打开大视频都全量复制。
  Future<String> resolveToCache(SafPickedFile file, {int? expectedSize}) async {
    if (!SafUri.isSaf(file.uri)) return file.uri;
    final temp = await getTemporaryDirectory();
    final dir = Directory(
        '${temp.path}${Platform.pathSeparator}${AppCachePaths.saf}');
    if (!await dir.exists()) await dir.create(recursive: true);
    final dest =
        '${dir.path}${Platform.pathSeparator}${SafUri.cacheFileName(file.uri, file.name)}';
    final expected = expectedSize ?? file.size;
    if (expected > 0) {
      final cached = File(dest);
      if (await cached.exists()) {
        try {
          if (await cached.length() == expected) return dest;
        } on FileSystemException {
          // 读不到就重新复制。
        }
      }
    }
    await _channel.invokeMethod<String>('copyToCache', {
      'uri': file.uri,
      'dest': dest,
    });
    return dest;
  }

  /// 按数据库里的 path（URI）解析，文件名仅用于缓存扩展名。
  /// expectedSize 传数据库里的 file_size，命中缓存时无需复制整片。
  Future<String> resolvePath(
    String uri, {
    String name = '',
    int? expectedSize,
  }) =>
      resolveToCache(
        SafPickedFile(uri: uri, name: name, size: expectedSize ?? 0),
        expectedSize: expectedSize,
      );
}

final safStorageProvider = Provider<SafStorageService>((ref) {
  return SafStorageService();
});
