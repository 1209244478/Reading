import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:reading_flutter/data/cover_service.dart';
import 'package:reading_flutter/data/models.dart';

void main() {
  group('封面与展示设置', () {
    test('标题行数元值与卡片比例', () {
      expect(DisplaySettings.titleLinesFromMeta(null), 2);
      expect(DisplaySettings.titleLinesFromMeta('3'), 3);
      expect(DisplaySettings.titleLinesFromMeta('4'), 4);
      expect(DisplaySettings.titleLinesFromMeta('all'), 0);
      expect(DisplaySettings.titleLinesLabel(0), '全部');
      expect(DisplaySettings.titleLinesToCardAspect(2) >
          DisplaySettings.titleLinesToCardAspect(0), isTrue);
    });

    test('时长格式化', () {
      expect(DisplaySettings.formatDurationMs(0), '0:00');
      expect(DisplaySettings.formatDurationMs(65000), '1:05');
      expect(DisplaySettings.formatDurationMs(3723000), '1:02:03');
    });

    test('封面文件名哈希跨调用稳定', () {
      expect(CoverService.stableHash('content://media/1.mp4'),
          CoverService.stableHash('content://media/1.mp4'));
      expect(CoverService.stableHash('a'), isNot(CoverService.stableHash('b')));
    });

    test('缩略图尺寸：大图等比缩到最长边 480，小图不放大', () {
      final (w1, h1) = CoverService.thumbnailSize(4000, 3000);
      expect(w1, 480);
      expect(h1, 360);
      final (w2, h2) = CoverService.thumbnailSize(3000, 4000);
      expect(w2, 360);
      expect(h2, 480);
      final (w3, h3) = CoverService.thumbnailSize(200, 100);
      expect(w3, 200);
      expect(h3, 100);
      final (w4, h4) = CoverService.thumbnailSize(0, 100);
      expect(w4, 0);
      expect(h4, 0);
    });
  });

  group('合集卡片进度', () {
    Comic comicOf({
      required String fileType,
      required int readProgress,
      required int total,
    }) =>
        Comic(
          title: 't',
          path: 'x',
          fileType: fileType,
          readProgress: readProgress,
          total: total,
          lastRead: 0,
        );

    test('视频按时间显示', () {
      final video = comicOf(
        fileType: 'video',
        readProgress: 65000,
        total: 125000,
      );
      expect(DisplaySettings.progressText(video), '1:05/2:05');
      expect(video.progress, closeTo(0.52, 0.01));
    });

    test('EPUB 按章节显示且第一章不是 0%', () {
      final epub = comicOf(fileType: 'epub', readProgress: 1, total: 5);
      expect(DisplaySettings.progressText(epub), '章节 2/5');
      expect(epub.progress, closeTo(0.4, 0.01));
      final first = comicOf(fileType: 'epub', readProgress: 0, total: 5);
      expect(first.progress, closeTo(0.2, 0.01));
    });

    test('图片/压缩包仍按页码显示', () {
      final comic = comicOf(fileType: 'archive', readProgress: 3, total: 5);
      expect(DisplaySettings.progressText(comic), '3/5');
      expect(comic.progress, closeTo(0.6, 0.01));
    });

    test('copyWith 可更新封面', () {
      final comic = comicOf(fileType: 'image', readProgress: 0, total: 1);
      final withCover = comic.copyWith(coverPath: '/docs/covers/cover_1.jpg');
      expect(withCover.coverPath, '/docs/covers/cover_1.jpg');
      expect(comic.coverPath, '');
    });
  });

  group('图片封面落盘', () {
    test('保存封面并清理同漫画旧封面', () async {
      final root = await Directory.systemTemp.createTemp('wrz_cover_test_');
      addTearDown(() => root.delete(recursive: true));
      final sourceA = File('${root.path}${Platform.pathSeparator}a.jpg');
      final sourceB = File('${root.path}${Platform.pathSeparator}b.jpg');
      await sourceA.writeAsBytes([1, 2, 3]);
      await sourceB.writeAsBytes([4, 5]);
      final docs = Directory('${root.path}${Platform.pathSeparator}docs');
      final service =
          CoverService(documentsDirectory: () async => docs);

      final first = await service.saveImageCover(7, sourceA.path);
      final second = await service.saveImageCover(7, sourceB.path);
      expect(first, isNotEmpty);
      expect(second, isNotEmpty);
      expect(await File(first).exists(), isFalse, reason: '旧封面应被清理');
      expect(await File(second).readAsBytes(), [4, 5]);
    });
  });
}
