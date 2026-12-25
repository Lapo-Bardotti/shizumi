#!/bin/zsh
# Opens the bundled app twice on a throwaway "launchcheck" profile, once in front and once hidden, and
# fails on a missing window, runaway CPU or memory. It never types or clicks, so it runs with the
# keyboard in use. Real data and the other profiles are never opened, and only its own process is killed.
set -u
cd "${0:A:h}/../.."

PROFILE=launchcheck
CONTAINER="$HOME/Library/Containers/app.shizumi.mac/Data/Library"
MAX_RSS_MB=${MAX_RSS_MB:-400}
# In front the Home scene animates; hidden it must not render at all (idle below 1%).
MAX_CPU_FRONT=${MAX_CPU_FRONT:-30}
MAX_CPU_HIDDEN=${MAX_CPU_HIDDEN:-1}
failed=0
skipped=0

run() {
  local mode=$1 limit=$2 pid=""
  rm -rf "$CONTAINER/Application Support/Shizumi-$PROFILE"
  defaults delete "$CONTAINER/Preferences/app.shizumi.mac.$PROFILE" >/dev/null 2>&1
  if [[ $mode == hidden ]]; then open -n -j build/Shizumi.app --args -profile $PROFILE
  else open -n build/Shizumi.app --args -profile $PROFILE; fi
  for _ in {1..20}; do pid=$(pgrep -f "MacOS/Shizumi -profile $PROFILE$" | head -1); [[ -n $pid ]] && break; sleep 0.5; done
  if [[ -z $pid ]]; then echo "$mode: the app did not start"; failed=1; return; fi
  sleep 8
  # The second sample of top is the CPU over the 5 s between samples; the first is since launch.
  local cpu=$(top -l 2 -s 5 -pid $pid -stats cpu | tail -1 | tr -d ' ')
  local rss=$(( $(ps -o rss= -p $pid) / 1024 ))
  local windows locked
  read windows locked <<< "$(swift scripts/checks/window-count.swift $pid 2>/dev/null)"
  kill $pid; sleep 1; kill -9 $pid 2>/dev/null
  echo "$mode: cpu ${cpu}% (max $limit), memory ${rss} MB (max $MAX_RSS_MB), windows on screen ${windows:-?}"
  if (( rss > MAX_RSS_MB )); then failed=1; fi
  # A locked screen draws nothing, so the front run would pass for the wrong reason.
  if [[ $mode == front && ${locked:-0} == 1 ]]; then echo "front: screen locked, window and CPU not checked"; skipped=1; return; fi
  if (( cpu > limit )); then failed=1; fi
  if [[ $mode == front && ${windows:-0} -lt 1 ]]; then echo "front: no window on screen"; failed=1; fi
}

run front $MAX_CPU_FRONT
run hidden $MAX_CPU_HIDDEN
rm -rf "$CONTAINER/Application Support/Shizumi-$PROFILE"
defaults delete "$CONTAINER/Preferences/app.shizumi.mac.$PROFILE" >/dev/null 2>&1
(( failed == 0 && skipped == 1 )) && echo "passed what could be checked; run again with the screen unlocked"
exit $failed
