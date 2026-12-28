#!/bin/bash
# The Duo's final takes: a UI test (private repo, branch takes8-*, uitests/<App>/Takes.swift) buys the pack in StoreKit's local
# store, opens the scenes and asks this script to fold, to turn and to record the inner display.
# Usage: ci/takes/takes-ui.sh build/App.app com.example.app out/
set -uo pipefail
APP="$1"; BUNDLE="$2"; mkdir -p "$3"; OUT="$(cd "$3" && pwd)"; exec 3>&1
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; NAME="$(basename "$APP" .app)"; DUO="python3 $ROOT/ci/duo-kit/duo.py"
log() { echo "[$(date +%T)] $*" | tee -a "$OUT/run.log"; }
. "$ROOT/ci/bounded.sh"; . "$ROOT/ci/app-run.sh"
UDID="$(bounded 120 xcrun simctl list devices available -j | python3 -c '
import json,sys
d=json.load(sys.stdin)["devices"]
c=[(rt,x["udid"]) for rt,xs in d.items() for x in xs if "Duo" in x["name"] and "iOS-27-1" in rt]
print(sorted(c)[0][1] if c else "")')"
[ -n "$UDID" ] || { log "no Duo simulator"; exit 2; }
export DUO_UDID="$UDID"
sudo mdutil -a -i off >/dev/null 2>&1   # no indexing on this throw-away machine while filming
simctl boot "$UDID" 2>/dev/null; SIMCTL_LIMIT=600 simctl bootstatus "$UDID" -b >/dev/null; log booted
$DUO orient portrait >/dev/null 2>&1; $DUO fold 180 2>&1 | tee -a "$OUT/run.log"
install_app "$UDID" "$APP" "$BUNDLE"
W="$ROOT/build/ui"; mkdir -p "$W"; cp "$ROOT/src/uitests/$NAME"/*.swift "$W/"
cat > "$W/project.yml" <<YML
name: UITests
targets:
  MenuUITests:
    type: bundle.ui-testing
    platform: iOS
    deploymentTarget: "$(min_os "$APP")"
    sources: [{path: ., includes: ["*.swift"]}]
    settings: {base: {PRODUCT_BUNDLE_IDENTIFIER: $BUNDLE.uitests, GENERATE_INFOPLIST_FILE: YES, SWIFT_VERSION: "5.0", CODE_SIGN_IDENTITY: "-", CODE_SIGN_STYLE: Manual}}
schemes:
  MenuUITests:
    build: {targets: {MenuUITests: [test]}}
    test: {targets: [MenuUITests]}
YML
(cd "$W" && xcodegen generate --quiet) || { log "FAIL: xcodegen"; exit 2; }
XB=(xcodebuild -project "$W/UITests.xcodeproj" -scheme MenuUITests -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath "$W/dd")
bounded 900 "${XB[@]}" build-for-testing > "$W/build.log" 2>&1 \
  || { log "FAIL: the tests do not compile"; grep -E '^[^ ]+:[0-9]+:[0-9]+: error:' "$W/build.log" | sed -E 's#^.*/##' | sort -u | head -n 20; exit 3; }
log "tests built"
load() { sysctl -n vm.loadavg | awk '{print $2}'; }
quiet() { local i=0; while [ "$i" -lt "$1" ] && awk "BEGIN{exit !($(load)>2.5)}"; do sleep 10; i=$((i+1)); done; log "load $(load) after $((i*10)) s"; }
quiet 30
top -l 2 -o cpu -n 14 -stats pid,command,cpu 2>/dev/null | tail -n 14 | tee -a "$OUT/run.log"
port() { $DUO panels | awk '$1=="inner"{print $2}'; }
rec() {
  : > "$OUT/rec.txt"
  xcrun simctl io "$UDID" recordVideo --codec=hevc --force --display="$(port)" "$OUT/$1.mov" >/dev/null 2>"$OUT/rec.txt" & R=$!
  local i=0; until grep -q "Recording started" "$OUT/rec.txt" || [ "$i" -gt 60 ]; do sleep 0.5; i=$((i+1)); done
}
( R=""; while :; do for a in "$OUT"/*.ask; do [ -e "$a" ] || continue; c="$(cat "$a")"; r=0; log "ask: $c"
    case "$c" in
      "fold "*) $DUO fold "${c#fold }" >/dev/null 2>&1; r=$?;;
      "orient "*) $DUO orient "${c#orient }" >/dev/null 2>&1; r=$?;;
      quiet) quiet 6;;
      "rec "*) rec "${c#rec }";;
      "stop "*) stop_recorder "$R"; n="${c#stop }"; log "$n: load $(load), $(stat -f %z "$OUT/$n.mov" 2>/dev/null) bytes; app: $(cat "$OUT/take.go.log" 2>/dev/null)"; rm -f "$OUT/take.go.log"
                $DUO shot --out "$OUT" --name "$n-end" --panel inner >/dev/null 2>&1;;
    esac
    rm -f "$a"; echo "$r" > "${a%.ask}.tmp"; mv "${a%.ask}.tmp" "${a%.ask}.answer"; done
    for w in "$OUT"/*.want; do [ -e "$w" ] || continue; $DUO shot --name "$(basename "$w" .want)" --out "$OUT" >/dev/null 2>&1; rm -f "$w"; done
    sleep 0.3; done ) & WATCH=$!
export TEST_RUNNER_SHOTS="$OUT" TEST_RUNNER_DEVICE_TAG=duo
bounded 3000 "${XB[@]}" test-without-building -only-testing:MenuUITests/T_Takes > "$W/T_Takes.log" 2>&1; rc=$?
kill "$WATCH" 2>/dev/null
grep -E "^Test Case .*(passed|failed)|error:" "$W/T_Takes.log" | sed -E 's#^.*/([A-Za-z]+\.swift)#\1#' | cut -c1-220 | head -n 20 | tee -a "$OUT/run.log"
cat "$OUT/results.tsv" 2>/dev/null; rm -f "$OUT"/take.go*; log "tests exit $rc"
exit "$rc"
