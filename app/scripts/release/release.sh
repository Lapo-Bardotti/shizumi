#!/bin/bash
# Builds a release of Shizumi, signs it, packs the DMG, signs the update files for Sparkle and, with --draft or
# --publish, creates the GitHub release that the update service (updates/) turns into the feed at dl.shizumi.app.
# Runs on a Mac or in the Release workflow; the steps are in docs/development/releasing.md.
# Usage: scripts/release/release.sh <version, e.g. 0.1.0> [--draft | --publish]
# The keys come from the login keychain, or from SIGN_KEYCHAIN and SPARKLE_KEY_FILE when the workflow sets them.
set -euo pipefail
VERSION="${1:-}"; PUBLISH="${2:-}"
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Usage: scripts/release/release.sh 0.1.0 [--draft | --publish]"; exit 64; }
[[ -z $PUBLISH || $PUBLISH == --draft || $PUBLISH == --publish ]] || { echo "Unknown option $PUBLISH"; exit 64; }
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
SIGN_IDENTITY="${SIGN_IDENTITY:-Shizumi Release}"
REPO="${REPO:-Lapo-Bardotti/shizumi}"
APP="$ROOT/build/Shizumi.app"
OUT="$ROOT/build/updates"          # every published DMG stays here: generate_appcast makes deltas from them
NOTES="$ROOT/scripts/release/notes/$VERSION.html"
DMG="$OUT/Shizumi-$VERSION.dmg"
SPARKLE_BIN="$ROOT/.build/artifacts/sparkle/Sparkle/bin"

[[ -f $NOTES ]] || { echo "scripts/release/notes/$VERSION.html, with the notes of this version, is missing."; exit 1; }
[[ -z $(git status --porcelain -- Sources Package.swift Package.resolved scripts Resources) ]] \
  || { echo "The app has uncommitted changes; a published version has to be a commit."; exit 1; }
security find-identity -p codesigning ${SIGN_KEYCHAIN:+"$SIGN_KEYCHAIN"} | grep -q "\"$SIGN_IDENTITY\"" \
  || { echo "Identity \"$SIGN_IDENTITY\" not found. Run scripts/release/keys.sh create once."; exit 1; }
if [[ -n $PUBLISH ]]; then
  command -v gh >/dev/null || { echo "gh is missing (brew install gh; gh auth login)."; exit 1; }
  if gh release view "v$VERSION" --repo "$REPO" >/dev/null 2>&1; then echo "v$VERSION already exists in $REPO."; exit 1; fi
  git fetch -q origin
  [[ -n $(git branch -r --contains HEAD) ]] || { echo "Push the commit of this version (git push) before publishing."; exit 1; }
fi

echo "== Building (release)"
./scripts/bundle/bundle.sh release >/dev/null
[[ -x $SPARKLE_BIN/generate_appcast ]] || { echo "Sparkle tools not found in $SPARKLE_BIN"; exit 1; }
KEY_ARGS=()
if [[ -n ${SPARKLE_KEY_FILE:-} ]]; then
  KEY_ARGS=(--ed-key-file "$SPARKLE_KEY_FILE")
  PUBLIC_KEY="$(swift scripts/release/public-key.swift "$SPARKLE_KEY_FILE")"
else
  PUBLIC_KEY="$("$SPARKLE_BIN/generate_keys" -p 2>/dev/null || true)"
fi
[[ -n $PUBLIC_KEY ]] || { echo "Sparkle key not found. Run scripts/release/keys.sh create once."; exit 1; }

echo "== Version $VERSION ($(git rev-list --count HEAD))"
PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD)" "$PLIST"
/usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $PUBLIC_KEY" "$PLIST"

