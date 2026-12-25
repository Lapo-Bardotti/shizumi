#!/bin/sh
# Launch, idle memory and idle CPU of the release app on the reference data set (10 000 tasks in 100
# projects), on a throwaway "bench" profile. Opens the app window RUNS + 1 times: run it with the screen free.
#
#   scripts/checks/bench-launch.sh            # 30 launches, then 60 s idle
#   RUNS=5 IDLE_SECONDS=600 scripts/checks/bench-launch.sh
#
# What it measures, and what it does not:
# - Launch: milliseconds from the kernel starting the process to the turn after the first window content
#   appeared, printed by the app itself (-benchLaunch YES). The file cache stays warm between runs, so this
#   is a new process on a warm disk, not a cold boot. Targets: p95 up to 2000 ms.
# - Idle: resident memory and average CPU of the last launch, left on Home for IDLE_SECONDS. Targets: RSS up
#   to 400 MB with Home, CPU under 1% of one core over 10 min (IDLE_SECONDS=600).
# - Energy, frames and wakeups need Instruments and are not measured here.
#
# Seeding writes into the app's sandbox container, so macOS may ask once whether Terminal may access data
# from other apps.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNS="${RUNS:-30}"
IDLE_SECONDS="${IDLE_SECONDS:-60}"
TASKS="${TASKS:-10000}"
PROJECTS="${PROJECTS:-100}"
APP="$ROOT/build/Shizumi.app"
BIN="$APP/Contents/MacOS/Shizumi"
CONTAINER="$HOME/Library/Containers/app.shizumi.mac/Data/Library"
DATA="$CONTAINER/Application Support/Shizumi-bench"
PREFS="$CONTAINER/Preferences/app.shizumi.mac.bench"
WORK="$(mktemp -d)"

quit_app() {
    osascript -e 'quit app id "app.shizumi.mac"' >/dev/null 2>&1 || true
    sleep 1
}

cleanup() {
    quit_app
    rm -rf "$WORK" "$DATA"
    defaults delete "$PREFS" >/dev/null 2>&1 || true
}
trap cleanup EXIT

cd "$ROOT"
./scripts/bundle/bundle.sh release >/dev/null
swift build -c release --product ShizumiProbe >/dev/null
PROBE="$(swift build -c release --show-bin-path)/ShizumiProbe"

quit_app
rm -rf "$DATA"
defaults delete "$PREFS" >/dev/null 2>&1 || true
mkdir -p "$DATA"
"$PROBE" seed "$DATA/shizumi.sqlite" "$TASKS" "$PROJECTS"

# Starts the app, waits for its launch line, leaves the process running. Prints "<pid> <ms>".
launch() {
    log="$WORK/launch.log"
    : >"$log"
    "$BIN" -profile bench -benchLaunch YES >"$log" 2>/dev/null &
    pid=$!
    waited=0
    while ! grep -q '^interactive_ms=' "$log"; do
        sleep 0.1
        waited=$((waited + 1))
        if [ "$waited" -gt 300 ]; then
            echo "launch did not report within 30 s" >&2
            kill "$pid" 2>/dev/null || true
            exit 1
        fi
    done
    echo "$pid $(sed -n 's/^interactive_ms=//p' "$log" | head -1)"
}

: >"$WORK/times"
i=1
while [ "$i" -le "$RUNS" ]; do
    # shellcheck disable=SC2046 # "<pid> <ms>" is split on purpose.
    set -- $(launch)
    echo "$2" >>"$WORK/times"
    kill "$1" 2>/dev/null || true
    wait "$1" 2>/dev/null || true
    sleep 1
    i=$((i + 1))
done

sort -n "$WORK/times" >"$WORK/sorted"
count=$(wc -l <"$WORK/sorted" | tr -d ' ')
at() { sed -n "$(((count * $1 + 99) / 100))p" "$WORK/sorted"; }
echo "launch: $count runs, p50 $(at 50) ms, p95 $(at 95) ms, max $(tail -1 "$WORK/sorted") ms (target p95 <= 2000)"

# CPU seconds used so far by a process, from ps "[[dd-]hh:]mm:ss.cc".
cpu_seconds() {
    ps -o time= -p "$1" | awk -F'[:-]' '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; print s }'
}

# shellcheck disable=SC2046 # "<pid> <ms>" is split on purpose.
set -- $(launch)
pid=$1
sleep 5
before=$(cpu_seconds "$pid")
sleep "$IDLE_SECONDS"
after=$(cpu_seconds "$pid")
rss_kb=$(ps -o rss= -p "$pid" | tr -d ' ')
echo "idle: ${IDLE_SECONDS} s on Home, RSS $((rss_kb / 1024)) MB (target <= 400 with Home)," \
    "CPU $(echo "$before $after $IDLE_SECONDS" | awk '{ printf "%.2f", ($2 - $1) / $3 * 100 }')% of one core (target < 1)"
kill "$pid" 2>/dev/null || true
