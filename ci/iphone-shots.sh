#!/bin/bash
# Plain iPhone (no hinge) screenshots: boot a regular iPhone simulator, install the app and, for each
# scene, launch it with the scene's arguments and capture the screen; scenes with video=1 also get a
# short screen recording from launch.
# Usage: ci/iphone-shots.sh build/App.app com.example.app out/ [scenes-file]
# Scenes file (from the app folder): one scene per line `name|video 0/1|launch args`.
set -uo pipefail
APP="$1"; BUNDLE="$2"; OUT="${3:-out}"; SCENES="${4:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$OUT"
log() { echo "[$(date +%T)] $*" | tee -a "$OUT/iphone.log"; }

# A current regular iPhone on the newest iOS runtime (no Duo, no Plus/Max: the common size).
UDID="$(xcrun simctl list devices available -j | python3 -c '
import json,re,sys
d=json.load(sys.stdin)["devices"]
def ver(rt):
    m=re.search(r"iOS-(\d+)-(\d+)",rt); return (int(m.group(1)),int(m.group(2))) if m else (0,0)
c=[(ver(rt),("Pro" in x["name"]),x["name"],x["udid"]) for rt,xs in d.items() if "iOS" in rt for x in xs
   if x["name"].startswith("iPhone") and not re.search(r"Duo|Max|Plus|Air|SE|mini|Fold",x["name"])]
c.sort(reverse=True)
print(c[0][3] if c else "")')"
[ -n "$UDID" ] || { log "no plain iPhone simulator on this image"; exit 2; }
NAME="$(xcrun simctl list devices -j | python3 -c "import json,sys;print(next(x['name'] for xs in json.load(sys.stdin)['devices'].values() for x in xs if x['udid']=='$UDID'))")"
log "iPhone simulator: $NAME"
xcrun simctl boot "$UDID" 2>/dev/null; xcrun simctl bootstatus "$UDID" -b >/dev/null
log "booted"
xcrun simctl install "$UDID" "$APP"
# First launch after install is slow (white launch screen): warm the app up once, uncaptured.
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null 2>&1; sleep 10
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1

# Landscape scenes (`-orient landscape`) turn the simulated device itself, with the Device Hub
# orientation event from the vendored duo-kit helper (works on any simulator). Rotating only the app
# (requestGeometryUpdate) left the device portrait: simctl then saved a landscape-sized picture with the
# app's portrait window in its left third and black beside it.
ORIENT_HELPER="$(cd "$ROOT/ci/duo-kit" && python3 -c 'import duo; print(duo.helper())' 2>/dev/null)"
[ -n "$ORIENT_HELPER" ] || log "orientation helper did not build: landscape scenes rotate the app only"
turn() {  # portrait|landscape-left|landscape-right
  [ -n "$ORIENT_HELPER" ] || return 0
  xcrun simctl spawn "$UDID" "$ORIENT_HELPER" orient "$1" >/dev/null 2>&1; sleep 1
  xcrun simctl spawn "$UDID" "$ORIENT_HELPER" orient "$1" >/dev/null 2>&1; sleep 1
}

grab() {  # file
  for try in 1 2 3; do
    xcrun simctl io "$UDID" screenshot "$1" >/dev/null 2>&1 && [ -s "$1" ] && return 0
    log "screenshot $(basename "$1") failed (try $try)"; sleep 3
  done
}

scene() {  # name video args...
  local name="$1" video="$2"; shift 2
  log "scene $name: $*"
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
  local wide=0
  case " $* " in *" -orient landscape "*) wide=1; turn landscape-left;; esac
  local rec=""
  if [ "$video" = 1 ]; then
    xcrun simctl io "$UDID" recordVideo --codec h264 --force "$OUT/iphone-$name.mp4" >/dev/null 2>&1 &
    rec=$!; sleep 2
  fi
  xcrun simctl launch "$UDID" "$BUNDLE" "$@" >/dev/null 2>&1 || log "launch failed"
  if [ -n "$rec" ]; then
    sleep 10; kill -INT "$rec" 2>/dev/null; wait "$rec" 2>/dev/null
  else
    sleep 6
  fi
  grab "$OUT/iphone-$name.png"
  [ "$wide" = 1 ] && turn portrait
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
xcrun simctl shutdown "$UDID" || true
