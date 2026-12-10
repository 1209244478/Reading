#!/usr/bin/env bash
# 编译 Rust 内核为 Android 各 ABI 的 .so，并放入 Flutter 工程的 jniLibs。
# 前置：已安装 Rust Android NDK target。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUST_DIR="$ROOT/rust"
OUT_DIR="$ROOT/android/app/src/main/jniLibs"

TARGETS=(
  "aarch64-linux-android:arm64-v8a"
  "armv7-linux-androideabi:armeabi-v7a"
  "x86_64-linux-android:x86_64"
)

echo "==> 安装 Android Rust targets"
for t in "${TARGETS[@]}"; do
  rustup target add "${t%%:*}"
done

echo "==> 编译 release .so"
for t in "${TARGETS[@]}"; do
  target="${t%%:*}"
  abi="${t##*:}"
  (cd "$RUST_DIR" && cargo build --release --target "$target")
  mkdir -p "$OUT_DIR/$abi"
  cp "$RUST_DIR/target/$target/release/libreading_core.so" "$OUT_DIR/$abi/"
  echo "  [OK] $abi"
done

echo "==> 完成，.so 已放入 $OUT_DIR"
