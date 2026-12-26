#!/bin/sh
set -eu
cd "$(dirname "$0")"
export CARGO_TARGET_DIR="$PWD/target"
cargo build --offline --locked
xcrun swiftc -I include -module-cache-path "$CARGO_TARGET_DIR/swift-cache" \
  ../ios/MimiCaptionCore.swift tests/main.swift "$CARGO_TARGET_DIR/debug/libosu_caption_core.a" \
  -o "$CARGO_TARGET_DIR/test-bridge"
"$CARGO_TARGET_DIR/test-bridge"
