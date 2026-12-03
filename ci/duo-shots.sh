#!/bin/bash
# Boot the iPhone Duo simulator, install an app, fold it into three poses and capture
# both displays in each, plus one short film of the inner display bending.
# Usage: ci/duo-shots.sh build/DuoProbe.app com.yaropvlv.duoprobe out/
# Folding uses the vendored MIT kit in ci/duo-kit (pinned, read before use):
# duo_fold.c posts the same HID event as Xcode Device Hub's hinge slider.
set -uo pipefail
APP="$1"; BUNDLE="$2"; OUT="${3:-out}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DUO="python3 $ROOT/ci/duo-kit/duo.py"
mkdir -p "$OUT"
log() { echo "[$(date +%T)] $*" | tee -a "$OUT/run.log"; }

xcrun simctl list devices available | grep -i "duo" | tee -a "$OUT/run.log"
UDID="$(xcrun simctl list devices available -j | python3 -c '
import json,sys
d=json.load(sys.stdin)["devices"]
c=[(rt,x["udid"]) for rt,xs in d.items() for x in xs if "Duo" in x["name"] and "iOS-27-1" in rt]
c=c or [(rt,x["udid"]) for rt,xs in d.items() for x in xs if "Duo" in x["name"]]
print(sorted(c)[0][1] if c else "")')"
[ -n "$UDID" ] || { log "no iPhone Duo simulator on this image"; exit 2; }
export DUO_UDID="$UDID"
log "Duo simulator $UDID"
xcrun simctl boot "$UDID" 2>/dev/null; xcrun simctl bootstatus "$UDID" -b >/dev/null
log "booted"
xcrun simctl io "$UDID" enumerate > "$OUT/ports.txt" 2>&1
$DUO panels | tee -a "$OUT/run.log"
xcrun simctl install "$UDID" "$APP"
xcrun simctl launch "$UDID" "$BUNDLE" | tee -a "$OUT/run.log"
sleep 4

pose() {  # name angle
  log "pose $1 ($2°)"
  $DUO fold "$2" 2>&1 | tee -a "$OUT/run.log"
  sleep 4
  # simctl on a busy runner sometimes aborts (SIGABRT in `simctl list`): retry the capture.
  for try in 1 2 3; do
    $DUO shot --out "$OUT" --name "$1" --panel both 2>&1 | grep -v -E '^ +(File|raise|  )' | tee -a "$OUT/run.log"
    [ -f "$OUT/$1-cover.png" ] && [ -f "$OUT/$1-inner.png" ] && break
    log "shot $1 incomplete (try $try), retrying"; sleep 5
  done
  $DUO status 2>&1 | tee -a "$OUT/run.log"
}
pose 1-closed 0
pose 2-open 180
pose 3-half 90

log "film: bend 90 -> 180 -> 90 on the inner display"
$DUO record --out "$OUT" --name 4-bend --panel inner path:2:90:180 wait:1.5 path:2:180:90 wait:1.5 2>&1 | tee -a "$OUT/run.log"
: # app log stays on the runner (public repo)
ls -la "$OUT" | tee -a "$OUT/run.log"
xcrun simctl shutdown "$UDID" || true
