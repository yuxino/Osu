#!/bin/sh
# Even optimized Hermes bytecode records the absolute build path with debug info.
# Use the project's React Native compiler, changing only the unsigned IPA build.
set -eu
exec "$(dirname "$0")/../node_modules/hermes-compiler/hermesc/osx-bin/hermesc" -g0 "$@"
