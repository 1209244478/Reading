import 'dart:ffi';

import 'package:ffi/ffi.dart';

// ── C ABI 函数签名 ────────────────────────────────────────────
// 对应 rust/src/api.rs 中的 #[no_mangle] pub extern "C" fn
// 约定：所有函数返回 char*（JSON 信封），调用方须调用 core_free_string 释放。
//
// 注意 FFI 规则：
// - *Native typedef 只能使用 native 类型（Int64/Uint64/Pointer<Void> 等）
// - *Dart typedef 使用对应 Dart 类型（int 而非 Uint64）

typedef CoreVersionNative = Pointer<Utf8> Function();
typedef CoreVersionDart = Pointer<Utf8> Function();

typedef CoreScanNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef CoreScanDart = Pointer<Utf8> Function(Pointer<Utf8>);

typedef CoreInspectNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef CoreInspectDart = Pointer<Utf8> Function(Pointer<Utf8>);

/// 解压压缩包：两个 UTF-8 字符串参数（zip 路径 + 输出目录）。
typedef CoreExtractNative = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef CoreExtractDart = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);

/// 解析 EPUB：一个 UTF-8 字符串参数（文件路径）。
typedef CoreParseEpubNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef CoreParseEpubDart = Pointer<Utf8> Function(Pointer<Utf8>);

typedef CorePickNative = Pointer<Utf8> Function(Pointer<Utf8>, Uint64);
typedef CorePickDart = Pointer<Utf8> Function(Pointer<Utf8>, int);

typedef CoreFlipNative = Pointer<Utf8> Function(Uint64);
typedef CoreFlipDart = Pointer<Utf8> Function(int);

typedef CoreRandIntsNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef CoreRandIntsDart = Pointer<Utf8> Function(Pointer<Utf8>);

typedef CoreFreeStringNative = Void Function(Pointer<Utf8>);
typedef CoreFreeStringDart = void Function(Pointer<Utf8>);

// ── V2 局域网服务 ────────────────────────────────────────────
typedef CoreLocalIpNative = Pointer<Utf8> Function();
typedef CoreLocalIpDart = Pointer<Utf8> Function();

typedef CoreStartServerNative = Pointer<Utf8> Function(Uint16, Pointer<Utf8>);
typedef CoreStartServerDart = Pointer<Utf8> Function(int, Pointer<Utf8>);

typedef CoreStopServerNative = Pointer<Utf8> Function();
typedef CoreStopServerDart = Pointer<Utf8> Function();

// ── V3 投屏 ────────────────────────────────────────────────────
typedef CoreCastNoArgNative = Pointer<Utf8> Function();
typedef CoreCastNoArgDart = Pointer<Utf8> Function();
typedef CoreCastStrNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef CoreCastStrDart = Pointer<Utf8> Function(Pointer<Utf8>);
typedef CoreCastI64Native = Pointer<Utf8> Function(Int64);
typedef CoreCastI64Dart = Pointer<Utf8> Function(int);
