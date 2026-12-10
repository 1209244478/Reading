import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reading_flutter/features/reader/player_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channelName = 'com.wrz.reading_flutter/player';
  final calls = <MethodCall>[];
  Map<String, dynamic>? state;

  setUp(() {
    calls.clear();
    state = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel(channelName),
      (call) async {
        calls.add(call);
        switch (call.method) {
          case 'create':
            return {'playerId': 7, 'textureId': 42};
          case 'getState':
            return state;
          default:
            return null;
        }
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(channelName), null);
  });

  test('open 后拿到 textureId 并映射原生状态', () async {
    state = {
      'positionMs': 65000,
      'durationMs': 125000,
      'playing': true,
      'initialized': true,
      'error': null,
      'speed': 1.5,
      'audioTracks': [
        {'id': 'auto', 'title': '自动选择'},
        {'id': 'g0t0', 'title': '中文', 'language': 'zh', 'channels': '2'},
      ],
      'currentAudioTrackId': 'g0t0',
    };
    final controller = ExoPlayerController();
    await controller.open('content://provider/9', isNetwork: false);

    expect(controller.textureId, 42);
    expect(controller.position, const Duration(seconds: 65));
    expect(controller.duration, const Duration(seconds: 125));
    expect(controller.playing, true);
    expect(controller.initialized, true);
    expect(controller.speed, 1.5);
    expect(controller.audioTracks.length, 2);
    expect(controller.currentAudioTrackId, 'g0t0');
    expect(controller.error, isNull);
    await controller.dispose();
  });

  test('create 传入的是原始 SAF URI，不做复制', () async {
    state = {
      'positionMs': 0,
      'durationMs': 0,
      'playing': false,
      'initialized': true,
    };
    final controller = ExoPlayerController();
    await controller.open('content://provider/video/1', isNetwork: false);

    final create = calls.firstWhere((c) => c.method == 'create');
    expect(create.arguments['source'], 'content://provider/video/1');
    expect(create.arguments['isNetwork'], false);
    await controller.dispose();
  });

  test('控制指令带 playerId 下发', () async {
    state = {
      'positionMs': 0,
      'durationMs': 1000,
      'playing': false,
      'initialized': true,
    };
    final controller = ExoPlayerController();
    await controller.open('/tmp/a.mp4', isNetwork: false);
    await controller.seek(const Duration(seconds: 3));
    await controller.setRate(2.0);
    await controller.selectAudioTrack(
      const AudioTrackInfo(id: 'g0t0', title: '中文'),
    );
    await controller.pause();

    final seek = calls.firstWhere((c) => c.method == 'seek');
    expect(seek.arguments['playerId'], 7);
    expect(seek.arguments['positionMs'], 3000);
    final rate = calls.firstWhere((c) => c.method == 'setRate');
    expect(rate.arguments['rate'], 2.0);
    final track = calls.firstWhere((c) => c.method == 'selectAudioTrack');
    expect(track.arguments['id'], 'g0t0');
    await controller.dispose();
  });

  test('dispose 必须下发原生释放，避免退出页面后继续播放', () async {
    state = {
      'positionMs': 0,
      'durationMs': 1000,
      'playing': true,
      'initialized': true,
    };
    final controller = ExoPlayerController();
    await controller.open('/tmp/a.mp4', isNetwork: false);
    calls.clear();

    await controller.dispose();

    final dispose = calls.firstWhere((c) => c.method == 'dispose');
    expect(dispose.arguments['playerId'], 7);

    // 重复释放不应再次下发。
    calls.clear();
    await controller.dispose();
    expect(calls.any((c) => c.method == 'dispose'), false);
  });

  test('空地址不创建播放器且给出错误', () async {
    final controller = ExoPlayerController();
    await controller.open('', isNetwork: false);
    expect(calls.any((c) => c.method == 'create'), false);
    expect(controller.error, isNotNull);
    await controller.dispose();
  });

  test('AudioTrackInfo.label 拼接标题/语言/声道', () {
    const track = AudioTrackInfo(
      id: 'g0t0',
      title: '国语',
      language: 'zh',
      channels: '2',
    );
    expect(track.label, '国语 · zh · 2');
    expect(const AudioTrackInfo(id: 'g0t1').label, '音轨 g0t1');
  });

  group('视频宽高比', () {
    test('computeVideoAspectRatio 横屏/竖屏/旋转/未知', () {
      expect(computeVideoAspectRatio(1920, 1080, 0), closeTo(16 / 9, 0.001));
      expect(computeVideoAspectRatio(1080, 1920, 0), closeTo(0.5625, 0.001));
      expect(computeVideoAspectRatio(1920, 1080, 90), closeTo(0.5625, 0.001),
          reason: '旋转90度后宽高交换');
      expect(computeVideoAspectRatio(1920, 1080, 270), closeTo(0.5625, 0.001));
      expect(computeVideoAspectRatio(1920, 1080, 180), closeTo(16 / 9, 0.001));
      expect(computeVideoAspectRatio(0, 0, 0), isNull, reason: '未知尺寸回退');
      expect(computeVideoAspectRatio(-1, -1, 0), isNull);
    });

    test('控制器从 getState 解析 aspectRatio，宽高变化触发通知', () async {
      state = {
        'positionMs': 0,
        'durationMs': 1000,
        'playing': false,
        'initialized': true,
        'videoWidth': 640,
        'videoHeight': 480,
        'rotationDegrees': 0,
      };
      final controller = ExoPlayerController();
      var notifications = 0;
      controller.addListener(() => notifications++);
      await controller.open('/tmp/4by3.mp4', isNetwork: false);
      expect(controller.aspectRatio, closeTo(4 / 3, 0.001));

      // 模拟切换到竖屏视频
      state = {
        ...state!,
        'videoWidth': 1080,
        'videoHeight': 1920,
      };
      // open 里会先 poll 一次，再启动定时器；这里手动触发一次 poll 逻辑由定时器驱动，
      // 直接再次 open 模拟切源（会清空旧比例再解析新值）。
      await controller.open('/tmp/portrait.mp4', isNetwork: false);
      expect(controller.aspectRatio, closeTo(0.5625, 0.001));
      expect(notifications, greaterThan(0));
      await controller.dispose();
    });
  });
}
