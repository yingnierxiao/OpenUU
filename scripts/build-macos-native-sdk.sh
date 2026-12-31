#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NATIVE_ARCH="${MACOS_ARCH:-$(uname -m)}"
case "$NATIVE_ARCH" in
  arm64) NATIVE_TARGET=aarch64-apple-darwin ;;
  x86_64) NATIVE_TARGET=x86_64-apple-darwin ;;
  *) echo "Native SDK requires arm64 or x86_64" >&2; exit 1 ;;
esac
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
# Xcode 27 / macOS 27 对旧部署目标剥离后的过程宏报 LINKEDIT 未对齐；保留符号以生成可加载的构建依赖。
export CARGO_PROFILE_RELEASE_STRIP=none
export CFLAGS="${CFLAGS:-} -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
cargo build --locked --manifest-path "$ROOT_DIR/Cargo.toml" -p openuu-core --release --target "$NATIVE_TARGET"
mkdir -p "$ROOT_DIR/target/release"
cp "$ROOT_DIR/target/$NATIVE_TARGET/release/libopenuu_core.a" "$ROOT_DIR/target/release/libopenuu_core.a"
SWIFT_ARGS=(--disable-sandbox --cache-path /tmp/openuu-spm-cache --scratch-path "$ROOT_DIR/apps/macos/.build" --package-path "$ROOT_DIR/apps/macos" -c release --arch "$NATIVE_ARCH")
swift build "${SWIFT_ARGS[@]}" --product HiLinkaRemoteNative
NATIVE_BIN_DIR="$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)"
NATIVE_OUTPUT="$ROOT_DIR/build/HiLinkaNative-$NATIVE_ARCH"
mkdir -p "$NATIVE_OUTPUT"
cp "$NATIVE_BIN_DIR/libHiLinkaRemoteNative.dylib" "$NATIVE_OUTPUT/"
echo "$NATIVE_OUTPUT"
