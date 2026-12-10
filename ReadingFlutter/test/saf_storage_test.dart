import 'package:flutter_test/flutter_test.dart';
import 'package:reading_flutter/data/saf_storage.dart';

void main() {
  group('SAF URI 判定', () {
    test('只有 content:// 被视为 SAF 引用', () {
      expect(SafUri.isSaf('content://com.android.providers/downloads/42'), true);
      expect(SafUri.isSaf('/storage/emulated/0/a.mp4'), false);
      expect(SafUri.isSaf('file:///tmp/a.zip'), false);
      expect(SafUri.isSaf(''), false);
    });
  });

  group('按文件名推断媒体类型', () {
    test('图片/视频/压缩包/PDF/EPUB 都能识别', () {
      expect(SafUri.kindOf('封面.JPG'), 'image');
      expect(SafUri.kindOf('视频.mp4'), 'video');
      expect(SafUri.kindOf('漫画.cbz'), 'archive');
      expect(SafUri.kindOf('书.pdf'), 'pdf');
      expect(SafUri.kindOf('小说.epub'), 'epub');
      expect(SafUri.kindOf('notes.txt'), null);
    });
  });

  group('缓存文件名', () {
    test('同一 URI 稳定、不同 URI 不同，并保留扩展名', () {
      const uri = 'content://com.android.providers/downloads/42';
      final a = SafUri.cacheFileName(uri, '漫画.zip');
      final b = SafUri.cacheFileName(uri, '漫画.zip');
      final c = SafUri.cacheFileName('$uri-other', '漫画.zip');
      expect(a, b);
      expect(a, isNot(c));
      expect(a.endsWith('.zip'), true);
      expect(SafUri.cacheFileName(uri, 'noext').contains('/'), false);
      // 投屏时 Rust 流服务按扩展名设置 Content-Type，视频扩展名必须保留。
      expect(SafUri.cacheFileName(uri, '电影.mkv').endsWith('.mkv'), true);
    });
  });

  test('平台返回的结果可转换为 SafPickedFile', () {
    final file = SafPickedFile.fromMap({
      'uri': 'content://provider/1',
      'name': 'a.mp4',
      'size': 123,
    });
    expect(file.uri, 'content://provider/1');
    expect(file.name, 'a.mp4');
    expect(file.size, 123);
    expect(file.toMap()['uri'], file.uri);
  });
}
