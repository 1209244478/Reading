import 'package:flutter_test/flutter_test.dart';

import '../lib/features/cast/receive_player_page.dart';
import '../lib/features/reader/media_player_page.dart';

void main() {
  group('播放器双击手势分区', () {
    test('左侧快退、中间播放暂停、右侧快进', () {
      const width = 1000.0;
      expect(PlayerGesture.zoneFor(100, width), SeekZone.rewind);
      expect(PlayerGesture.zoneFor(500, width), SeekZone.playPause);
      expect(PlayerGesture.zoneFor(900, width), SeekZone.forward);
    });

    test('边界与异常宽度回落到播放暂停', () {
      expect(PlayerGesture.zoneFor(319, 1000), SeekZone.rewind);
      expect(PlayerGesture.zoneFor(681, 1000), SeekZone.forward);
      expect(PlayerGesture.zoneFor(10, 0), SeekZone.playPause);
    });
  });

  group('接收媒体识别', () {
    test('DLNA 常见无扩展名流地址按视频处理', () {
      expect(ReceiveMedia.kindOf('http://192.168.1.2:8088/stream'),
          CastMediaKind.video);
      expect(ReceiveMedia.kindOf('http://192.168.1.2/video.mp4'),
          CastMediaKind.video);
      expect(ReceiveMedia.kindOf('http://192.168.1.2/poster.jpg'),
          CastMediaKind.image);
      expect(
          ReceiveMedia.kindOf('file:///tmp/a.txt'), CastMediaKind.unsupported);
    });
  });
}
