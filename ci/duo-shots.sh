#!/bin/bash
# Boot the iPhone Duo simulator, install an app and, for each scene, capture both displays
# closed / flat (book, 180°) / laptop (90°, upright) / laptop turned the other way, plus an
# optional film of the inner display bending.
# Usage: ci/duo-shots.sh build/App.app com.example.app out/ [scenes-file]
# Scenes file (optional, from the app folder): one scene per line `name|video 0/1|launch args`.
# Folding uses the vendored MIT kit in ci/duo-kit (pinned, read before use):
# duo_fold.c posts the same HID event as Xcode Device Hub's hinge slider.
set -uo pipefail
APP="$1"; BUNDLE="$2"; OUT="${3:-out}"; SCENES="${4:-}"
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
. "$ROOT/ci/soft-keyboard.sh"; no_hw_keyboard "$UDID"
simctl boot "$UDID" 2>/dev/null; SIMCTL_LIMIT=600 simctl bootstatus "$UDID" -b >/dev/null
log "booted"
soft_keyboard_now "$UDID" 2>&1 | tee -a "$OUT/run.log"
$DUO panels | tee -a "$OUT/run.log"
install_app "$UDID" "$APP" "$BUNDLE"
# Photos add-only access granted up front (wallpaper apps save stills / Live Photos without a prompt blocking the shots).
simctl privacy "$UDID" grant photos-add "$BUNDLE" >/dev/null 2>&1 || log "photos-add grant failed"

photos_check() {  # count assets in the simulator's Photos library (ZKINDSUBTYPE 2 = Live Photo)
  local db="$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data/Media/PhotoData/Photos.sqlite"
  [ -f "$db" ] || { log "photos: no library yet"; return; }
  python3 -I -c '
import sqlite3,sys
c=sqlite3.connect(sys.argv[1])
total,live=c.execute("select count(*), sum(case when ZKINDSUBTYPE=2 then 1 else 0 end) from ZASSET where ZTRASHEDSTATE=0").fetchone()
print(f"photos: {total} assets, {live or 0} Live Photos")' "$db" 2>&1 | tee -a "$OUT/run.log"
}

capture() {  # name panel
  # simctl on a busy runner sometimes aborts (SIGABRT in `simctl list`): retry the capture.
  for try in 1 2 3; do
    local res; res="$($DUO shot --out "$OUT" --name "$1" --panel "$2" --wait 8 2>&1)"
    echo "$res" | grep -v -E '^ +(File|raise|  )' | tee -a "$OUT/run.log"
    ls "$OUT/$1"-*.png >/dev/null 2>&1 && break
    # duo.py limits every simctl call to 120 s; a hung capture is skipped, not retried.
    case "$res" in *"timed out after"*) log "TIMEOUT shot $1: skipped"; break;; esac
    log "shot $1 incomplete (try $try), retrying"; sleep 4
  done
}

scene() {  # name video args...
  local name="$1" video="$2"; shift 2
  log "scene $name: $*"
  # a crash-recovery reboot (duo.py) may bring the hardware keyboard back: drop it again for keyboard rows
  case "$name" in *keyboard*) soft_keyboard_now "$UDID" 2>&1 | tee -a "$OUT/run.log";; esac
  $DUO orient portrait >/dev/null 2>&1
  $DUO fold 0 2>&1 | tee -a "$OUT/run.log"; sleep 2
  simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
  launch_app "$UDID" "$BUNDLE" "$@" || log "launch failed: $name"
  sleep 5
  capture "$name-1-closed" both
  $DUO fold 180 2>&1 | tee -a "$OUT/run.log"; sleep 4
  capture "$name-2-flat" both
  $DUO orient landscape-left 2>&1 | tee -a "$OUT/run.log"
  $DUO fold 90 2>&1 | tee -a "$OUT/run.log"; sleep 4
  capture "$name-3-laptop" both
  $DUO orient landscape-right 2>&1 | tee -a "$OUT/run.log"; sleep 3
  capture "$name-4-laptop-turned" inner
  if [ "$video" = 1 ]; then
    $DUO orient landscape-left >/dev/null 2>&1; sleep 2
    $DUO record --out "$OUT" --name "$name-5-bend" --panel inner path:2:90:180 wait:1 path:1.2:180:60 wait:1 path:2:60:110 wait:1.5 path:2.5:110:0 wait:2 2>&1 | tee -a "$OUT/run.log"
    # Slow close and open on their own, for judging the case animation frame by frame.
    $DUO fold 180 2>&1 | tee -a "$OUT/run.log"; sleep 3
    $DUO record --out "$OUT" --name "$name-6-close" --panel inner wait:1 path:4:180:0 wait:2.5 2>&1 | tee -a "$OUT/run.log"
    sleep 2
    $DUO record --out "$OUT" --name "$name-7-open" --panel inner wait:0.5 path:4:0:180 wait:2 2>&1 | tee -a "$OUT/run.log"
  fi
  still_running "$name"
  # `-wall.livetest 1`: the app saved a Live Photo at launch; check the library has it as one (the shots show the app's own verdict)
  case " $* " in *" -wall.livetest 1 "*) photos_check;; esac
  # `-shot.home 1`: quit the app and shoot the home screen flat (the app icon)
  case " $* " in *" -shot.home 1 "*)
    $DUO orient portrait >/dev/null 2>&1; $DUO fold 180 2>&1 | tee -a "$OUT/run.log"; sleep 2
    simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1; sleep 4
    capture "$name-8-home" inner;;
  esac
}

if [ -n "$SCENES" ] && [ -f "$SCENES" ]; then
  while IFS='|' read -r name video args; do
    case "$name" in ''|'#'*) continue;; esac
    # shellcheck disable=SC2086
    scene "$name" "$video" $args < /dev/null
  done < "$SCENES"
else
  scene app 1
fi
ls -la "$OUT" | tee -a "$OUT/run.log"
# The app's own log (Logger subsystem = the executable name, AppIDs.logSubsystem), as iphone-shots.sh keeps it: focus, render errors.
bounded 120 xcrun simctl spawn "$UDID" log show --last 90m --style compact \
  --predicate "subsystem == \"$(basename "$APP" .app)\"" 2>/dev/null | tail -n 1500 > "$OUT/duo-app-log.txt" || true
echo "---- system errors in the $(basename "$APP" .app) process (last 300)" >> "$OUT/duo-app-log.txt"
bounded 120 xcrun simctl spawn "$UDID" log show --last 90m --style compact \
  --predicate "process == \"$(basename "$APP" .app)\" AND messageType == error AND subsystem != \"$(basename "$APP" .app)\"" 2>/dev/null \
  | tail -n 300 >> "$OUT/duo-app-log.txt" || true
simctl shutdown "$UDID" || true
[ "$(find "$OUT" -maxdepth 1 -name '*.png' | wc -l)" -gt 0 ] || { log "FAIL: no screenshots"; exit 4; }
finish_run
