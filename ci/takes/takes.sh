#!/bin/bash
# Screen takes of the Duo's inner display for the store preview: real time, the app's own picture, nothing added.
# Usage: ci/takes/takes.sh build/App.app com.example.app out/ LIST   LIST: lines `name|codec|scene|orientation|timeline`
set -uo pipefail
APP="$1"; BUNDLE="$2"; OUT="$3"; LIST="$4"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; DUO="python3 $ROOT/ci/duo-kit/duo.py"; mkdir -p "$OUT"
log() { echo "[$(date +%T)] $*" | tee -a "$OUT/run.log"; }
. "$ROOT/ci/bounded.sh"; . "$ROOT/ci/app-run.sh"
UDID="$(bounded 120 xcrun simctl list devices available -j | python3 -c '
import json,sys
d=json.load(sys.stdin)["devices"]
c=[(rt,x["udid"]) for rt,xs in d.items() for x in xs if "Duo" in x["name"] and "iOS-27-1" in rt]
print(sorted(c)[0][1] if c else "")')"
[ -n "$UDID" ] || { log "no Duo simulator"; exit 2; }
export DUO_UDID="$UDID"
log "$(sysctl -n machdep.cpu.brand_string), $(sysctl -n hw.ncpu) cores, $(($(sysctl -n hw.memsize)>>30)) GB; $(system_profiler SPDisplaysDataType 2>/dev/null | grep -E 'Chipset|Metal' | tr -s ' ' | tr '\n' ' ')"
simctl boot "$UDID" 2>/dev/null; SIMCTL_LIMIT=600 simctl bootstatus "$UDID" -b >/dev/null; log booted
B="$ROOT/build/duo_take"
xcrun -sdk iphonesimulator clang -arch arm64 -mios-simulator-version-min=17.0 -O2 -Wno-unused-function -o "$B" "$ROOT/ci/takes/duo_take.c" -framework IOKit -framework CoreFoundation || exit 3
codesign -f -s - "$B" 2>/dev/null
install_app "$UDID" "$APP" "$BUNDLE"
load() { sysctl -n vm.loadavg | awk '{print $2}'; }
quiet() { local i=0; while [ "$i" -lt "${1:-40}" ] && awk "BEGIN{exit !($(load)>2.5)}"; do sleep 10; i=$((i+1)); done; log "load $(load) after $((i*10)) s"; }
quiet 60
port() { $DUO panels | awk '$1=="inner"{print $2}'; }
while IFS='|' read -r name codec scene pose line; do
  case "$name" in ''|'#'*) continue;; esac
  # shellcheck disable=SC2086
  set -- $line
  log "take $name: $scene $pose $codec: $line"
  $DUO fold 180 >/dev/null 2>&1; sleep 1; $DUO orient "$pose" >/dev/null 2>&1; sleep 1
  simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
  launch_app "$UDID" "$BUNDLE" -wall.scene "$scene" </dev/null || continue
  sleep 25                                                  # the whole clip is read (12 s here at worst)
  # once through before filming: decoder and shaders warm; then bent to the first angle from flat, so the inner screen stays lit
  simctl spawn "$UDID" "$B" 0 180 4 "$2" 5 "$2" 9 180 10 180 14 "$2" </dev/null | tee -a "$OUT/run.log"
  sleep 5; quiet 12
  $DUO shot --out "$OUT" --name "$name-first" --panel inner </dev/null 2>&1 | tee -a "$OUT/run.log"; sleep 2
  xcrun simctl io "$UDID" recordVideo --codec="$codec" --force --display="$(port)" "$OUT/$name.mov" >/dev/null 2>"$OUT/rec.txt" & R=$!
  i=0; until grep -q "Recording started" "$OUT/rec.txt" || [ "$i" -gt 40 ]; do sleep 0.5; i=$((i+1)); done
  sleep 1
  simctl spawn "$UDID" "$B" "$@" </dev/null | tee -a "$OUT/run.log"
  sleep 1.5; stop_recorder "$R"; log "load $(load), $(stat -f %z "$OUT/$name.mov" 2>/dev/null) bytes"
  still_running "$name"
done < "$LIST"
$DUO fold 180 >/dev/null 2>&1
finish_run