echo "== Signing with \"$SIGN_IDENTITY\""
sign() { codesign -f -s "$SIGN_IDENTITY" ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"} "$@"; }
# Inside out, never --deep: Sparkle's helpers keep their own entitlements (sparkle-project.org/documentation/sandboxing).
SP="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
TS="--timestamp"; ENTITLEMENTS="$ROOT/scripts/bundle/Shizumi.entitlements"
if [[ $SIGN_IDENTITY != Developer\ ID* ]]; then
  TS="--timestamp=none"
  # A self-signed certificate has no Team ID, and without one the hardened runtime refuses to load Sparkle.
  ENTITLEMENTS="$ROOT/build/release.entitlements"
  cp scripts/bundle/Shizumi.entitlements "$ENTITLEMENTS"
  /usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" "$ENTITLEMENTS"
fi
sign -o runtime $TS "$SP/XPCServices/Installer.xpc"
sign -o runtime $TS --preserve-metadata=entitlements "$SP/XPCServices/Downloader.xpc"
sign -o runtime $TS "$SP/Autoupdate"
sign -o runtime $TS "$SP/Updater.app"
sign -o runtime $TS "$APP/Contents/Frameworks/Sparkle.framework"
sign -o runtime $TS --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "== Opening the signed app"
# A valid signature does not prove that the app starts. The "launchcheck" profile keeps real data out of it.
"$APP/Contents/MacOS/Shizumi" -profile launchcheck & APP_PID=$!
sleep 8
kill -0 "$APP_PID" 2>/dev/null || { echo "The signed app quit at launch."; exit 1; }
kill "$APP_PID"; wait "$APP_PID" 2>/dev/null || true

echo "== DMG"
mkdir -p "$OUT"
STAGE="$(mktemp -d)"; trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Shizumi.app"
ln -s /Applications "$STAGE/Aplicativos"
cp scripts/release/dmg/window.tiff "$STAGE/.background.tiff"
cp scripts/release/dmg/layout.DS_Store "$STAGE/.DS_Store"   # tied to the volume name and the file names above
rm -f "$DMG"
hdiutil create -volname "Shizumi" -srcfolder "$STAGE" -fs HFS+ -format ULFO -ov "$DMG" >/dev/null
sign $TS "$DMG"

if [[ -n ${NOTARY_PROFILE:-} ]]; then
  echo "== Notarising (profile $NOTARY_PROFILE)"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
fi

echo "== Update (Sparkle)"
BUILD="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST")"
MIN_SYSTEM="$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$PLIST")"
# generate_appcast only makes the deltas from the DMGs kept in build/updates; the feed itself comes from the
# update service, so its appcast goes to a scratch file.
rm -f "$OUT"/*.delta
"$SPARKLE_BIN/generate_appcast" ${KEY_ARGS[@]+"${KEY_ARGS[@]}"} --maximum-deltas 3 -o "$STAGE/appcast.xml" "$OUT" >/dev/null
signature() { "$SPARKLE_BIN/sign_update" ${KEY_ARGS[@]+"${KEY_ARGS[@]}"} -p "$1"; }
size() { stat -f %z "$1"; }
DELTAS=(); DELTA_JSON=""
for delta in "$OUT"/Shizumi"$BUILD"-*.delta; do
  [[ -e $delta ]] || continue
  name="$(basename "$delta")"; from="${name#Shizumi$BUILD-}"; from="${from%.delta}"
  DELTAS+=("$delta")
  DELTA_JSON+="${DELTA_JSON:+,}{\"file\":\"$name\",\"from\":\"$from\",\"length\":$(size "$delta"),\"edSignature\":\"$(signature "$delta")\"}"
done
MANIFEST="$OUT/sparkle-$VERSION.json"
printf '{"version":"%s","build":"%s","minimumSystemVersion":"%s","archive":{"file":"%s","length":%s,"edSignature":"%s"},"deltas":[%s]}\n' \
  "$VERSION" "$BUILD" "$MIN_SYSTEM" "$(basename "$DMG")" "$(size "$DMG")" "$(signature "$DMG")" "$DELTA_JSON" > "$MANIFEST"
cat "$MANIFEST"

ls -lh "$DMG"
if [[ -z $PUBLISH ]]; then
  echo "Done, not published. Test $DMG and run again with --draft or --publish."; exit 0
fi

echo "== Creating release v$VERSION in $REPO"
cp "$MANIFEST" "$STAGE/sparkle.json"
DRAFT=(); [[ $PUBLISH == --draft ]] && DRAFT=(--draft)
gh release create "v$VERSION" ${DRAFT[@]+"${DRAFT[@]}"} --repo "$REPO" --target "$(git rev-parse HEAD)" --title "Shizumi $VERSION" \
  --notes-file "$NOTES" "$DMG" ${DELTAS[@]+"${DELTAS[@]}"} "$STAGE/sparkle.json"
if [[ $PUBLISH == --draft ]]; then
  echo "Draft created. Download its DMG, test it, and press Publish: https://github.com/$REPO/releases"; exit 0
fi
echo "Published. The update service shows the version within 10 minutes (at once, with the webhook):"
echo "  https://dl.shizumi.app/Shizumi-$VERSION.dmg"
