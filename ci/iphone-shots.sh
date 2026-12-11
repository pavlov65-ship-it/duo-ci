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

# A current regular iPhone on the newest iOS runtime (no Duo, no Plus/Max: the common size).
# SIM=iphone-iosNN (iphone-ios26, iphone-ios18): the same on an older iOS NN.x runtime, the oldest one Xcode can
# download (minimum-OS check; downloaded if the image lacks it). 2026-12: Xcode 27.1 offers no 18.x at all.
# SIM=ipad: an iPad on the newest runtime (an iPhone-only app runs there in compatibility mode, as App Review does).
pick_sim() {
  bounded 120 xcrun simctl list devices available -j | SIM="${SIM:-iphone}" python3 -c '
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
    m=re.fullmatch(r"iphone-ios(\d+)",sim)
    if m: c=[e for e in c if e[0][0]==int(m.group(1))]
c.sort(reverse=True)
print(c[0][3] if c else "")'
}
UDID="$(pick_sim)"
OLD=""; case "${SIM:-}" in iphone-ios[0-9]*) OLD="${SIM#iphone-ios}";; esac
if [ -z "$UDID" ] && [ -n "$OLD" ]; then
  log "no iOS $OLD simulator: runtimes on this image:"; bounded 120 xcrun simctl list runtimes | tee -a "$OUT/iphone.log"
  # Xcode only offers some NN.x builds: try the OLDEST first (closest to the minimum OS), stop at the first that installs.
  case "$OLD" in
    18) VERS="18.0 18.1 18.2 18.3.1 18.4 18.5 18.6" ;;
    26) VERS="26.0 26.0.1 26.1 26.2 26.3 26.4 26.5 26.6" ;;
    *) VERS="$OLD.0" ;;
  esac
  for v in $VERS; do
    log "downloading the iOS $v simulator runtime"
    bounded 1800 xcodebuild -downloadPlatform iOS -buildVersion "$v" 2>&1 | tail -n 3 | tee -a "$OUT/iphone.log"
    bounded 120 xcrun simctl list runtimes | grep -q "^iOS $OLD\." && break
  done
  RT="$(bounded 120 xcrun simctl list runtimes -j | OLD="$OLD" python3 -c 'import json,os,sys;r=[x["identifier"] for x in json.load(sys.stdin)["runtimes"] if x.get("isAvailable") and x["version"].startswith(os.environ["OLD"]+".")];print(r[0] if r else "")')"
  DT="$(bounded 120 xcrun simctl list devicetypes -j | python3 -c 'import json,sys;n={x["name"]:x["identifier"] for x in json.load(sys.stdin)["devicetypes"]};t=[n[k] for k in ("iPhone 16","iPhone 17","iPhone 16 Pro","iPhone 15") if k in n];print(t[0] if t else "")')"
  if [ -n "$RT" ] && [ -n "$DT" ]; then
    bounded 120 xcrun simctl create "iPhone iOS$OLD CI" "$DT" "$RT" >/dev/null
    # the oldest NN.x runtime: pick_sim takes the newest NN.x device, so use the one just made
    UDID="$(bounded 120 xcrun simctl list devices available -j | python3 -c 'import json,sys;print(next((x["udid"] for xs in json.load(sys.stdin)["devices"].values() for x in xs if x["name"].startswith("iPhone iOS") and x["name"].endswith(" CI")),""))')"
  fi
fi
[ -n "$UDID" ] || { log "no plain iPhone simulator on this image"; exit 2; }
NAME="$(bounded 120 xcrun simctl list devices -j | python3 -c "import json,sys;print(next(x['name'] for xs in json.load(sys.stdin)['devices'].values() for x in xs if x['udid']=='$UDID'))")"
RTV="$(bounded 120 xcrun simctl list devices -j | python3 -c "import json,sys;print(next(k.split('SimRuntime.')[-1] for k,xs in json.load(sys.stdin)['devices'].items() for x in xs if x['udid']=='$UDID'))")"
log "iPhone simulator: $NAME ($RTV)"
. "$ROOT/ci/soft-keyboard.sh"; no_hw_keyboard "$UDID"
simctl boot "$UDID" 2>/dev/null; SIMCTL_LIMIT=600 simctl bootstatus "$UDID" -b >/dev/null
log "booted"
soft_keyboard_now "$UDID" 2>&1 | tee -a "$OUT/run.log"
# The keyboard's first-run "Slide to Type" sheet covers the keyboard in the commission shots: mark it seen.
for dom in com.apple.Preferences com.apple.keyboard.preferences; do
  bounded 60 xcrun simctl spawn "$UDID" defaults write "$dom" DidShowContinuousPathIntroduction -bool true >/dev/null 2>&1 || true
done
SIMCTL_LIMIT=300 simctl install "$UDID" "$APP"
# First launch after install is slow (white launch screen): warm the app up once, uncaptured.
simctl launch "$UDID" "$BUNDLE" >/dev/null; sleep 10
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
  simctl launch "$UDID" "$BUNDLE" "$@" >/dev/null || log "launch failed: $name"
  if [ -n "$rec" ]; then
    sleep "$film"; stop_recorder "$rec"
  else
    sleep "$wait"
  fi
  grab "$OUT/iphone-$name.png"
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
# The app's own errors (Logger subsystem = the executable name, AppIDs.logSubsystem) for scenes that render wrong on CI.
# Our own lines first and kept whole (system errors from AVFoundation/CoreVideo used to push them out of the cap).
bounded 120 xcrun simctl spawn "$UDID" log show --last 60m --style compact \
  --predicate "subsystem == \"$(basename "$APP" .app)\"" 2>/dev/null | tail -n 1500 > "$OUT/iphone-app-log.txt" || true
echo "---- system errors in the $(basename "$APP" .app) process (last 300)" >> "$OUT/iphone-app-log.txt"
bounded 120 xcrun simctl spawn "$UDID" log show --last 60m --style compact \
  --predicate "process == \"$(basename "$APP" .app)\" AND messageType == error AND subsystem != \"$(basename "$APP" .app)\"" 2>/dev/null \
  | tail -n 300 >> "$OUT/iphone-app-log.txt" || true
simctl shutdown "$UDID" || true
