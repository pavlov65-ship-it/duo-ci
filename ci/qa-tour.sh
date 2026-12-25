#!/bin/bash
# Foldframe QA build (Swift flag FOLDFRAME_QA) on the iPhone Duo simulator: the self-running tour starts at launch on
# the cover, its lap card is shot on the cover, the phone unfolds (the tour goes on on the inner display), the second
# lap card shows both displays, then the tunnelbook://qa deep link stops and restarts the tour.
# Usage: ci/qa-tour.sh build/TunnelBook.app com.yaropvlv.tunnelbook out/
# The sim runs a 2 s dwell (a lap ~35 s) and keeps each lap card 30 s so the shots can't miss it.
set -uo pipefail
APP="$1"; BUNDLE="$2"; OUT="${3:-out}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DUO="python3 $ROOT/ci/duo-kit/duo.py"
mkdir -p "$OUT"
log() { echo "[$(date +%T)] $*" | tee -a "$OUT/run.log"; }
. "$ROOT/ci/bounded.sh"
. "$ROOT/ci/app-run.sh"

UDID="$(bounded 120 xcrun simctl list devices available -j | python3 -c '
import json,sys
d=json.load(sys.stdin)["devices"]
c=[(rt,x["udid"]) for rt,xs in d.items() for x in xs if "Duo" in x["name"] and "iOS-27-1" in rt]
c=c or [(rt,x["udid"]) for rt,xs in d.items() for x in xs if "Duo" in x["name"]]
print(sorted(c)[0][1] if c else "")')"
[ -n "$UDID" ] || { log "no iPhone Duo simulator on this image"; exit 2; }
export DUO_UDID="$UDID"
log "Duo simulator $UDID"
simctl boot "$UDID" 2>/dev/null; SIMCTL_LIMIT=600 simctl bootstatus "$UDID" -b >/dev/null
log "booted"
install_app "$UDID" "$APP" "$BUNDLE"

capture() {  # name panel
  for try in 1 2 3; do
    local res; res="$($DUO shot --out "$OUT" --name "$1" --panel "$2" --wait 8 2>&1)"
    echo "$res" | grep -v -E '^ +(File|raise|  )' | tee -a "$OUT/run.log"
    ls "$OUT/$1"-*.png >/dev/null 2>&1 && break
    case "$res" in *"timed out after"*) log "TIMEOUT shot $1: skipped"; break;; esac
    log "shot $1 incomplete (try $try), retrying"; sleep 4
  done
}
at() {  # wait until N s after launch
  local left=$(( $1 - (SECONDS - T0) ))
  [ "$left" -gt 0 ] && sleep "$left"
  log "t+$((SECONDS - T0)) s: $2"
}

$DUO orient portrait >/dev/null 2>&1
$DUO fold 0 2>&1 | tee -a "$OUT/run.log"; sleep 2
launch_app "$UDID" "$BUNDLE" -qa.dwell 2 -qa.card 30 || { log "launch failed"; exit 6; }
T0=$SECONDS
at 7 "tour on the cover"
capture qa-1-outer-hud cover
at 46 "lap 1 card (cover)"
capture qa-2-outer-card cover
$DUO fold 180 2>&1 | tee -a "$OUT/run.log"
at 52 "unfolded, card on the inner display"
capture qa-3-inner-card inner
at 76 "lap 2 on the inner display"
capture qa-4-inner-hud inner
at 112 "lap 2 card: both displays"
capture qa-5-inner-card inner
simctl openurl "$UDID" 'tunnelbook://qa?stop=1' || log "openurl stop failed"
at 128 "deep link stop"
capture qa-6-link-stop inner
simctl openurl "$UDID" 'tunnelbook://qa?dwell=3' || log "openurl start failed"
at 136 "deep link restart"
capture qa-7-link-start inner
still_running "tour"
ls -la "$OUT" | tee -a "$OUT/run.log"
bounded 120 xcrun simctl spawn "$UDID" log show --last 30m --style compact \
  --predicate "subsystem == \"$(basename "$APP" .app)\"" 2>/dev/null | tail -n 1500 > "$OUT/qa-app-log.txt" || true
echo "---- system errors in the process (last 200)" >> "$OUT/qa-app-log.txt"
bounded 120 xcrun simctl spawn "$UDID" log show --last 30m --style compact \
  --predicate "process == \"$(basename "$APP" .app)\" AND messageType == error AND subsystem != \"$(basename "$APP" .app)\"" 2>/dev/null \
  | tail -n 200 >> "$OUT/qa-app-log.txt" || true
log "qa lines:"; grep -E ' qa ' "$OUT/qa-app-log.txt" | sed -E 's/^.*(qa )/\1/' | tail -n 60 | tee -a "$OUT/run.log"
simctl shutdown "$UDID" || true
finish_run
