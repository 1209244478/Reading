import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

/// 封面文件放在应用文档目录（不是临时缓存），清缓存时不会被删掉。
/// 图片封面从已解压的页面复制；视频封面由 Android MediaMetadataRetriever 截帧。
class CoverService {
  CoverService({
    MethodChannel? channel,
    Future<Directory> Function()? documentsDirectory,
  })  : _channel = channel ??
            const MethodChannel('com.wrz.reading_flutter/cover'),
        _documentsDirectory = documentsDirectory ?? getApplicationDocumentsDirectory;

  final MethodChannel _channel;
  final Future<Directory> Function() _documentsDirectory;

  static const String coverDirName = 'covers';

  /// 与路径哈希不同：字符串 hashCode 不保证跨进程稳定，封面文件名要稳定。
  static String stableHash(String value) {
    var hash = 0x811c9dc5;
    for (final unit in value.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  static String extensionOf(String path) {
    final name = path.split(Platform.pathSeparator).last;
    final i = name.lastIndexOf('.');
    if (i < 0 || i == name.length - 1) return '.jpg';
    return name.substring(i).toLowerCase();
  }

  /// 封面缩略图最大边长。合集卡片尺寸远小于此，480 足够清晰又省空间。
  static const int thumbnailMaxSide = 480;

  /// 按比例计算缩略图尺寸，最长边不超过 [maxSide]。
  /// 抽成纯函数便于单测；小图不会被放大。
  static (int, int) thumbnailSize(int width, int height, {int maxSide = thumbnailMaxSide}) {
    if (width <= 0 || height <= 0) return (0, 0);
    if (width <= maxSide && height <= maxSide) return (width, height);
    final scale = maxSide / (width > height ? width : height);
    return ((width * scale).round(), (height * scale).round());
  }

  Future<Directory> _coverDir() async {
    final docs = await _documentsDirectory();
    final dir = Directory(
        '${docs.path}${Platform.pathSeparator}$coverDirName');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// 从图片页生成缩略图作为封面，返回持久路径；原图不存在时返回空串。
  /// 旧实现直接复制原图：一张 4K 漫画页几 MB，既占空间又拖慢卡片解码。
  /// 现在统一输出 PNG 缩略图（最长边 480），体积通常缩小 10~50 倍。
  Future<String> saveImageCover(int comicId, String imagePath) async {
    final source = File(imagePath);
    if (!await source.exists()) return '';
    final dir = await _coverDir();
    // 封面统一用 .png：dart:ui 仅支持 PNG 编码，480px PNG 仍远小于 4K 原图。
    final name = 'cover_${comicId}_${stableHash(imagePath)}.png';
    final dest = File('${dir.path}${Platform.pathSeparator}$name');

    final thumb = await makeThumbnail(source);
    if (thumb != null) {
      await dest.writeAsBytes(thumb, flush: true);
    } else {
      // 解码失败（损坏图片 / 不支持格式）降级为直接复制，保证封面仍能设置。
      await source.copy(dest.path);
    }
    await removeOtherCovers(comicId, keep: dest.path);
    return dest.path;
  }

  /// 把图片编码成长边 [maxSide] 的 PNG 缩略图字节；失败返回 null。
  /// 使用 dart:ui 引擎解码，Android / iOS 通用，无需原生插件。
  static Future<Uint8List?> makeThumbnail(
    File source, {
    int maxSide = thumbnailMaxSide,
  }) async {
    try {
      final codec = await ui.instantiateImageCodec(await source.readAsBytes());
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final (w, h) = thumbnailSize(image.width, image.height, maxSide: maxSide);
      if (w == 0 || h == 0) {
        image.dispose();
        codec.dispose();
        return null;
      }
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawImageRect(
        image,
        ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        ui.Paint()..filterQuality = ui.FilterQuality.medium,
      );
      final picture = recorder.endRecording();
      final scaled = await picture.toImage(w, h);
      // dart:ui 支持 PNG 编码；480px PNG 通常仅数百 KB，远小于原图。
      final data = await scaled.toByteData(format: ui.ImageByteFormat.png);
      scaled.dispose();
      image.dispose();
      codec.dispose();
      if (data == null) return null;
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } on Object {
      // 任何解码/编码异常都返回 null，由调用方降级。
      return null;
    }
  }

  Future<void> removeOtherCovers(int comicId, {String keep = ''}) async {
    final dir = await _coverDir();
    final prefix = 'cover_${comicId}_';
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File || entity.path == keep) continue;
      final name = entity.path.split(Platform.pathSeparator).last;
      if (name.startsWith(prefix)) {
        try {
          await entity.delete();
        } on FileSystemException {
          // 删除失败不影响封面设置。
        }
      }
    }
  }

  /// 视频封面由原生侧读取 content:// URI 或本地路径截帧。
  /// 失败只返回 null，不阻断导入；同时返回视频时长（毫秒）供进度显示。
  Future<VideoCoverResult?> generateVideoCover(String source) async {
    if (!Platform.isAndroid) return null;
    final dir = await _coverDir();
    final dest =
        '${dir.path}${Platform.pathSeparator}cover_video_${stableHash(source)}.jpg';
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'videoThumbnail',
        {'source': source, 'dest': dest},
      );
      if (result == null) return null;
      final path = result['path'] as String?;
      if (path == null || path.isEmpty) return null;
      return VideoCoverResult(
        coverPath: path,
        durationMs: (result['duration'] as num?)?.toInt() ?? 0,
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}

class VideoCoverResult {
  const VideoCoverResult({required this.coverPath, required this.durationMs});

  final String coverPath;
  final int durationMs;
}

final coverServiceProvider = Provider<CoverService>((ref) => CoverService());
