#!/bin/bash
# Builds a release of Shizumi, signs it, packs the DMG, signs the update files for Sparkle and, with --publish,
# creates the GitHub release that the update service (updates/) turns into the feed at dl.shizumi.app.
# Runs on the Mac; the steps are in docs/development/releasing.md.
# Usage: scripts/release/release.sh <version, e.g. 0.1.0> [--publish]
set -euo pipefail
VERSION="${1:-}"; PUBLISH="${2:-}"
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Usage: scripts/release/release.sh 0.1.0 [--publish]"; exit 64; }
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

echo "== Update (Sparkle)"
BUILD="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST")"
MIN_SYSTEM="$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$PLIST")"
# generate_appcast only makes the deltas from the DMGs kept in build/updates; the feed itself comes from the
# update service, so its appcast goes to a scratch file.
rm -f "$OUT"/*.delta
"$SPARKLE_BIN/generate_appcast" --maximum-deltas 3 -o "$STAGE/appcast.xml" "$OUT" >/dev/null
# Prints: sparkle:edSignature="..." length="..."
signature() { "$SPARKLE_BIN/sign_update" "$1" | sed -E 's/.*edSignature="([^"]+)".*/\1/'; }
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
if [[ $PUBLISH != --publish ]]; then
  echo "Done, not published. Test $DMG and run again with --publish."; exit 0
fi

echo "== Publishing release v$VERSION to $REPO"
command -v gh >/dev/null || { echo "gh is missing (brew install gh; gh auth login)."; exit 1; }
cp "$MANIFEST" "$STAGE/sparkle.json"
git fetch -q origin
[[ -n $(git branch -r --contains HEAD) ]] || { echo "Push the commit of this version (git push) before publishing."; exit 1; }
gh release create "v$VERSION" --repo "$REPO" --target "$(git rev-parse HEAD)" --title "Shizumi $VERSION" \
  --notes-file "$NOTES" "$DMG" ${DELTAS[@]+"${DELTAS[@]}"} "$STAGE/sparkle.json"
echo "Published. The update service shows the version within 10 minutes (at once, with the webhook):"
echo "  https://dl.shizumi.app/Shizumi-$VERSION.dmg"
