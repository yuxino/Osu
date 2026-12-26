#!/bin/sh
# Compile outside Xcode so that Cargo never needs network access during signing.
set -eu
cd "$(dirname "$0")/.."
mode=${1:-all}
case "$mode" in
  all|device|simulator) ;;
  *) echo 'Usage: scripts/build-caption-core.sh [all|device|simulator]' >&2; exit 2 ;;
esac
if ! command -v cargo >/dev/null; then
  echo "Install Rust with rustup first. See CONTRIBUTING.md." >&2
  exit 1
fi
export IPHONEOS_DEPLOYMENT_TARGET=18.0
out="$PWD/.build/caption-core"
lib=libosu_caption_core.a
# Rust panic locations can contain the path to this checkout or the Cargo cache.
# Unit separators preserve whitespace in both paths.
sep=$(printf '\037')
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$PWD=.${sep}--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=cargo"
compile() {
  cargo build --manifest-path native/rust/Cargo.toml --locked --release --target "$1" --target-dir "$out/target"
}
if [ "$mode" != simulator ]; then
  compile aarch64-apple-ios
  mkdir -p "$out/iphoneos"
  cp "$out/target/aarch64-apple-ios/release/$lib" "$out/iphoneos/$lib"
fi
if [ "$mode" != device ]; then
  compile aarch64-apple-ios-sim
  compile x86_64-apple-ios
  mkdir -p "$out/iphonesimulator"
  xcrun lipo -create "$out/target/aarch64-apple-ios-sim/release/$lib" "$out/target/x86_64-apple-ios/release/$lib" -output "$out/iphonesimulator/$lib"
fi
