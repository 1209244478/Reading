import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'bridge_typedefs.dart';

/// Rust 内核调用结果。由 JSON 信封解码而来。
class BridgeResult<T> {
  BridgeResult._({required this.ok, this.data, this.error});
  factory BridgeResult.success(T data) => BridgeResult._(ok: true, data: data);
  factory BridgeResult.failure(String error) =>
      BridgeResult._(ok: false, error: error);

  final bool ok;
  final T? data;
  final String? error;

  /// 成功时返回数据，失败时抛出异常（调用方可自行检查 ok）。
  T get requireData {
    if (!ok || data == null) {
      throw NativeBridgeException(error ?? '内核调用失败');
    }
    return data as T;
  }
}

/// 解析 C ABI 的 JSON 信封。独立成顶层函数便于单测：
/// Rust 的 `Envelope::success(())` 序列化后 `data` 是 null，
/// 直接 `null as bool` 会抛异常，让投屏扫描等无返回值函数误判为失败。
BridgeResult<T> decodeBridgeEnvelope<T>(Map<String, dynamic> envelope) {
  if (envelope['ok'] == true) {
    final data = envelope['data'];
    if (data == null && T == bool) {
      return BridgeResult.success(true as T);
    }
    return BridgeResult.success(data as T);
  }
  return BridgeResult.failure(envelope['error']?.toString() ?? '未知错误');
}

/// 高层的、类型安全的 Rust 内核门面。
///
/// 设计要点：
/// - 所有原生函数返回 JSON 信封 `{"ok":bool,"data":...,"error":...}`；
/// - 返回的 char* 立即拷贝为 Dart String 并调用 core_free_string 释放；
/// - 原生库不存在时抛出 NativeBridgeException，由上层决定是否降级。
class NativeBridge {
  NativeBridge._();
  static final NativeBridge instance = NativeBridge._();

  DynamicLibrary? _lib;
  CoreFreeStringDart? _freeString;

  /// 加载原生库。Android 直接 dlopen；iOS 静态链接进进程，用 process()。
  DynamicLibrary get _library {
    if (_lib != null) return _lib!;
    try {
      if (Platform.isIOS) {
        _lib = DynamicLibrary.process();
      } else if (Platform.isAndroid) {
        _lib = DynamicLibrary.open('libreading_core.so');
      } else if (Platform.isMacOS) {
        _lib = DynamicLibrary.open('libreading_core.dylib');
      } else {
        _lib = DynamicLibrary.open('libreading_core.so');
      }
      _freeString = _lib!
          .lookup<NativeFunction<CoreFreeStringNative>>('core_free_string')
          .asFunction<CoreFreeStringDart>();
      return _lib!;
    } catch (e) {
      throw NativeBridgeException('无法加载 Rust 内核（是否已编译原生库？）: $e');
    }
  }

  Map<String, dynamic> _invoke(Pointer<Utf8> Function() call) {
    final ptr = call();
    String raw;
    try {
      raw = ptr.toDartString();
    } finally {
      _freeString?.call(ptr);
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw NativeBridgeException('内核返回格式错误: $raw');
    }
    return decoded;
  }

  BridgeResult<T> _unwrap<T>(Map<String, dynamic> envelope) =>
      decodeBridgeEnvelope<T>(envelope);

  /// 握手：返回内核版本，用于确认原生库已正确加载。
  BridgeResult<String> version() {
    try {
      final fn = _library
          .lookup<NativeFunction<CoreVersionNative>>('core_version')
          .asFunction<CoreVersionDart>();
      return _unwrap<String>(_invoke(fn));
    } on NativeBridgeException {
      rethrow;
    } catch (e) {
      return BridgeResult.failure(e.toString());
    }
  }

  BridgeResult<Map<String, dynamic>> scanDirectory(String path) {
    final utf8 = path.toNativeUtf8();
    try {
      final fn = _library
          .lookup<NativeFunction<CoreScanNative>>('core_scan_directory')
          .asFunction<CoreScanDart>();
      return _unwrap<Map<String, dynamic>>(_invoke(() => fn(utf8)));
    } catch (e) {
      return BridgeResult.failure(e.toString());
    } finally {
      calloc.free(utf8);
    }
  }

  BridgeResult<Map<String, dynamic>> inspectArchive(String path) {
    final utf8 = path.toNativeUtf8();
    try {
      final fn = _library
          .lookup<NativeFunction<CoreInspectNative>>('core_inspect_archive')
          .asFunction<CoreInspectDart>();
      return _unwrap<Map<String, dynamic>>(_invoke(() => fn(utf8)));
    } catch (e) {
      return BridgeResult.failure(e.toString());
    } finally {
      calloc.free(utf8);
    }
  }

