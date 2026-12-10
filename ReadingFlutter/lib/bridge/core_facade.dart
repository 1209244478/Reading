import 'dart:io';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'native_bridge.dart';

/// 顶层解压入口：供 compute 在后台 Isolate 调用，避免 zip 解压阻塞 UI。
/// 参数是 [path]/[outDir] 字符串而非 this，跨 Isolate 传输安全。
Future<List<String>> extractArchiveInIsolate(String path, String outDir) =>
    compute(_extractArchiveArgs, [path, outDir]);

List<String> _extractArchiveArgs(List<String> args) =>
    _extractArchivePure(args[0], args[1]);

/// 纯 Dart 解压实现，不依赖任何实例状态。
List<String> _extractArchivePure(String path, String outDir) {
  final imageExts = {
    '.jpg', '.jpeg', '.png', '.webp', '.gif', '.bmp', '.avif', '.heic',
  };
  final bytes = File(path).readAsBytesSync();
  final archive = ZipDecoder().decodeBytes(bytes);
  final dir = Directory(outDir);
  if (!dir.existsSync()) dir.createSync(recursive: true);

  final pages = <MapEntry<int, String>>[];
  for (var i = 0; i < archive.files.length; i++) {
    final file = archive.files[i];
    if (file.isFile) {
      final name = file.name.replaceAll(r'\', '/');
      final lower = name.toLowerCase();
      if (imageExts.any((e) => lower.endsWith(e))) {
        pages.add(MapEntry(i, name));
      }
    }
  }
  pages.sort((a, b) => _naturalComparePure(a.value, b.value));

  final result = <String>[];
  for (final page in pages) {
    final file = archive.files[page.key];
    final parts = page.value.split('/');
    final safeDirs = parts
        .sublist(0, parts.length - 1)
        .where((s) => s.isNotEmpty && s != '.')
        .map(_safeZipSegmentPure)
        .toList();
    final targetDir = safeDirs.isEmpty
        ? dir
        : Directory(
            '${dir.path}${Platform.pathSeparator}${safeDirs.join(Platform.pathSeparator)}');
    if (!targetDir.existsSync()) targetDir.createSync(recursive: true);
    final base = _safeZipSegmentPure(parts.last);
    final outPath = '${targetDir.path}${Platform.pathSeparator}$base';
    File(outPath).writeAsBytesSync(file.content as List<int>);
    result.add(outPath);
  }
  return result;
}

String _safeZipSegmentPure(String s) =>
    s.replaceAll(RegExp(r'[^\p{L}\p{N}._-]', unicode: true), '_');

int _naturalComparePure(String a, String b) {
  var i = 0;
  var j = 0;
  bool isDigit(int c) => c >= 48 && c <= 57;
  while (i < a.length && j < b.length) {
    final ac = a.codeUnitAt(i);
    final bc = b.codeUnitAt(j);
    final aDigit = isDigit(ac);
    final bDigit = isDigit(bc);
    if (aDigit && bDigit) {
      var ai = i;
      var bj = j;
      while (ai < a.length && isDigit(a.codeUnitAt(ai))) ai++;
      while (bj < b.length && isDigit(b.codeUnitAt(bj))) bj++;
      final an = int.tryParse(a.substring(i, ai)) ?? 0;
      final bn = int.tryParse(b.substring(j, bj)) ?? 0;
      if (an != bn) return an.compareTo(bn);
      i = ai;
      j = bj;
      continue;
    }
    if (ac != bc) return ac.compareTo(bc);
    i++;
    j++;
  }
  return i == a.length && j == b.length ? 0 : (i == a.length ? -1 : 1);
}

/// 内核统一门面：优先调用 Rust；原生库不可用时自动降级到 Dart 实现。
/// 这样 App 在「尚未编译 Rust」的开发阶段也能跑通 UI 与交互。
class CoreFacade {
  CoreFacade({NativeBridge? bridge, bool preferNative = true})
      : _bridge = bridge ?? NativeBridge.instance,
        _preferNative = preferNative;

  final NativeBridge _bridge;
  final bool _preferNative;
  final Random _random = Random();

  bool _nativeReady = false;
  bool get nativeReady => _nativeReady;

  /// 启动时握手，探测原生库是否可用。
  void probe() {
    if (!_preferNative) return;
    try {
      _nativeReady = _bridge.version().ok;
    } on NativeBridgeException {
      _nativeReady = false;
    }
  }

  /// 扫描目录：Rust 不可用时使用 dart:io 降级。
  Future<List<Map<String, dynamic>>> scanDirectory(String path) async {
    if (_nativeReady) {
      final r = _bridge.scanDirectory(path);
      if (r.ok) {
        final data = r.requireData;
        final entries = data['entries'] as List<dynamic>? ?? [];
        return entries.cast<Map<String, dynamic>>();
      }
    }
    return _scanDirectoryFallback(path);
  }

  Future<List<Map<String, dynamic>>> _scanDirectoryFallback(String path) async {
    final dir = Directory(path);
    if (!await dir.exists()) return [];
    const imageExts = {'.jpg', '.jpeg', '.png', '.webp', '.gif', '.bmp', '.heic', '.avif'};
    const videoExts = {'.mp4', '.mkv', '.avi', '.mov', '.webm', '.flv', '.ts', '.m4v'};
    const supported = {
      ...imageExts,
      ...videoExts,
      '.zip', '.cbz', '.rar', '.cbr', '.7z', '.cb7', '.pdf', '.epub', '.mobi',
    };

    // 第一步只做遍历与后缀过滤（纯内存，无 IO 等待）；
    // 第二步再对筛出的文件批量 stat。旧实现每个文件都 await stat，
    // 在成千上万张图片的目录里是串行磁盘 IO，非常慢。
    final candidates = <(File, String, String)>[];
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (name.startsWith('.')) continue;
      final ext = _extensionOf(name);
      if (!supported.contains(ext)) continue;
      candidates.add((entity, name, ext));
    }

    final result = <Map<String, dynamic>>[];
    // 分批并行 stat：既吃到并发收益，又不至于一次打开过多文件句柄。
    const batchSize = 64;
    for (var start = 0; start < candidates.length; start += batchSize) {
      final end = (start + batchSize).clamp(0, candidates.length);
      final batch = candidates.sublist(start, end);
      final rows = await Future.wait(batch.map((entry) async {
        final (file, name, ext) = entry;
        try {
          final stat = await file.stat();
          return <String, dynamic>{
            'name': name,
            'path': file.path,
            'kind': imageExts.contains(ext)
                ? 'image'
                : videoExts.contains(ext)
                    ? 'video'
                    : _kindOfArchive(ext),
            'size': stat.size,
            'modified': stat.modified.millisecondsSinceEpoch,
          };
        } on FileSystemException {
          // 单个文件 stat 失败（如刚被删除）不影响整批扫描。
          return null;
        }
      }));
      for (final row in rows) {
        if (row != null) result.add(row);
      }
    }
    result.sort((a, b) => naturalCompare(a['name'] as String, b['name'] as String));
    return result;
  }

  /// 把 zip/cbz 内图片解压到 [outDir]，返回自然排序后的绝对路径。
  /// 优先用 Rust；原生库不可用或失败时用 Dart archive 包降级。
  Future<List<String>> extractArchive(String path, String outDir) async {
    if (_nativeReady) {
      try {
        final r = _bridge.extractArchive(path, outDir);
        if (r.ok && r.requireData.isNotEmpty) return r.requireData;
      } on NativeBridgeException {
        // 降级到 Dart。
      }
    }
    // Dart 降级：解压是 CPU + IO 密集操作，放到后台 Isolate，UI 不掉帧。
    return extractArchiveInIsolate(path, outDir);
  }

  /// 解析 EPUB：优先用 Rust（zip 解压 + OPF/spine + HTML 清洗全在原生）。
  /// 返回 null 表示原生不可用或解析失败，由调用方走 Dart compute 降级。
  List<Map<String, dynamic>>? parseEpub(String path) {
    if (!_nativeReady) return null;
    try {
      final r = _bridge.parseEpub(path);
      return r.ok ? r.requireData : null;
    } on NativeBridgeException {
      return null;
    }
  }

  String _extensionOf(String name) {
    final i = name.lastIndexOf('.');
    return i < 0 ? '' : name.substring(i).toLowerCase();
  }

  String _kindOfArchive(String ext) {
    if ({'.zip', '.cbz', '.rar', '.cbr', '.7z', '.cb7'}.contains(ext)) return 'archive';
    if (ext == '.pdf') return 'pdf';
    return 'epub';
  }

  /// 与 Rust scanner::natural_cmp 对齐的自然排序（第2话 < 第10话）。
  /// 公开以便单元测试直接验证。
  int naturalCompare(String a, String b) {
    var i = 0;
    var j = 0;
    while (i < a.length && j < b.length) {
      final ac = a.codeUnitAt(i);
      final bc = b.codeUnitAt(j);
      final aDigit = _isDigit(ac);
      final bDigit = _isDigit(bc);
      if (aDigit && bDigit) {
        var ai = i;
        var bj = j;
        while (ai < a.length && _isDigit(a.codeUnitAt(ai))) ai++;
        while (bj < b.length && _isDigit(b.codeUnitAt(bj))) bj++;
        final an = int.tryParse(a.substring(i, ai)) ?? 0;
        final bn = int.tryParse(b.substring(j, bj)) ?? 0;
        if (an != bn) return an.compareTo(bn);
        i = ai;
        j = bj;
        continue;
      }
      if (ac != bc) return ac.compareTo(bc);
      i++;
      j++;
    }
    return i == a.length && j == b.length ? 0 : (i == a.length ? -1 : 1);
  }

  bool _isDigit(int code) => code >= 48 && code <= 57;

  /// 权重抽取：优先 Rust，降级 Dart。
  Map<String, dynamic> weightedPick(List<Map<String, dynamic>> options, {int seed = 0}) {
    if (_nativeReady) {
      final r = _bridge.weightedPick(options, seed: seed);
      if (r.ok) return r.requireData;
    }
    final active = options.where((o) => (o['weight'] as num? ?? 0) > 0).toList();
    if (active.isEmpty) {
      return {'index': null, 'label': '', 'probability': 0.0};
    }
    final rng = seed == 0 ? _random : Random(seed);
    final total = active.fold<int>(0, (sum, o) => sum + (o['weight'] as num).toInt());
    var ticket = rng.nextInt(total);
    for (final o in options) {
      final w = (o['weight'] as num? ?? 0).toInt();
      if (w <= 0) continue;
      if (ticket < w) {
        return {
          'index': options.indexOf(o),
          'label': o['label'],
          'probability': w / total,
        };
      }
      ticket -= w;
    }
    return {'index': null, 'label': '', 'probability': 0.0};
  }

  bool flipCoin({int seed = 0}) {
    if (_nativeReady) {
      final r = _bridge.flipCoin(seed: seed);
      if (r.ok) return r.requireData;
    }
    return (seed == 0 ? _random : Random(seed)).nextBool();
  }

  List<int> randomInts({
    required int min,
    required int max,
    required int count,
    int seed = 0,
  }) {
    if (_nativeReady) {
      final r = _bridge.randomInts(min: min, max: max, count: count, seed: seed);
      if (r.ok) return r.requireData;
    }
    final rng = seed == 0 ? _random : Random(seed);
    return List.generate(count, (_) => min + rng.nextInt(max - min + 1));
  }

  // ── V2 局域网服务 ──────────────────────────────────────────

  /// 局域网 IP：优先 Rust，降级用 dart:io NetworkInterface。
  Future<String?> localIp() async {
    if (_nativeReady) {
      final r = _bridge.localIp();
      if (r.ok) return r.requireData;
    }
    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      type: InternetAddressType.IPv4,
    );
    for (final nic in interfaces) {
      for (final addr in nic.addresses) {
        if (!addr.isLoopback) return addr.address;
      }
    }
    return null;
  }

  /// 启动上传服务：Rust 不可用时返回 null（UI 显示降级提示）。
  Future<Map<String, dynamic>?> startUploadServer({
    int port = 0,
    required String saveDir,
  }) async {
    if (!_nativeReady) return null;
    final r = _bridge.startUploadServer(port: port, saveDir: saveDir);
    return r.ok ? r.requireData : null;
  }

  Future<bool> stopUploadServer() async {
    if (!_nativeReady) return false;
    final r = _bridge.stopUploadServer();
    return r.ok;
  }

  // ── V3 投屏 ──────────────────────────────────────────────────
  // 投屏强依赖原生网络协议栈，无 Rust 时不可用（不像随机数可降级）。

  bool get castAvailable => _nativeReady;

  bool castStartDiscovery() => _nativeReady && _bridge.castStartDiscovery().ok;
  bool castStopDiscovery() => _nativeReady && _bridge.castStopDiscovery().ok;

  List<Map<String, dynamic>> castDevices() {
    if (!_nativeReady) return [];
    final r = _bridge.castDevices();
    return r.ok ? r.requireData.cast<Map<String, dynamic>>() : [];
  }

  bool castSelect(String deviceId) => _nativeReady && _bridge.castSelect(deviceId).ok;
  bool castLaunch(Map<String, dynamic> request) =>
      _nativeReady && _bridge.castLaunch(request).ok;
  bool castPlay() => _nativeReady && _bridge.castPlay().ok;
  bool castPause() => _nativeReady && _bridge.castPause().ok;
  bool castSeek(int positionMs) => _nativeReady && _bridge.castSeek(positionMs).ok;
  bool castStop() => _nativeReady && _bridge.castStop().ok;

  Map<String, dynamic>? castStatus() {
    if (!_nativeReady) return null;
    final r = _bridge.castStatus();
    return r.ok ? r.requireData : null;
  }

  int? castStartReceiver(String name) {
    if (!_nativeReady) return null;
    final r = _bridge.castStartReceiver(name);
    return r.ok ? r.requireData : null;
  }

  bool castStopReceiver() => _nativeReady && _bridge.castStopReceiver().ok;

  /// 接收端本地停止当前媒体（不关闭接收服务，仍可被发现）。
  bool castReceiverStopMedia() => _nativeReady && _bridge.castReceiverStopMedia().ok;

  Map<String, dynamic>? castReceiverInfo() {
    if (!_nativeReady) return null;
    final r = _bridge.castReceiverInfo();
    return r.ok ? r.requireData : null;
  }

  bool castReceiverProgress({
    required int positionMs,
    required int durationMs,
    required bool playing,
  }) =>
      _nativeReady &&
      _bridge.castReceiverProgress(
        positionMs: positionMs,
        durationMs: durationMs,
        playing: playing,
      ).ok;

  int? castStartStream({required int port, required String filePath}) {
    if (!_nativeReady) return null;
    final r = _bridge.castStartStream(port: port, filePath: filePath);
    return r.ok ? r.requireData : null;
  }

  bool castStopStream() => _nativeReady && _bridge.castStopStream().ok;
}

/// 全局 Provider。启动时 probe 一次。
final coreProvider = Provider<CoreFacade>((ref) {
  final facade = CoreFacade();
  facade.probe();
  return facade;
});
