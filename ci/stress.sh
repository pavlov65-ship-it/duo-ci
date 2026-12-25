#!/bin/bash
# Lifecycle stress for the Foldframe wallpaper app (target TunnelBook), built with a sanitizer (build-sim.sh SANITIZE=):
# fast scene cycling, folds mid-scene, background/foreground, a simulated memory warning, Live Photo save with Photos
# denied then granted, footprint per scene. The public job log gets counts only; the details (sanitizer reports, crash
# report heads, footprints, the app log) go to the artifact file <kind>-<label>-stress-app-log.txt.
# Usage: ci/stress.sh build/App.app BUNDLE out duo|iphone asan|tsan|plain
set -uo pipefail
APP="$1"; BUNDLE="$2"; OUT="$3"; KIND="$4"; LABEL="${5:-plain}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$OUT"; OUTA="$(cd "$OUT" && pwd)"
EXE="$(basename "$APP" .app)"
REPORT="$OUTA/$KIND-$LABEL-stress-app-log.txt"
log() { echo "[$(date +%T)] $*" | tee -a "$OUT/run.log" >> "$REPORT"; echo "[$(date +%T)] $*"; }
. "$ROOT/ci/bounded.sh"
. "$ROOT/ci/app-run.sh"
DUO="python3 $ROOT/ci/duo-kit/duo.py"
: > "$REPORT"

UDID="$(bounded 120 xcrun simctl list devices available -j | KIND="$KIND" python3 -c '
import json,os,re,sys
d=json.load(sys.stdin)["devices"]
def ver(rt):
    m=re.search(r"iOS-(\d+)-(\d+)",rt); return (int(m.group(1)),int(m.group(2))) if m else (0,0)
if os.environ["KIND"]=="duo":
    c=[((0,0) if "iOS-27-1" in rt else ver(rt),x["udid"]) for rt,xs in d.items() for x in xs if "Duo" in x["name"]]
    c.sort(); print(c[0][1] if c else "")
else:
    c=[(ver(rt),("Pro" in x["name"]),x["udid"]) for rt,xs in d.items() if "iOS" in rt for x in xs
       if x["name"].startswith("iPhone") and not re.search(r"Duo|Max|Plus|Air|SE|mini|Fold",x["name"])]
    c.sort(reverse=True); print(c[0][2] if c else "")')"
[ -n "$UDID" ] || { log "no $KIND simulator"; exit 2; }
export DUO_UDID="$UDID"
log "stress $KIND/$LABEL on $UDID"
simctl boot "$UDID" 2>/dev/null; SIMCTL_LIMIT=600 simctl bootstatus "$UDID" -b >/dev/null
install_app "$UDID" "$APP" "$BUNDLE"
simctl privacy "$UDID" grant photos-add "$BUNDLE" >/dev/null 2>&1 || log "photos-add grant failed"
fold() { [ "$KIND" = duo ] && $DUO fold "$1" >/dev/null 2>&1; return 0; }
TILT=(); [ "$KIND" = iphone ] && TILT=(-wall.tiltsim 1)

# sanitizer options for every launch (TSan keeps going and reports every race; ASan stops at the first error)
export SIMCTL_CHILD_TSAN_OPTIONS="halt_on_error=0:report_signal_unsafe=0"
export SIMCTL_CHILD_ASAN_OPTIONS="detect_leaks=0:print_summary=1"
N=0; PID=""; CRASHES=0; RELAUNCH=0
launch() {  # args...: fresh launch, console to console-N.txt
  N=$((N+1))
  simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1; sleep 1
  local res; res="$(simctl launch --stdout="$OUTA/console-$N.txt" --stderr="$OUTA/console-$N.txt" "$UDID" "$BUNDLE" "$@" 2>&1)"
  PID="$(echo "$res" | grep -oE '[0-9]+$' | tail -n 1)"
  [ -n "$PID" ] || log "launch failed: $res"
}
alive() {  # phase
  if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then return 0; fi
  CRASHES=$((CRASHES+1)); log "APP GONE after $1 (pid $PID)"; return 1
}
mb() {  # footprint of PID in MB (host `footprint`, else RSS)
  local f; f="$(bounded 60 footprint "$PID" 2>/dev/null | grep -oE 'Footprint: [0-9.]+ [KMG]B' | head -n 1)"
  if [ -n "$f" ]; then echo "$f" | awk '{v=$2; if($3=="KB")v/=1024; if($3=="GB")v*=1024; printf "%.0f", v}'
  else ps -o rss= -p "$PID" 2>/dev/null | awk '{printf "%.0f (rss)", $1/1024}'; fi
}