  /// 把 zip/cbz 内的图片解压到 [outDir]，返回自然排序后的图片路径列表。
  BridgeResult<List<String>> extractArchive(String path, String outDir) {
    final pathUtf8 = path.toNativeUtf8();
    final dirUtf8 = outDir.toNativeUtf8();
    try {
      final fn = _library
          .lookup<NativeFunction<CoreExtractNative>>('core_extract_archive')
          .asFunction<CoreExtractDart>();
      // JSON 解码得到 List<dynamic>，需逐元素转 String 再返回。
      final raw = _unwrap<List<dynamic>>(_invoke(() => fn(pathUtf8, dirUtf8)));
      if (!raw.ok) return BridgeResult.failure(raw.error ?? '解压失败');
      return BridgeResult.success(
          raw.requireData.map((e) => e.toString()).toList());
    } catch (e) {
      return BridgeResult.failure(e.toString());
    } finally {
      calloc.free(pathUtf8);
      calloc.free(dirUtf8);
    }
  }

  /// 解析 EPUB，返回章节 Map 列表（每项含 title/content/index）。
  BridgeResult<List<Map<String, dynamic>>> parseEpub(String path) {
    final pathUtf8 = path.toNativeUtf8();
    try {
      final fn = _library
          .lookup<NativeFunction<CoreParseEpubNative>>('core_parse_epub')
          .asFunction<CoreParseEpubDart>();
      final raw = _unwrap<List<dynamic>>(_invoke(() => fn(pathUtf8)));
      if (!raw.ok) return BridgeResult.failure(raw.error ?? 'EPUB 解析失败');
      return BridgeResult.success(
          raw.requireData.map((e) => Map<String, dynamic>.from(e as Map)).toList());
    } catch (e) {
      return BridgeResult.failure(e.toString());
    } finally {
      calloc.free(pathUtf8);
    }
  }

  /// options: [{'label': '火锅', 'weight': 3}, ...]
  BridgeResult<Map<String, dynamic>> weightedPick(
    List<Map<String, dynamic>> options, {
    int seed = 0,
  }) {
    final utf8 = jsonEncode(options).toNativeUtf8();
    try {
      final fn = _library
          .lookup<NativeFunction<CorePickNative>>('core_weighted_pick')
          .asFunction<CorePickDart>();
      return _unwrap<Map<String, dynamic>>(_invoke(() => fn(utf8, seed)));
    } catch (e) {
      return BridgeResult.failure(e.toString());
    } finally {
      calloc.free(utf8);
    }
  }

  BridgeResult<bool> flipCoin({int seed = 0}) {
    try {
      final fn = _library
          .lookup<NativeFunction<CoreFlipNative>>('core_flip_coin')
          .asFunction<CoreFlipDart>();
      return _unwrap<bool>(_invoke(() => fn(seed)));
    } catch (e) {
      return BridgeResult.failure(e.toString());
    }
  }

  BridgeResult<List<int>> randomInts({
    required int min,
    required int max,
    required int count,
    int seed = 0,
  }) {
    final payload = jsonEncode({
      'min': min,
      'max': max,
      'count': count,
      'seed': seed,
    });
    final utf8 = payload.toNativeUtf8();
    try {
      final fn = _library
          .lookup<NativeFunction<CoreRandIntsNative>>('core_random_ints')
          .asFunction<CoreRandIntsDart>();
      final raw = _unwrap<List<dynamic>>(_invoke(() => fn(utf8)));
      return raw.ok
          ? BridgeResult.success(
              (raw.data ?? []).map((e) => (e as num).toInt()).toList())
          : BridgeResult.failure(raw.error ?? '未知错误');
    } catch (e) {
      return BridgeResult.failure(e.toString());
    } finally {
      calloc.free(utf8);
    }
  }

  // ── V2 局域网服务 ──────────────────────────────────────────

  /// 探测本机局域网 IP。
  BridgeResult<String> localIp() {
    try {
      final fn = _library
          .lookup<NativeFunction<CoreLocalIpNative>>('core_local_ip')
          .asFunction<CoreLocalIpDart>();
      return _unwrap<String>(_invoke(fn));
    } catch (e) {
      return BridgeResult.failure(e.toString());
    }
  }

  /// 启动上传接收服务，返回 {"ip": "...", "port": 8080}。
  BridgeResult<Map<String, dynamic>> startUploadServer({
    int port = 0,
    required String saveDir,
  }) {
    final utf8 = saveDir.toNativeUtf8();
    try {
      final fn = _library
          .lookup<NativeFunction<CoreStartServerNative>>(
              'core_start_upload_server')
          .asFunction<CoreStartServerDart>();
      return _unwrap<Map<String, dynamic>>(_invoke(() => fn(port, utf8)));
    } catch (e) {
      return BridgeResult.failure(e.toString());
    } finally {
      calloc.free(utf8);
    }
  }

  /// 停止上传接收服务。
  BridgeResult<bool> stopUploadServer() {
    try {
      final fn = _library
          .lookup<NativeFunction<CoreStopServerNative>>(
              'core_stop_upload_server')
          .asFunction<CoreStopServerDart>();
      return _unwrap<bool>(_invoke(fn));
    } catch (e) {
      return BridgeResult.failure(e.toString());
    }
  }

  // ── V3 投屏 ──────────────────────────────────────────────────

