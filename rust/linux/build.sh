#!/bin/bash
# Makes both programs for Linux, each one file that runs on most 64-bit distros. Needs Docker, Rust and Node on a PC with Linux.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(uname -sm)" = "Linux x86_64" ] || { echo "Run this on a 64-bit PC with Linux." >&2; exit 1; }
cargo_home=${CARGO_HOME:-$HOME/.cargo} rustup_home=${RUSTUP_HOME:-$HOME/.rustup}
node_dir=$(dirname "$(dirname "$(node -p process.execPath)")")
docker build -q -t comics-linux - < linux/Dockerfile >/dev/null
mkdir -p target/linux/home # the packing tools are kept here between builds
docker run --rm --init --user "$(id -u):$(id -g)" -v "$PWD:/src" -w /src/comic -v "$node_dir:/opt/node:ro" -v "$cargo_home:/opt/cargo" -v "$rustup_home:/opt/rustup:ro" \
  -e HOME=/src/target/linux/home -e CARGO_HOME=/opt/cargo -e RUSTUP_HOME=/opt/rustup -e CARGO_TARGET_DIR=/src/target/linux \
  -e PATH=/opt/cargo/bin:/opt/node/bin:/usr/local/bin:/usr/bin:/bin -e APPIMAGE_EXTRACT_AND_RUN=1 -e NO_STRIP=1 \
  comics-linux nice npx -y "${TAURI_CLI:-@tauri-apps/cli@2.13.0}" build --bundles appimage
# Comics Server needs no window, so it is one plain program.
docker run --rm --init --user "$(id -u):$(id -g)" -v "$PWD:/src" -w /src -v "$cargo_home:/opt/cargo" -v "$rustup_home:/opt/rustup:ro" \
  -e HOME=/src/target/linux/home -e CARGO_HOME=/opt/cargo -e RUSTUP_HOME=/opt/rustup -e CARGO_TARGET_DIR=/src/target/linux -e PATH=/opt/cargo/bin:/usr/bin:/bin \
  comics-linux nice cargo build --release -p comics-server
ls -lh target/linux/release/bundle/appimage/*.AppImage target/linux/release/comics-server
