#!/bin/bash
# Builds a release of Shizumi, signs it, packs the DMG, updates the Sparkle appcast and, with --publish,
# sends everything to dl.shizumi.app (a bucket). Runs on the Mac; the steps are in docs/development/releasing.md.
# Usage: scripts/release/release.sh <version, e.g. 0.1.0> [--publish]
set -euo pipefail
VERSION="${1:-}"; PUBLISH="${2:-}"
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Usage: scripts/release/release.sh 0.1.0 [--publish]"; exit 64; }
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
SIGN_IDENTITY="${SIGN_IDENTITY:-Shizumi Release}"
BUCKET="${BUCKET:-shizumi-downloads}"
FEED="https://dl.shizumi.app/appcast.xml"
APP="$ROOT/build/Shizumi.app"
OUT="$ROOT/build/updates"          # every published DMG stays here: generate_appcast makes deltas from them
NOTES="$ROOT/scripts/release/notes/$VERSION.html"
DMG="$OUT/Shizumi-$VERSION.dmg"
SPARKLE_BIN="$ROOT/.build/artifacts/sparkle/Sparkle/bin"

[[ -f $NOTES ]] || { echo "scripts/release/notes/$VERSION.html, with the notes of this version, is missing."; exit 1; }
[[ -z $(git status --porcelain -- Sources Package.swift Package.resolved scripts Resources) ]] \
  || { echo "The app has uncommitted changes; a published version has to be a commit."; exit 1; }
security find-identity -p codesigning | grep -q "\"$SIGN_IDENTITY\"" \
  || { echo "Identity \"$SIGN_IDENTITY\" not found. Run scripts/release/signing-identity.sh once."; exit 1; }

echo "== Building (release)"
./scripts/bundle/bundle.sh release >/dev/null
[[ -x $SPARKLE_BIN/generate_appcast ]] || { echo "Sparkle tools not found in $SPARKLE_BIN"; exit 1; }
# The EdDSA key lives in the login keychain; generate_keys creates it the first time. Keep a backup (docs/development/releasing.md).
PUBLIC_KEY="$("$SPARKLE_BIN/generate_keys" -p 2>/dev/null || true)"
if [[ -z $PUBLIC_KEY ]]; then "$SPARKLE_BIN/generate_keys" >/dev/null; PUBLIC_KEY="$("$SPARKLE_BIN/generate_keys" -p)"; fi

echo "== Version $VERSION ($(git rev-list --count HEAD))"
PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD)" "$PLIST"
/usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $PUBLIC_KEY" "$PLIST"

echo "== Signing with \"$SIGN_IDENTITY\""
# Inside out, never --deep: Sparkle's helpers keep their own entitlements (sparkle-project.org/documentation/sandboxing).
SP="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
TS="--timestamp=none"; [[ $SIGN_IDENTITY == Developer\ ID* ]] && TS="--timestamp"
codesign -f -s "$SIGN_IDENTITY" -o runtime $TS "$SP/XPCServices/Installer.xpc"
codesign -f -s "$SIGN_IDENTITY" -o runtime $TS --preserve-metadata=entitlements "$SP/XPCServices/Downloader.xpc"
codesign -f -s "$SIGN_IDENTITY" -o runtime $TS "$SP/Autoupdate"
codesign -f -s "$SIGN_IDENTITY" -o runtime $TS "$SP/Updater.app"
codesign -f -s "$SIGN_IDENTITY" -o runtime $TS "$APP/Contents/Frameworks/Sparkle.framework"
codesign -f -s "$SIGN_IDENTITY" -o runtime $TS --entitlements scripts/bundle/Shizumi.entitlements "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "== DMG"
mkdir -p "$OUT"
STAGE="$(mktemp -d)"; trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Shizumi.app"
ln -s /Applications "$STAGE/Aplicativos"
rm -f "$DMG"
hdiutil create -volname "Shizumi" -srcfolder "$STAGE" -fs HFS+ -format ULFO -ov "$DMG" >/dev/null
codesign -f -s "$SIGN_IDENTITY" $TS "$DMG"

if [[ -n ${NOTARY_PROFILE:-} ]]; then
  echo "== Notarising (profile $NOTARY_PROFILE)"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
fi

echo "== Appcast"
cp "$NOTES" "$OUT/Shizumi-$VERSION.html"
# Keep the entries already published: start from the live appcast.
curl -fsSL "$FEED" -o "$OUT/appcast.xml" 2>/dev/null || true
"$SPARKLE_BIN/generate_appcast" --download-url-prefix "https://dl.shizumi.app/" --embed-release-notes \
  --link "https://shizumi.app" --maximum-deltas 3 -o "$OUT/appcast.xml" "$OUT"

ls -lh "$DMG"
if [[ $PUBLISH != --publish ]]; then
  echo "Done, not published. Test $DMG and run again with --publish."; exit 0
fi

echo "== Publishing to dl.shizumi.app (R2: $BUCKET)"
put() { npx --yes wrangler@4 r2 object put "$BUCKET/$1" --remote --file "$2" --content-type "$3" ${4:+--cache-control "$4"}; }
put "Shizumi-$VERSION.dmg" "$DMG" application/x-apple-diskimage "public, max-age=31536000, immutable"
for delta in "$OUT"/*.delta; do [[ -e $delta ]] && put "$(basename "$delta")" "$delta" application/octet-stream "public, max-age=31536000, immutable"; done
# The site's "Baixar" button points here: always the newest version.
put "Shizumi.dmg" "$DMG" application/x-apple-diskimage "public, max-age=300"
put "appcast.xml" "$OUT/appcast.xml" application/xml "public, max-age=300"
echo "Published: https://dl.shizumi.app/Shizumi-$VERSION.dmg"