  BridgeResult<Map<String, dynamic>> _callNoArgMap(String symbol) {
    try {
      final fn = _library
          .lookup<NativeFunction<CoreCastNoArgNative>>(symbol)
          .asFunction<CoreCastNoArgDart>();
      return _unwrap<Map<String, dynamic>>(_invoke(fn));
    } catch (e) {
      return BridgeResult.failure(e.toString());
    }
  }

  BridgeResult<bool> _callNoArgBool(String symbol) {
    try {
      final fn = _library
          .lookup<NativeFunction<CoreCastNoArgNative>>(symbol)
          .asFunction<CoreCastNoArgDart>();
      return _unwrap<bool>(_invoke(fn));
    } catch (e) {
      return BridgeResult.failure(e.toString());
    }
  }

  BridgeResult<bool> _callStrBool(String symbol, String arg) {
    final utf8 = arg.toNativeUtf8();
    try {
      final fn = _library
          .lookup<NativeFunction<CoreCastStrNative>>(symbol)
          .asFunction<CoreCastStrDart>();
      return _unwrap<bool>(_invoke(() => fn(utf8)));
    } catch (e) {
      return BridgeResult.failure(e.toString());
    } finally {
      calloc.free(utf8);
    }
  }

  BridgeResult<bool> _callI64Bool(String symbol, int arg) {
    try {
      final fn = _library
          .lookup<NativeFunction<CoreCastI64Native>>(symbol)
          .asFunction<CoreCastI64Dart>();
      return _unwrap<bool>(_invoke(() => fn(arg)));
    } catch (e) {
      return BridgeResult.failure(e.toString());
    }
  }

  BridgeResult<bool> castStartDiscovery() =>
      _callNoArgBool('core_cast_start_discovery');
  BridgeResult<bool> castStopDiscovery() =>
      _callNoArgBool('core_cast_stop_discovery');
  BridgeResult<List<dynamic>> castDevices() {
    try {
      final fn = _library
          .lookup<NativeFunction<CoreCastNoArgNative>>('core_cast_devices')
          .asFunction<CoreCastNoArgDart>();
      return _unwrap<List<dynamic>>(_invoke(fn));
    } catch (e) {
      return BridgeResult.failure(e.toString());
    }
  }

  BridgeResult<bool> castSelect(String deviceId) =>
      _callStrBool('core_cast_select', deviceId);
  BridgeResult<bool> castLaunch(Map<String, dynamic> request) =>
      _callStrBool('core_cast_launch', jsonEncode(request));
  BridgeResult<bool> castPlay() => _callNoArgBool('core_cast_play');
  BridgeResult<bool> castPause() => _callNoArgBool('core_cast_pause');
  BridgeResult<bool> castSeek(int positionMs) =>
      _callI64Bool('core_cast_seek', positionMs);
  BridgeResult<bool> castStop() => _callNoArgBool('core_cast_stop');
  BridgeResult<Map<String, dynamic>> castStatus() =>
      _callNoArgMap('core_cast_status');

  BridgeResult<int> castStartReceiver(String name) {
    final utf8 = name.toNativeUtf8();
    try {
      final fn = _library
          .lookup<NativeFunction<CoreCastStrNative>>('core_cast_start_receiver')
          .asFunction<CoreCastStrDart>();
      final r = _unwrap<int>(_invoke(() => fn(utf8)));
      return r;
    } catch (e) {
      return BridgeResult.failure(e.toString());
    } finally {
      calloc.free(utf8);
    }
  }

  BridgeResult<bool> castStopReceiver() =>
      _callNoArgBool('core_cast_stop_receiver');
  BridgeResult<bool> castReceiverStopMedia() =>
      _callNoArgBool('core_cast_receiver_stop_media');
  BridgeResult<Map<String, dynamic>> castReceiverInfo() =>
      _callNoArgMap('core_cast_receiver_info');
  BridgeResult<bool> castReceiverProgress({
    required int positionMs,
    required int durationMs,
    required bool playing,
  }) =>
      _callStrBool(
        'core_cast_receiver_progress',
        jsonEncode({
          'position_ms': positionMs,
          'duration_ms': durationMs,
          'playing': playing,
        }),
      );

  BridgeResult<int> castStartStream(
      {required int port, required String filePath}) {
    final utf8 =
        jsonEncode({'port': port, 'file_path': filePath}).toNativeUtf8();
    try {
      final fn = _library
          .lookup<NativeFunction<CoreCastStrNative>>('core_cast_start_stream')
          .asFunction<CoreCastStrDart>();
      return _unwrap<int>(_invoke(() => fn(utf8)));
    } catch (e) {
      return BridgeResult.failure(e.toString());
    } finally {
      calloc.free(utf8);
    }
  }

  BridgeResult<bool> castStopStream() =>
      _callNoArgBool('core_cast_stop_stream');
}

class NativeBridgeException implements Exception {
  NativeBridgeException(this.message);
  final String message;

  @override
  String toString() => message;
}
