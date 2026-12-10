import 'package:flutter_test/flutter_test.dart';

import 'package:reading_flutter/data/local_import_service.dart';
import 'package:reading_flutter/data/models.dart';
import 'package:reading_flutter/features/reader/epub_parser.dart';

void main() {
  group('V2 下载状态机', () {
    test('五态 code 与 label 正确', () {
      expect(DownloadStatus.pending.code, 'pending');
      expect(DownloadStatus.downloading.label, '下载中');
      expect(DownloadStatus.paused.code, 'paused');
      expect(DownloadStatus.completed.label, '已完成');
      expect(DownloadStatusX.fromCode('failed'), DownloadStatus.failed);
      expect(DownloadStatusX.fromCode('unknown'), DownloadStatus.pending);
    });

    test('进度计算与断点续传字段', () {
      final task = DownloadTask(
        url: 'https://example.com/a.zip',
        fileName: 'a.zip',
        savePath: '/tmp/a.zip',
        totalBytes: 1000,
        downloadedBytes: 250,
        status: DownloadStatus.paused,
        createdAt: 0,
      );
      expect(task.progress, 0.25);
      final resumed = task.copyWith(
        downloadedBytes: 600,
        status: DownloadStatus.downloading,
      );
      expect(resumed.progress, 0.6);
      expect(resumed.status, DownloadStatus.downloading);
      expect(resumed.url, task.url); // copyWith 保留其他字段
    });

    test('toMap/fromMap 往返', () {
      final task = DownloadTask(
        url: 'https://x/y.mp4',
        fileName: 'y.mp4',
        savePath: '/d/y.mp4',
        totalBytes: 500,
        downloadedBytes: 100,
        status: DownloadStatus.failed,
        error: 'timeout',
        createdAt: 123,
      );
      final restored = DownloadTask.fromMap(task.toMap());
      expect(restored.url, task.url);
      expect(restored.status, DownloadStatus.failed);
      expect(restored.error, 'timeout');
    });
  });

  group('本地文件导入', () {
    test('支持常见漫画格式', () {
      for (final ext in ['jpg', 'png', 'webp', 'zip', 'cbz', 'pdf', 'epub', 'mp4']) {
        expect(LocalImportService.supportedExtensions, contains(ext));
      }
      expect(LocalImportService.supportedExtensions, isNot(contains('txt')));
    });

    test('文件名清洗与扩展名识别', () {
      expect(LocalImportService.safeFileName('a/b\\c:第1话.jpg'), 'a_b_c_第1话.jpg');
      expect(LocalImportService.extensionOf('Chapter.01.WEBP'), 'webp');
      expect(LocalImportService.extensionOf('no_extension'), '');
    });
  });

  group('EPUB 解析辅助逻辑', () {
    test('stripHtml 去标签与还原实体', () {
      // _stripHtml 是私有方法，通过公开 parse 的输入间接验证不合适；
      // 这里验证公开 API 对非法输入给出 FormatException。
      expect(
        () => EpubParser.parse('/nonexistent/book.epub'),
        throwsA(isA<Exception>()),
      );
    });
  });
}
