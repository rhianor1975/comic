#!/bin/bash
# Build Comic.app and Comics Server.app from the SwiftPM release binaries.
# Usage: scripts/make-app.sh [output-dir]
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
OUT="${1:-$ROOT/dist}"
APP="$OUT/Comic.app"

echo "== building release binaries =="
"$ROOT/build.sh" -c release
BIN="$ROOT/.build/release/comicreader"

echo "== assembling $APP =="
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Comic"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Comic</string>
    <key>CFBundleDisplayName</key><string>Comic</string>
    <key>CFBundleIdentifier</key><string>com.local.comicreader</string>
    <key>CFBundleVersion</key><string>1.0.0</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleIconFile</key><string>icon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleExecutable</key><string>Comic</string>
    <key>LSMinimumSystemVersion</key><string>12.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.entertainment</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Comic Book Archive</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Default</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>cbz</string><string>cbr</string><string>cb7</string>
                <string>zip</string><string>rar</string><string>7z</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>PDF Document</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>CFBundleTypeExtensions</key>
            <array><string>pdf</string></array>
        </dict>
    </array>
</dict>
</plist>
PLIST

# The server: lives in the menu bar and shows the library in a web browser.
SERVER="$OUT/Comics Server.app"
echo "== assembling $SERVER =="
rm -rf "$SERVER"
mkdir -p "$SERVER/Contents/MacOS"
cp "$ROOT/.build/release/comicserver" "$SERVER/Contents/MacOS/Comics Server"
cat > "$SERVER/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Comics Server</string>
    <key>CFBundleDisplayName</key><string>Comics Server</string>
    <key>CFBundleIdentifier</key><string>com.local.comicserver</string>
    <key>CFBundleVersion</key><string>1.0.0</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleIconFile</key><string>icon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleExecutable</key><string>Comics Server</string>
    <key>LSMinimumSystemVersion</key><string>12.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

mkdir -p "$SERVER/Contents/Resources"
cp "$ROOT/rust/comic/icons/icon.icns" "$APP/Contents/Resources/"
cp "$ROOT/rust/tray/icons/icon.icns" "$SERVER/Contents/Resources/"

# Ad-hoc sign so Gatekeeper lets the bundles run locally.
for a in "$APP" "$SERVER"; do
  # Our own unpacker for .cbr and .cb7: the one in macOS 12 fails on many comics.
  mkdir -p "$a/Contents/Helpers" "$a/Contents/Resources/Licences"
  cp "$ROOT"/Vendor/unpacker/{bsdtar,unar,*.dylib} "$a/Contents/Helpers/"
  cp "$ROOT"/Vendor/unpacker/LICENSE-* "$a/Contents/Resources/Licences/"
  codesign --force --deep --sign - "$a" 2>/dev/null || echo "warning: codesign failed for $a"
done
echo "== done: $APP and $SERVER =="
