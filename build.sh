#!/bin/bash
# Build helper: keeps SwiftPM/Clang caches inside the project (works even under a strict file sandbox).
set -euo pipefail
cd "$(dirname "$0")"
export CLANG_MODULE_CACHE_PATH="$PWD/.cache/clang"
mkdir -p .cache/clang .cache/swiftpm .cache/config .build
exec swift build --package-path "$PWD" \
  --cache-path "$PWD/.cache/swiftpm" \
  --config-path "$PWD/.cache/config" \
  --scratch-path "$PWD/.build" "$@"