# Main Thread Checker (plain build only): inserted like Xcode does; dropped if the app can't start with it
if [ "$LABEL" = plain ]; then
  MTC="$(find "$(xcode-select -p)/Platforms/iPhoneSimulator.platform" "$(xcode-select -p)/usr/lib" -name libMainThreadChecker.dylib 2>/dev/null | head -n 1)"
  if [ -n "$MTC" ]; then
    export SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$MTC"
    launch -wall.scene jelly -wall.hint 0; sleep 6
    if kill -0 "$PID" 2>/dev/null; then log "main thread checker on"; else log "main thread checker unusable here, off"; unset SIMCTL_CHILD_DYLD_INSERT_LIBRARIES; fi
  fi
fi

# A: scene cycling (1.2 s per scene, faster than a fade + load) with folds mid-scene
log "A: cycle scenes + folds"
launch -wall.scene jelly -wall.hint 0 -wall.cycle 1.2 ${TILT[@]+"${TILT[@]}"}
for i in 1 2 3 4 5 6 7 8; do fold 180; sleep 1.5; fold 95; sleep 1; fold 0; sleep 1.5; fold 140; sleep 1; done
[ "$KIND" = iphone ] && sleep 30
alive "A cycle" || true

# B: every scene on its own: open, fold through, footprint
log "B: footprint per scene (MB, $LABEL build)"
SCENES="$(grep -oE '^[a-z]+\|[01]\|-wall.scene [a-z]+$' "$ROOT/app/$EXE/ci-scenes.txt" | sed 's/|.*//')"
for s in $SCENES; do
  fold 180
  launch -wall.scene "$s" -wall.hint 0 ${TILT[@]+"${TILT[@]}"}; sleep 6
  fold 60; sleep 1.5; fold 170; sleep 1.5; fold 0; sleep 2; fold 180; sleep 2
  if alive "B $s"; then log "footprint $s $(mb)"; fi
done
if [ "$LABEL" = plain ]; then
  bounded 180 leaks "$PID" > "$OUTA/leaks.txt" 2>&1
  log "leaks: $(grep -m1 -E 'leaks for|Process [0-9]+: [0-9]+ leak' "$OUTA/leaks.txt" || tail -n 1 "$OUTA/leaks.txt")"
fi

# C: background / foreground (hinge moves while in the background), a loop scene then the scrub scene
log "C: background/foreground"
for s in jelly bloom; do
  fold 180
  launch -wall.scene "$s" -wall.hint 0 ${TILT[@]+"${TILT[@]}"}; sleep 5
  first="$PID"
  for i in 1 2 3 4 5; do
    simctl launch "$UDID" com.apple.Preferences >/dev/null 2>&1; sleep 2
    fold 90; sleep 1; fold 180; sleep 1
    res="$(simctl launch "$UDID" "$BUNDLE" 2>&1)"; p="$(echo "$res" | grep -oE '[0-9]+$' | tail -n 1)"
    [ -n "$p" ] && [ "$p" != "$first" ] && { RELAUNCH=$((RELAUNCH+1)); log "C $s: came back as a new process ($first -> $p)"; first="$p"; PID="$p"; }
    sleep 3
  done
  alive "C $s" && log "footprint after bg/fg $s $(mb)"
done

