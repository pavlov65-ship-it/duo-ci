#!/bin/bash
# Plain iPhone (no hinge) screenshots: boot a regular iPhone simulator, install the app and, for each
# scene, launch it with the scene's arguments and capture the screen; scenes with video=1 also get a
# short screen recording from launch.
# Usage: ci/iphone-shots.sh build/App.app com.example.app out/ [scenes-file]
# Scenes file (from the app folder): one scene per line `name|video 0/1|launch args`; `video` may carry a
# capture delay in seconds for still shots that fade in slowly: `0:14` (default 6 s after launch).
set -uo pipefail
APP="$1"; BUNDLE="$2"; OUT="${3:-out}"; SCENES="${4:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$OUT"
log() { echo "[$(date +%T)] $*" | tee -a "$OUT/iphone.log"; }
. "$ROOT/ci/bounded.sh"
. "$ROOT/ci/app-run.sh"
MIN="$(min_os "$APP")" && [ -n "$MIN" ] || { log "FAIL: no MinimumOSVersion in $APP"; exit 2; }

# A current regular iPhone on the newest iOS runtime (no Duo, no Plus/Max: the common size).
# SIM=iphone-iosNN (iphone-ios26, iphone-ios18): the same on an older iOS NN.x runtime, the oldest one at or above the
# app's MinimumOSVersion that Xcode can download and that stays booted. 2026-12: Xcode 27.1 offers no 18.x at all.
# SIM=ipad: an iPad on the newest runtime (an iPhone-only app runs there in compatibility mode, as App Review does).
pick_sim() {
  bounded 120 xcrun simctl list devices available -j | SIM="${SIM:-iphone}" MIN="$MIN" python3 -c '
import json,os,re,sys
d=json.load(sys.stdin)["devices"]; sim=os.environ["SIM"]
def ver(rt):
    m=re.search(r"iOS-(\d+)-(\d+)",rt); return (int(m.group(1)),int(m.group(2))) if m else (0,0)
if sim=="ipad":
    c=[(ver(rt),("Pro" not in x["name"]),x["name"],x["udid"]) for rt,xs in d.items() if "iOS" in rt for x in xs
       if x["name"].startswith("iPad")]
else:
    c=[(ver(rt),("Pro" in x["name"]),x["name"],x["udid"]) for rt,xs in d.items() if "iOS" in rt for x in xs
       if x["name"].startswith("iPhone") and not re.search(r"Duo|Max|Plus|Air|SE|mini|Fold",x["name"])]
    if sim=="iphone-max":  # App Store 6.9" stills (1320x2868)
        c=[(ver(rt),x["name"],x["name"],x["udid"]) for rt,xs in d.items() if "iOS" in rt for x in xs
           if x["name"].startswith("iPhone") and x["name"].endswith("Pro Max")]
    m=re.fullmatch(r"iphone-ios(\d+)",sim)
    if m: c=[e for e in c if e[0][0]==int(m.group(1))]
c=[e for e in c if e[0]>=tuple((list(map(int,os.environ["MIN"].split(".")))+[0])[:2])]  # never a runtime below the app minimum
c.sort(reverse=True)
print(c[0][3] if c else "")'
}
UDID="$(pick_sim)"
OLD=""; case "${SIM:-}" in iphone-ios[0-9]*) OLD="${SIM#iphone-ios}";; esac
. "$ROOT/ci/soft-keyboard.sh"
PREPARED=0
state() { bounded 120 xcrun simctl list devices -j | python3 -c "import json,sys;print(next((x['state'] for xs in json.load(sys.stdin)['devices'].values() for x in xs if x['udid']=='$1'),'gone'))"; }
if [ -z "$UDID" ] && [ -n "$OLD" ]; then
  log "no iOS $OLD simulator: runtimes on this image:"; bounded 120 xcrun simctl list runtimes | tee -a "$OUT/iphone.log"
  # Xcode only offers some NN.x builds, and an older runtime often shuts down during its first boot on this image
  # (26.0, 26.1 and 26.4 in runs 98, 51677889527 and 51696520064). So each version at or above the app's minimum gets
  # three boots: a new device, the same one again (the first boot may have finished its data migration), then a new
  # device of another model. BOOT_BUDGET ends the attempts early enough for the pictures. OLD_VERS overrides the list.
  case "$OLD" in
    18) VERS="18.0 18.1 18.2 18.3.1 18.4 18.5 18.6" ;;
    26) VERS="26.0.1 26.1 26.2 26.3 26.4 26.4.1 26.5 26.6" ;;
    *) VERS="$OLD.0" ;;
  esac
  BOOT_BUDGET="${BOOT_BUDGET:-3600}"; T0=$SECONDS; TRIED=""
  devtype() {  # n: the n-th plain iPhone model known to this Xcode
    bounded 120 xcrun simctl list devicetypes -j | N="$1" python3 -c 'import json,os,sys;n={x["name"]:x["identifier"] for x in json.load(sys.stdin)["devicetypes"]};t=[n[k] for k in ("iPhone 16","iPhone 17","iPhone 15","iPhone 16 Pro") if k in n];print(t[min(int(os.environ["N"]),len(t)-1)] if t else "")'
  }
  boot_stays_up() {  # udid
    simctl boot "$1" 2>&1 | tail -n 3 | tee -a "$OUT/iphone.log"
    SIMCTL_LIMIT=1200 simctl bootstatus "$1" -b 2>&1 | tail -n 4 | tee -a "$OUT/iphone.log"
    sleep 45; [ "$(state "$1")" = Booted ]
  }
  for v in ${OLD_VERS:-$VERS}; do
    ver_ge "$v" "$MIN" || { log "iOS $v is below the app's minimum $MIN: not used"; continue; }
    [ $((SECONDS - T0)) -lt "$BOOT_BUDGET" ] || break
    log "downloading the iOS $v simulator runtime"
    bounded 1800 xcodebuild -downloadPlatform iOS -buildVersion "$v" 2>&1 | grep -v "Downloading iOS" | tail -n 3 | tee -a "$OUT/iphone.log"
    RT="$(bounded 120 xcrun simctl list runtimes -j | V="$v" python3 -c 'import json,os,sys;v=os.environ["V"];r=[x["identifier"] for x in json.load(sys.stdin)["runtimes"] if x.get("isAvailable") and (x["version"]==v or x["version"]+".0"==v or x["version"]==v+".0")];print(r[0] if r else "")')"
    [ -n "$RT" ] || { log "iOS $v: no runtime after the download"; continue; }
    for try in 1 2 3; do
      [ $((SECONDS - T0)) -lt "$BOOT_BUDGET" ] || { log "boot budget of $BOOT_BUDGET s used up"; break; }
      if [ "$try" != 2 ] || [ -z "$UDID" ]; then
        [ -n "$UDID" ] && bounded 120 xcrun simctl delete "$UDID" >/dev/null 2>&1
        UDID="$(bounded 120 xcrun simctl create "iPhone iOS$v CI" "$(devtype $((try/2)))" "$RT")"
        [ -n "$UDID" ] || { log "iOS $v: no device created (try $try)"; continue; }
        no_hw_keyboard "$UDID"
      fi
      TRIED="$TRIED $v#$try"
      if boot_stays_up "$UDID"; then log "iOS $v: booted and still up after 45 s (try $try)"; PREPARED=1; break 2; fi
      log "iOS $v: did not stay up (try $try, state $(state "$UDID")); CoreSimulator log tail:"
      grep -iE "error|fail|crash|shutdown" "$HOME/Library/Logs/CoreSimulator/CoreSimulator.log" 2>/dev/null | grep -v "device identity" | tail -n 15 | cut -c1-300 | tee -a "$OUT/iphone.log"
    done
    [ -n "$UDID" ] && bounded 120 xcrun simctl delete "$UDID" >/dev/null 2>&1
    bounded 300 xcrun simctl runtime delete "$RT" >/dev/null 2>&1
    UDID=""
  done
  [ -n "$UDID" ] || { log "FAIL: no iOS $OLD runtime at or above $MIN stays booted on this image (tried:${TRIED:- none available}); the app was NOT tested on iOS $OLD"; exit 3; }
