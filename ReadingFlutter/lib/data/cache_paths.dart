/// 应用临时目录下的可再生缓存子目录名。
/// 集中定义，避免阅读页 / SAF 通道 / 清理服务各自硬编码导致漂移。
class AppCachePaths {
  const AppCachePaths._();

  /// zip / cbz 解压出来的图片。
  static const archive = 'comic_archive';

  /// SAF content:// URI 按需读取出来的临时文件。
  static const saf = 'saf_cache';
}
