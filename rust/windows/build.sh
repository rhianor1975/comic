#!/bin/bash
# Makes the Windows programs on a PC with Linux: Rust with its Windows part, and MinGW in a container.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(uname -sm)" = "Linux x86_64" ] || { echo "Run this on a 64-bit PC with Linux." >&2; exit 1; }
cargo_home=${CARGO_HOME:-$HOME/.cargo} rustup_home=${RUSTUP_HOME:-$HOME/.rustup} target=x86_64-pc-windows-gnu
docker build -q -t comics-windows - < windows/Dockerfile >/dev/null
mkdir -p target/windows
docker run --rm --init --user "$(id -u):$(id -g)" -v "$PWD:/src" -w /src -v "$cargo_home:/opt/cargo" -v "$rustup_home:/opt/rustup:ro" \
  -e HOME=/tmp -e CARGO_HOME=/opt/cargo -e RUSTUP_HOME=/opt/rustup -e CARGO_TARGET_DIR=/src/target/windows -e PATH=/opt/cargo/bin:/usr/bin:/bin \
  -e RUSTFLAGS="-C target-feature=+crt-static -C link-arg=-static" \
  comics-windows nice cargo build --release --target "$target" "$@"
ls -lh target/windows/$target/release/*.exe
# Both apps, each in its installer. Their own flags: a window needs the ordinary libraries.
tauri=${TAURI_CLI:-@tauri-apps/cli@2.13.0} node_dir=$(dirname "$(dirname "$(node -p process.execPath)")")
mkdir -p target/windows-app/home
for app in comic tray; do
  docker run --rm --init --user "$(id -u):$(id -g)" -v "$PWD:/src" -w /src/$app -v "$node_dir:/opt/node:ro" -v "$cargo_home:/opt/cargo" -v "$rustup_home:/opt/rustup:ro" \
    -e HOME=/src/target/windows-app/home -e CARGO_HOME=/opt/cargo -e RUSTUP_HOME=/opt/rustup -e CARGO_TARGET_DIR=/src/target/windows-app -e PATH=/opt/cargo/bin:/opt/node/bin:/usr/bin:/bin \
    comics-windows nice npx -y "$tauri" build --target "$target" --bundles nsis
done
ls -lh target/windows-app/$target/release/bundle/nsis/*.exe