fi
[ -n "$UDID" ] || { log "no plain iPhone simulator on this image"; exit 2; }
NAME="$(bounded 120 xcrun simctl list devices -j | python3 -c "import json,sys;print(next(x['name'] for xs in json.load(sys.stdin)['devices'].values() for x in xs if x['udid']=='$UDID'))")"
RTV="$(bounded 120 xcrun simctl list devices -j | python3 -c "import json,sys;print(next(k.split('SimRuntime.')[-1] for k,xs in json.load(sys.stdin)['devices'].items() for x in xs if x['udid']=='$UDID'))")"
log "iPhone simulator: $NAME ($RTV)"
[ "$PREPARED" = 1 ] || no_hw_keyboard "$UDID"  # shuts the device down: not again for an old runtime that just came up
simctl boot "$UDID" 2>/dev/null; SIMCTL_LIMIT=600 simctl bootstatus "$UDID" -b >/dev/null
[ "$(state "$UDID")" = Booted ] || { log "simulator is not booted ($(state "$UDID"))"; exit 3; }
log "booted"
soft_keyboard_now "$UDID" 2>&1 | tee -a "$OUT/run.log"
# The keyboard's first-run "Slide to Type" sheet covers the keyboard in the commission shots: mark it seen.
for dom in com.apple.Preferences com.apple.keyboard.preferences; do
  bounded 60 xcrun simctl spawn "$UDID" defaults write "$dom" DidShowContinuousPathIntroduction -bool true >/dev/null 2>&1 || true
