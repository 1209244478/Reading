import 'package:flutter_test/flutter_test.dart';
import 'package:reading_flutter/features/reader/reader_chapters.dart';

void main() {
  const root = '/tmp/comic_archive/1_abc';

  group('章节划分', () {
    test('按直接父目录分组，父目录自身图片与子目录图片不混在一起', () {
      final paths = [
        '$root/第一章/1.jpg',
        '$root/第一章/2.jpg',
        '$root/第二章/cover.jpg',
        '$root/第二章/上/1.jpg',
        '$root/第二章/下/1.jpg',
      ];
      final chapters = splitIntoChapters(paths, root);

      expect(chapters.map((c) => c.name), [
        '第一章',
        '第二章',
        '第二章 / 上',
        '第二章 / 下',
      ]);
      expect(chapters[0].indices, [0, 1]);
      expect(chapters[1].indices, [2]);
      expect(chapters[2].indices, [3]);
      expect(chapters[3].indices, [4]);
    });

    test('同一目录的图片即使被子目录夹在中间也归同一章', () {
      final paths = [
        '$root/第二章/1.jpg',
        '$root/第二章/上/1.jpg',
        '$root/第二章/z.jpg',
      ];
      final chapters = splitIntoChapters(paths, root);
      expect(chapters.map((c) => c.name), ['第二章', '第二章 / 上']);
      expect(chapters[0].indices, [0, 2]);
      expect(chapters[1].indices, [1]);
    });

    test('根目录图片归入默认章节', () {
      final paths = [
        '$root/1.jpg',
        '$root/第一章/1.jpg',
      ];
      final chapters = splitIntoChapters(paths, root);
      expect(chapters.first.name, '默认章节');
      expect(chapters.first.indices, [0]);
    });

    test('空列表没有章节', () {
      expect(splitIntoChapters(const [], root), isEmpty);
    });
  });

  group('排序', () {
    test('自然排序第2章排在第10章之前', () {
      expect(naturalCompareText('第2章', '第10章'), lessThan(0));
      expect(naturalCompareText('2.jpg', '10.jpg'), lessThan(0));
    });

    test('倒序只反转章内索引，章节顺序不变', () {
      final chapters = splitIntoChapters(
        ['$root/第一章/1.jpg', '$root/第一章/2.jpg', '$root/第二章/1.jpg'],
        root,
      );
      expect(orderedIndices(chapters[0], 'asc'), [0, 1]);
      expect(orderedIndices(chapters[0], 'desc'), [1, 0]);
      expect(orderedIndices(chapters[1], 'desc'), [2]);
    });
  });
}
