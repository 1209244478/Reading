#!/usr/bin/env bash
# 编译 Rust 内核为 iOS staticlib，并通过 CocoaPods 链接。
# 前置：已安装 Rust iOS target。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUST_DIR="$ROOT/rust"

echo "==> 安装 iOS Rust targets"
rustup target add aarch64-apple-ios
rustup target add x86_64-apple-ios

echo "==> 编译真机 staticlib"
(cd "$RUST_DIR" && cargo build --release --target aarch64-apple-ios)

echo "==> 产物位置"
echo "$RUST_DIR/target/aarch64-apple-ios/release/libreading_core.a"
echo
echo "后续步骤：在 ios/Runner.xcworkspace 的 Build Settings -> Other Linker Flags 加入"
echo "  -lreading_core"
echo "并把上述 .a 拖入 Runner target 的 Frameworks, Libraries, and Embedded Content。"
