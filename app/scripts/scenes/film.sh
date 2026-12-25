#!/bin/sh
# Films one clip of the painted landscape and turns it into a loop without a seam, ready for Resources/Scenes.
# The painting's clock is stepped by hand (scripts/scenes/film.js) and its movement closes on itself in 10 s.
# Needs node with Playwright and ffmpeg with libx265.
# Usage: scripts/scenes/film.sh <dawn|day|dusk|night> <clear|cloudy|rain>
set -eu
[ $# -eq 2 ] || { sed -n 5p "$0"; exit 64; }
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$ROOT/Resources/Scenes/scene-$1-$2.mp4"
FRAMES="$(mktemp -d)"
trap 'rm -rf "$FRAMES"' EXIT
node "$ROOT/scripts/scenes/film.js" "$1" "$2" "$FRAMES"
mkdir -p "$ROOT/Resources/Scenes"
ffmpeg -v error -y -framerate 24 -i "$FRAMES/%04d.jpg" -an -pix_fmt yuv420p10le \
	-c:v libx265 -preset slow -crf 26 -x265-params log-level=error:ipratio=1.1:pbratio=1.1 -tag:v hvc1 "$OUT"
ls -lh "$OUT" | awk '{print $5, $9}'