# D: memory warning (the simulator's own notification), on the scrub scene
log "D: memory warning"
launch -wall.scene bloom -wall.hint 0 ${TILT[@]+"${TILT[@]}"}; sleep 6
bounded 60 xcrun simctl spawn "$UDID" notifyutil -p UISimulatedMemoryWarningNotification >/dev/null 2>&1 || log "notifyutil failed"
sleep 3; alive "D memory warning" && log "footprint after memory warning $(mb)"

# E: Live Photo save with Photos denied, then granted
log "E: photos denied / granted"
simctl privacy "$UDID" revoke photos-add "$BUNDLE" >/dev/null 2>&1 || log "revoke failed"
launch -wall.scene jelly -wall.hint 0 -wall.livetest 1; sleep 14; alive "E denied" || true
simctl privacy "$UDID" grant photos-add "$BUNDLE" >/dev/null 2>&1 || log "grant failed"
launch -wall.scene bloom -wall.hint 0 -wall.livetest 1; sleep 20; alive "E granted" || true
simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1; sleep 2

# collect: sanitizer / checker reports from the consoles, crash reports, the app log
SAN_A="$(cat "$OUTA"/console-*.txt 2>/dev/null | grep -c 'ERROR: AddressSanitizer' || true)"
SAN_T="$(cat "$OUTA"/console-*.txt 2>/dev/null | grep -c 'WARNING: ThreadSanitizer' || true)"
MTCN="$(cat "$OUTA"/console-*.txt 2>/dev/null | grep -c 'Main Thread Checker' || true)"
REPS="$(ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep "^$EXE[-_.]" | grep -vc "^${EXE}Widgets" || true)"
WREPS="$(ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -c "^${EXE}Widgets" || true)"
{
  echo "==== sanitizer / main thread checker reports"
  for f in "$OUTA"/console-*.txt; do
    grep -q -E 'Sanitizer|Main Thread Checker|runtime error|Fatal error|fatal error' "$f" 2>/dev/null || continue
    echo "---- ${f##*/}"; grep -v '^\s*$' "$f" | head -n 400
  done
  echo "==== crash reports"
  for f in $( (ls -t "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep "^$EXE[-_.]" | grep -v "^${EXE}Widgets" | head -n 4; ls -t "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep "^${EXE}Widgets" | head -n 1) ); do
    echo "---- $f"; head -c 12000 "$HOME/Library/Logs/DiagnosticReports/$f"; echo
  done
  echo "==== app log"
  bounded 120 xcrun simctl spawn "$UDID" log show --last 60m --style compact --predicate "subsystem == \"$EXE\"" 2>/dev/null | tail -n 1500
  echo "==== runtime issues, faults and errors of the process (other subsystems)"
  bounded 120 xcrun simctl spawn "$UDID" log show --last 60m --style compact \
    --predicate "process == \"$EXE\" AND (messageType == fault OR messageType == error OR subsystem == \"com.apple.runtime-issues\") AND subsystem != \"$EXE\"" 2>/dev/null | tail -n 400
  echo "==== widget extension log (errors and faults of ${EXE}Widgets and the extension host)"
  bounded 120 xcrun simctl spawn "$UDID" log show --last 60m --style compact \
    --predicate "(process == \"${EXE}Widgets\" AND (messageType == error OR messageType == fault)) OR (eventMessage CONTAINS \"${EXE}Widgets\" AND (messageType == error OR messageType == fault))" 2>/dev/null | tail -n 120
} >> "$REPORT"
log "SUMMARY $KIND/$LABEL: app gone $CRASHES, relaunched on return $RELAUNCH, ASan errors $SAN_A, TSan warnings $SAN_T, main-thread-checker $MTCN, app crash reports $REPS, widget crash reports $WREPS, livetest: $(grep -c 'livetest' "$REPORT") lines"
simctl shutdown "$UDID" || true
[ "$CRASHES" = 0 ] || { log "FAIL: the app was gone $CRASHES times"; exit 6; }
exit 0
