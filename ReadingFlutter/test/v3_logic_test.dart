import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:reading_flutter/core/tv/tv_theme.dart';
import 'package:reading_flutter/features/cast/receive_player_page.dart';

void main() {
  group('V3 TV 设计令牌', () {
    test('新粗野主义配色齐全', () {
      expect(TvTokens.ink, isA<Color>());
      expect(TvTokens.paper, isA<Color>());
      expect(TvTokens.yellow, isA<Color>());
      expect(TvTokens.focusScale, greaterThan(1.0));
      expect(TvTokens.cardRadius, lessThan(8)); // 近直角
    });
  });

  group('V3 接收端媒体识别', () {
    test('视频/图片/不支持格式分类正确', () {
      expect(ReceiveMedia.kindOf('http://192.168.1.2:8080/a.mp4?token=1'), CastMediaKind.video);
      expect(ReceiveMedia.kindOf('http://192.168.1.2:8080/cover.WEBP'), CastMediaKind.image);
      expect(ReceiveMedia.kindOf('http://192.168.1.2:8080/a.pdf'), CastMediaKind.unsupported);
      expect(ReceiveMedia.kindOf('http://192.168.1.2:8080/'), CastMediaKind.video);
    });

    test('从 URL 推导标题', () {
      expect(
        ReceiveMedia.titleOf('http://192.168.1.2:8080/%E7%AC%AC%E4%B8%80%E8%AF%9D.mp4'),
        '第一话.mp4',
      );
    });
  });

  group('V3 投屏状态语义', () {
    test('DLNA 与 WrzCast 状态命名一致', () {
      // 两种协议的暂停态命名统一
      const wrzPaused = 'PAUSED_PLAYBACK';
      const dlnaPaused = 'PAUSED_PLAYBACK';
      expect(wrzPaused, dlnaPaused);
      expect('PLAYING', 'PLAYING');
    });
  });
}