done
install_app "$UDID" "$APP" "$BUNDLE"
# First launch after install is slow (white launch screen): warm the app up once, uncaptured.
launch_app "$UDID" "$BUNDLE"; sleep 10; still_running "first launch"
simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1

# Landscape scenes (`-orient landscape`): a headless simulator can't turn an app's interface (the
# Device Hub orientation event turned the display only, so the portrait window sat in the left third of
# a landscape picture; cdaf2c8). The device stays portrait, the app lays its landscape size out on a
# sideways canvas (Tiny Flips DemoLandscapeCanvas) and the capture is turned back here.
grab() {  # file
  for try in 1 2 3; do
    local rc=0
    bounded 120 xcrun simctl io "$UDID" screenshot "$1" >/dev/null 2>&1 || rc=$?
    [ "$rc" = 0 ] && [ -s "$1" ] && return 0
    # A hung capture is not retried: skip this scene and keep the run moving.
    [ "$rc" = 124 ] && { log "TIMEOUT screenshot $(basename "$1"): skipped"; rm -f "$1"; return 1; }
    log "screenshot $(basename "$1") failed (try $try)"; sleep 3
  done
}

scene() {  # name video[:seconds] args...  (seconds = still wait, or film length for video 1; defaults 6 / 10)
  local name="$1" video="${2%%:*}" wait=6 film=10
  case "$2" in *:*) wait="${2#*:}"; film="${2#*:}";; esac
  shift 2
  log "scene $name: $*"
  simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
  local wide=0
  case " $* " in *" -orient landscape "*) wide=1;; esac
  local rec=""
  if [ "$video" = 1 ]; then
    xcrun simctl io "$UDID" recordVideo --codec h264 --force "$OUT/iphone-$name.mp4" >/dev/null 2>&1 &
    rec=$!; sleep 2
  fi
  launch_app "$UDID" "$BUNDLE" "$@" || log "launch failed: $name"
  if [ -n "$rec" ]; then
    sleep "$film"; stop_recorder "$rec"
  else
    sleep "$wait"
  fi
  grab "$OUT/iphone-$name.png"
  still_running "$name"
  [ "$wide" = 1 ] && [ -s "$OUT/iphone-$name.png" ] && sips -r 270 "$OUT/iphone-$name.png" >/dev/null
  # `-shot.home 1`: quit the app and shoot the home screen (the app icon)
  case " $* " in *" -shot.home 1 "*)
    simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1; sleep 4
    grab "$OUT/iphone-$name-home.png";;
  esac
  return 0
}

if [ -n "$SCENES" ] && [ -f "$SCENES" ]; then
  while IFS='|' read -r name video args; do
    case "$name" in ''|'#'*) continue;; esac
    # shellcheck disable=SC2086
    scene "$name" "$video" $args < /dev/null
  done < "$SCENES"
else
  scene app 0
fi
ls -la "$OUT" | grep iphone | tee -a "$OUT/iphone.log"
SHOTS=$(find "$OUT" -maxdepth 1 -name 'iphone-*.png' | wc -l)
# The app's own errors (Logger subsystem = the executable name, AppIDs.logSubsystem) for scenes that render wrong on CI.
# Our own lines first and kept whole (system errors from AVFoundation/CoreVideo used to push them out of the cap).
bounded 120 xcrun simctl spawn "$UDID" log show --last 60m --style compact \
  --predicate "subsystem == \"$(basename "$APP" .app)\"" 2>/dev/null | tail -n 1500 > "$OUT/iphone-app-log.txt" || true
echo "---- system errors in the $(basename "$APP" .app) process (last 300)" >> "$OUT/iphone-app-log.txt"
bounded 120 xcrun simctl spawn "$UDID" log show --last 60m --style compact \
  --predicate "process == \"$(basename "$APP" .app)\" AND messageType == error AND subsystem != \"$(basename "$APP" .app)\"" 2>/dev/null \
  | tail -n 300 >> "$OUT/iphone-app-log.txt" || true
simctl shutdown "$UDID" || true
# a run with no picture at all is a failure (run 98: iOS 26.0 shut down after boot, every launch failed, job green)
[ "$SHOTS" -gt 0 ] || { log "no screenshots: failing"; exit 4; }
finish_run
