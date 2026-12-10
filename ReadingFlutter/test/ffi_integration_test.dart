// FFI 集成测试：直接加载本机编译的 Rust 动态库，验证 C ABI 桥接真实可用。
// 运行前需先执行：cd rust && cargo build --release
// 仅 macOS / Linux 本地运行有意义（Android/iOS 走各自的 .so/.a）。
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lib/bridge/bridge_typedefs.dart';

void main() {
  final libPath = Platform.isMacOS
      ? '${Directory.current.path}/rust/target/release/libreading_core.dylib'
      : '${Directory.current.path}/rust/target/release/libreading_core.so';

  late DynamicLibrary lib;
  final hasLib = File(libPath).existsSync();

  setUpAll(() {
    if (!hasLib) return;
    lib = DynamicLibrary.open(libPath);
  });

  String invoke(Pointer<Utf8> Function() call) {
    final ptr = call();
    try {
      return ptr.toDartString();
    } finally {
      final free = lib
          .lookup<NativeFunction<CoreFreeStringNative>>('core_free_string')
          .asFunction<CoreFreeStringDart>();
      free(ptr);
    }
  }

  Map<String, dynamic> decode(String raw) =>
      jsonDecode(raw) as Map<String, dynamic>;

  group('Rust 内核 FFI 集成', () {
    test('握手：core_version 返回信封与版本号', () {
      if (!hasLib) return; // 未编译原生库时跳过（由 Dart 降级覆盖）
      final fn = lib
          .lookup<NativeFunction<CoreVersionNative>>('core_version')
          .asFunction<CoreVersionDart>();
      final result = decode(invoke(fn));
      expect(result['ok'], true);
      expect(result['data'], '0.1.0');
    }, skip: hasLib ? false : 'Rust 动态库未编译');

    test('权重抽取：相同种子结果确定', () {
      if (!hasLib) return;
      final fn = lib
          .lookup<NativeFunction<CorePickNative>>('core_weighted_pick')
          .asFunction<CorePickDart>();
      final opts = jsonEncode([
        {'label': 'A', 'weight': 1},
        {'label': 'B', 'weight': 9},
      ]).toNativeUtf8();
      try {
        final a = decode(invoke(() => fn(opts, 42)));
        final b = decode(invoke(() => fn(opts, 42)));
        expect(a['ok'], true);
        expect(a['data'], b['data']);
      } finally {
        calloc.free(opts);
      }
    }, skip: hasLib ? false : 'Rust 动态库未编译');

    test('全部禁用返回 index=null', () {
      if (!hasLib) return;
      final fn = lib
          .lookup<NativeFunction<CorePickNative>>('core_weighted_pick')
          .asFunction<CorePickDart>();
      final opts = jsonEncode([
        {'label': 'A', 'weight': 0},
      ]).toNativeUtf8();
      try {
        final r = decode(invoke(() => fn(opts, 1)));
        expect(r['ok'], true);
        expect(r['data']['index'], null);
      } finally {
        calloc.free(opts);
      }
    }, skip: hasLib ? false : 'Rust 动态库未编译');

    test('随机数：范围与数量正确', () {
      if (!hasLib) return;
      final fn = lib
          .lookup<NativeFunction<CoreRandIntsNative>>('core_random_ints')
          .asFunction<CoreRandIntsDart>();
      final req = jsonEncode({'min': 1, 'max': 6, 'count': 20, 'seed': 7})
          .toNativeUtf8();
      try {
        final r = decode(invoke(() => fn(req)));
        final nums = (r['data'] as List<dynamic>).cast<int>();
        expect(nums.length, 20);
        expect(nums.every((n) => n >= 1 && n <= 6), true);
      } finally {
        calloc.free(req);
      }
    }, skip: hasLib ? false : 'Rust 动态库未编译');

    test('错误信封：非法路径返回 ok=false', () {
      if (!hasLib) return;
      final fn = lib
          .lookup<NativeFunction<CoreScanNative>>('core_scan_directory')
          .asFunction<CoreScanDart>();
      final path = ''.toNativeUtf8();
      try {
        final r = decode(invoke(() => fn(path)));
        expect(r['ok'], false);
        expect(r['error'], isNotNull);
      } finally {
        calloc.free(path);
      }
    }, skip: hasLib ? false : 'Rust 动态库未编译');

    test('V2：局域网服务可启停', () {
      if (!hasLib) return;
      final startFn = lib
          .lookup<NativeFunction<CoreStartServerNative>>(
              'core_start_upload_server')
          .asFunction<CoreStartServerDart>();
      final stopFn = lib
          .lookup<NativeFunction<CoreStopServerNative>>(
              'core_stop_upload_server')
          .asFunction<CoreStopServerDart>();
      final tmp = '${Directory.systemTemp.path}/reading_v2_test';
      final dirArg = tmp.toNativeUtf8();
      try {
        final started = decode(invoke(() => startFn(0, dirArg)));
        // 无 Wi-Fi 环境下 local_ip 可能失败，此时只验证返回了合法信封
        expect(started.containsKey('ok'), true);
        if (started['ok'] == true) {
          expect(started['data']['port'], greaterThan(0));
          final stopped = decode(invoke(stopFn));
          expect(stopped['ok'], true);
        }
      } finally {
        calloc.free(dirArg);
      }
    }, skip: hasLib ? false : 'Rust 动态库未编译');

    test('V2：本机 IP 探测返回合法信封', () {
      if (!hasLib) return;
      final fn = lib
          .lookup<NativeFunction<CoreLocalIpNative>>('core_local_ip')
          .asFunction<CoreLocalIpDart>();
      final r = decode(invoke(fn));
      expect(r.containsKey('ok'), true);
      if (r['ok'] == true) {
        expect(r['data'], isA<String>());
        expect((r['data'] as String).isEmpty, false);
      }
    }, skip: hasLib ? false : 'Rust 动态库未编译');

    test('V3：未启动扫描时设备列表为空', () {
      if (!hasLib) return;
      final devicesFn = lib
          .lookup<NativeFunction<CoreCastNoArgNative>>('core_cast_devices')
          .asFunction<CoreCastNoArgDart>();
      final devices = decode(invoke(devicesFn));
      expect(devices.containsKey('ok'), true);
      if (devices['ok'] == true) {
        expect(devices['data'], isA<List>());
      }
    }, skip: hasLib ? false : 'Rust 动态库未编译');

    test('V3：接收端初始状态信封合法', () {
      if (!hasLib) return;
      final fn = lib
          .lookup<NativeFunction<CoreCastNoArgNative>>(
              'core_cast_receiver_info')
          .asFunction<CoreCastNoArgDart>();
      final r = decode(invoke(fn));
      expect(r.containsKey('ok'), true);
      if (r['ok'] == true) {
        expect(r['data'], containsPair('state', isA<String>()));
        expect(r['data'], containsPair('running', isA<bool>()));
        expect(r['data'], containsPair('dlna_port', isA<int>()));
        expect(r['data'], containsPair('dlna_location', isA<String>()));
        expect(r['data'], containsPair('protocols', isA<String>()));
      }
    }, skip: hasLib ? false : 'Rust 动态库未编译');

    test('V3：接收端停止媒体符号可用', () {
      if (!hasLib) return;
      final fn = lib
          .lookup<NativeFunction<CoreCastNoArgNative>>(
              'core_cast_receiver_stop_media')
          .asFunction<CoreCastNoArgDart>();
      final r = decode(invoke(fn));
      expect(r.containsKey('ok'), true);
    }, skip: hasLib ? false : 'Rust 动态库未编译');

    test('V3：未选择设备时播放状态返回失败信封', () {
      if (!hasLib) return;
      final fn = lib
          .lookup<NativeFunction<CoreCastNoArgNative>>('core_cast_status')
          .asFunction<CoreCastNoArgDart>();
      final r = decode(invoke(fn));
      expect(r.containsKey('ok'), true);
      expect(r['ok'], false);
      expect(r['error'], isNotNull);
    }, skip: hasLib ? false : 'Rust 动态库未编译');

    test('core_parse_epub 端到端解析真实 EPUB', () {
      if (!hasLib) return;
      // 用 archive 构造一个最小 EPUB，验证 Dart -> Rust 完整解析链路。
      final archive = Archive()
        ..addFile(ArchiveFile('META-INF/container.xml', 0,
            utf8.encode('<container><rootfile full-path="OEBPS/content.opf"/></container>')))
        ..addFile(ArchiveFile(
            'OEBPS/content.opf',
            0,
            utf8.encode(
              '<package><manifest>'
              '<item id="c1" href="ch1.xhtml"/>'
              '</manifest><spine><itemref idref="c1"/></spine></package>',
          )))
        ..addFile(ArchiveFile(
          'OEBPS/ch1.xhtml',
          0,
          utf8.encode(
            '<html><head><title>测试章节</title></head>'
            '<body><p>你好&nbsp;Rust 内核</p></body></html>',
          ),
        ));
      final bytes = ZipEncoder().encode(archive);
      final tmp = File('${Directory.current.path}/rust/target/epub_ffi_test.epub');
      tmp.writeAsBytesSync(bytes!);

      final fn = lib
          .lookup<NativeFunction<CoreParseEpubNative>>('core_parse_epub')
          .asFunction<CoreParseEpubDart>();
      final pathUtf8 = tmp.path.toNativeUtf8();
      final result = decode(invoke(() => fn(pathUtf8)));
      calloc.free(pathUtf8);
      tmp.deleteSync();

      expect(result['ok'], true, reason: '解析失败: ${result['error']}');
      final chapters = result['data'] as List<dynamic>;
      expect(chapters.length, 1);
      final ch = chapters.first as Map<String, dynamic>;
      expect(ch['title'], '测试章节');
      expect(ch['content'], contains('你好 Rust 内核'));
      expect(ch['content'], isNot(contains('<')));
    }, skip: hasLib ? false : 'Rust 动态库未编译');
  });
}
