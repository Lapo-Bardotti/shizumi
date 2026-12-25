#!/bin/sh
# Assembles build/Shizumi.app from the SwiftPM binary and signs it ad hoc with the sandbox.
# scripts/release/release.sh signs it again with a stable identity and packs it for download.
# Usage: scripts/bundle/bundle.sh [debug|release]
set -eu
CONFIG="${1:-debug}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="$ROOT/build/Shizumi.app"

cd "$ROOT"
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Shizumi"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Sparkle (updates): SwiftPM leaves the framework next to the binary; the app finds it through its rpath.
mkdir -p "$APP/Contents/Frameworks"
ditto "$(dirname "$BIN")/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp "$ROOT/Resources/Icon/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$BIN" "$APP/Contents/MacOS/Shizumi"
cp "$ROOT/scripts/bundle/Info.plist" "$APP/Contents/Info.plist"
# Sounds sit flat in Resources: the notification center finds a named sound only there.
if [ -d "$ROOT/Resources/Sounds" ]; then cp "$ROOT"/Resources/Sounds/*.caf "$APP/Contents/Resources/" 2>/dev/null || true; fi
if [ -d "$ROOT/Resources/Scenes" ]; then cp "$ROOT"/Resources/Scenes/*.mp4 "$APP/Contents/Resources/" 2>/dev/null || true; fi
# The brand face (Zen Maru Gothic, subset) and the Shizumi stone of the sidebar.
if [ -d "$ROOT/Resources/Fonts" ]; then cp "$ROOT"/Resources/Fonts/*.ttf "$APP/Contents/Resources/" 2>/dev/null || true; fi
if [ -d "$ROOT/Resources/Brand" ]; then cp "$ROOT"/Resources/Brand/*.png "$APP/Contents/Resources/" 2>/dev/null || true; fi
# The languages the app speaks: macOS lists them in System Settings > Language & Region > Applications.
if [ -d "$ROOT/Resources/Localization" ]; then cp -R "$ROOT"/Resources/Localization/*.lproj "$APP/Contents/Resources/"; fi
codesign --force --sign - --entitlements "$ROOT/scripts/bundle/Shizumi.entitlements" "$APP"
echo "$APP"
