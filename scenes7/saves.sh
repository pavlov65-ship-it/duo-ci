#!/bin/bash
# Save the Live Photo of every scene in the simulator and copy what reached Photos out of it.
# Usage: scenes7/saves.sh build/TunnelBook.app com.yaropvlv.tunnelbook out iphone|duo
# The app saves by itself at launch (-wall.livetest 1), through the same call as its Save button.
set -uo pipefail
APP="$1"; BUNDLE="$2"; OUT="$3"; KIND="$4"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; mkdir -p "$OUT/saved"
log() { echo "[$(date +%T)] $*" | tee -a "$OUT/run.log"; }
. "$ROOT/ci/bounded.sh"
. "$ROOT/ci/app-run.sh"
UDID="$(bounded 120 xcrun simctl list devices available -j | KIND="$KIND" python3 -I -c '
import json,os,re,sys
d=json.load(sys.stdin)["devices"]; duo=os.environ["KIND"]=="duo"
v=lambda r:tuple(map(int,re.findall(r"\d+",r.split("iOS-")[-1])))
ok=(lambda n:"Duo" in n) if duo else (lambda n:re.fullmatch(r"iPhone \d+",n))
c=[(v(r),x["name"],x["udid"]) for r,xs in d.items() if "iOS-" in r for x in xs if ok(x["name"])]
print(max(c)[2] if c else "")')"
[ -n "$UDID" ] || { log "FAIL: no $KIND simulator"; exit 2; }
simctl boot "$UDID" 2>/dev/null; SIMCTL_LIMIT=600 simctl bootstatus "$UDID" -b >/dev/null
log "$KIND: $(bounded 120 xcrun simctl list devices | grep "$UDID" | sed 's/ (.*//;s/^ *//')"
if [ "$KIND" = duo ]; then export DUO_UDID="$UDID"; python3 "$ROOT/ci/duo-kit/duo.py" fold 180 2>&1 | tee -a "$OUT/run.log"; fi
install_app "$UDID" "$APP" "$BUNDLE"
for p in photos-add photos; do simctl privacy "$UDID" grant $p "$BUNDLE" >/dev/null 2>&1 || log "grant $p failed"; done
MEDIA="$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data/Media"
live() { python3 -I -c '
import sqlite3,sys
try:
    c=sqlite3.connect(f"file:{sys.argv[1]}/PhotoData/Photos.sqlite?mode=ro",uri=True)
    for d,f in c.execute("select ZDIRECTORY,ZFILENAME from ZASSET where ZTRASHEDSTATE=0 and ZKINDSUBTYPE=2 order by Z_PK"): print(f"{d}/{f}")
except sqlite3.Error: pass' "$MEDIA"; }
bad=0
for s in bloom city fire frost sunrise dandelion snow ink; do
  live | sort > before.txt; simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
  t=$(date +%s); launch_app "$UDID" "$BUNDLE" -wall.scene $s -wall.owned 1 -wall.livetest 1 || log "launch failed: $s"
  new=""; while [ -z "$new" ] && [ $(( $(date +%s) - t )) -lt 600 ]; do sleep 5; new="$(live | sort | comm -13 before.txt - | tail -n 1)"; done
  [ -n "$new" ] || { log "FAIL $s: nothing in Photos after 600 s"; bad=1; simctl io "$UDID" screenshot "$OUT/fail-$s.png" >/dev/null 2>&1; continue; }
  sleep 3; still="$MEDIA/$new"; mov="$(ls "${still%.*}".[Mm][Oo][Vv] 2>/dev/null | head -n 1)"
  cp "$still" "$OUT/saved/$KIND-$s.${still##*.}"; [ -n "$mov" ] && cp "$mov" "$OUT/saved/$KIND-$s.mov" || { log "FAIL $s: no clip beside $new"; bad=1; }
  log "saved $s in $(( $(date +%s) - t )) s: $new"
done
ls -l "$OUT/saved" | tee -a "$OUT/run.log"
exit $bad
