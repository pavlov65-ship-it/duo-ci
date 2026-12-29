#!/bin/bash
# The app's menu driven by real touches (XCUITest) on a simulator. The app is built by build-sim.sh and installed with
# simctl; the tests (private repo, uitests/<App>/*.swift) are a UI test bundle of their own, wrapped by xcodegen.
# Usage: ci/ui-tests.sh build/App.app com.example.app out/ TARGET   TARGET: ui-iphone | ui-small | ui-max | ui-ipad | ui-duo | ui-folds (Duo, only the folds)
# Classes run as stages, because the script has to reset Photos access, set Reduce Motion or fold the Duo in between.
set -uo pipefail
APP="$1"; BUNDLE="$2"; OUT="${3:-out}"; T="$4"
ONLY=""; [ "$T" != ui-folds ] || { T=ui-duo; ONLY=folds; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; NAME="$(basename "$APP" .app)"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
log() { echo "[$(date +%T)] $*" | tee -a "$OUT/run.log"; }
. "$ROOT/ci/bounded.sh"
. "$ROOT/ci/app-run.sh"
MIN="$(min_os "$APP")"
UDID="$(bounded 120 xcrun simctl list -j | T="$T" MIN="$MIN" python3 -I -c '
import json,os,re,subprocess,sys
d=json.load(sys.stdin); t=os.environ["T"].replace("ui-lost","ui-max")
ver=lambda s:tuple(map(int,re.findall(r"\d+",s.split("iOS-")[-1])[:2])) if "iOS-" in s else (0,0)
low=tuple((list(map(int,os.environ["MIN"].split(".")))+[0])[:2])
devs=[(ver(rt),x["name"],x["udid"]) for rt,xs in d["devices"].items() for x in xs if x.get("isAvailable") and ver(rt)>=low]
new=max([v for v,_,_ in devs],default=(0,0))
def pick(f): return next((u for v,n,u in sorted(devs,reverse=True) if v==new and f(n)),"")
plain=lambda n:n.startswith("iPhone") and not re.search(r"Duo|Max|Plus|Air|SE|mini|Fold|Pro|e$",n)
if t=="ui-ipad": print(pick(lambda n:n.startswith("iPad")))
elif t=="ui-max": print(pick(lambda n:n.endswith("Pro Max")))
elif t=="ui-duo": print(pick(lambda n:"Duo" in n))
elif t=="ui-small":  # the smallest phone this runtime still accepts
    # several runtimes can share a version, and one of them takes only the Duo: try every runtime the app accepts
    rts=sorted([r for r in d["runtimes"] if r.get("isAvailable") and ver(r["identifier"])>=low],key=lambda r:ver(r["identifier"]),reverse=True)
    for r in rts: print("runtime",r["identifier"].split(".")[-1],":",", ".join(x["name"] for x in r.get("supportedDeviceTypes",[]) if x["name"].startswith("iPhone")),file=sys.stderr)
    def make():
        for n in ("iPhone SE (3rd generation)","iPhone 13 mini","iPhone 12 mini","iPhone 17e","iPhone 16e","iPhone 14","iPhone 13","iPhone 12"):
            for r in rts:
                t=next((x["identifier"] for x in r.get("supportedDeviceTypes",[]) if x["name"]==n),None)
                if not t: continue
                c=subprocess.run(["xcrun","simctl","create","Small "+n.split(" (")[0],t,r["identifier"]],capture_output=True,text=True)
                if c.returncode==0: return c.stdout.strip()
                print("create",n,"failed:",c.stderr.strip()[:200],file=sys.stderr)
        return ""
    print(make())
else: print(pick(plain))')"
[ -n "$UDID" ] || { log "FAIL: no simulator for $T"; exit 2; }
log "$T: $(bounded 120 xcrun simctl list devices | grep "$UDID" | sed 's/^ *//')"
DUO="python3 $ROOT/ci/duo-kit/duo.py"; export DUO_UDID="$UDID"
boot() { simctl boot "$UDID" 2>/dev/null; SIMCTL_LIMIT=600 simctl bootstatus "$UDID" -b >/dev/null; }
boot; log booted
if [ "$T" = ui-duo ]; then $DUO orient portrait >/dev/null 2>&1; $DUO fold 0 2>&1 | tee -a "$OUT/run.log"; fi
install_app "$UDID" "$APP" "$BUNDLE"
log "App Group containers: $(bounded 60 xcrun simctl get_app_container "$UDID" "$BUNDLE" groups 2>&1 | sed 's#/Users/.*/data#…#' | tr '\n' ' ')"

W="$ROOT/build/ui"; mkdir -p "$W"
cp "$ROOT/src/uitests/$NAME"/*.swift "$W/" || { log "FAIL: no tests for $NAME"; exit 2; }
cat > "$W/project.yml" <<YML
name: UITests
targets:
  MenuUITests:
    type: bundle.ui-testing
    platform: iOS
    deploymentTarget: "$MIN"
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
  || { log "FAIL: the tests do not compile (source lines hidden, public log)"; grep -E '^[^ ]+:[0-9]+:[0-9]+: error:' "$W/build.log" | sed -E 's#^.*/##' | sort -u | head -n 40; exit 3; }
log "tests built"

export TEST_RUNNER_SHOTS="$OUT" TEST_RUNNER_DEVICE_TAG="${T#ui-}"
FAILED=0
stage() {  # class seconds
  log "stage $1 ${POSE:-}"
  local rc=0 L="$W/${1//\//_}${POSE:-}.log"
  local n0; n0=$(cat "$OUT/results.tsv" 2>/dev/null | wc -l)
  TEST_RUNNER_POSE="${POSE:-}" bounded "$2" "${XB[@]}" test-without-building -only-testing:"MenuUITests/$1" > "$L" 2>&1 || rc=$?
  # the simulator could not even stop the app of the stage before: not one check ran, so once more (written in the log).
  # A stage with any result, good or bad, is never repeated.
  if [ "$rc" != 0 ] && [ "$(cat "$OUT/results.tsv" 2>/dev/null | wc -l)" = "$n0" ] && grep -q "Failed to terminate $BUNDLE" "$L"; then
    log "stage $1 ${POSE:-}: simulator stuck before the first check, REPEATED once"; cp "$L" "$L.first"; sleep 30; rc=0
    TEST_RUNNER_POSE="${POSE:-}" bounded "$2" "${XB[@]}" test-without-building -only-testing:"MenuUITests/$1" > "$L" 2>&1 || rc=$?
  fi
  grep -E "^Test Case .*(passed|failed|skipped)" "$L" | sed -E "s/^Test Case '-\[MenuUITests\.//; s/\]'//" | tee -a "$OUT/run.log"
  [ "$rc" = 0 ] || { FAILED=$((FAILED+1)); log "stage $1 exit $rc"; grep -E "error:|Failed to|Restarting" "$L" | sed -E 's#^.*/([A-Za-z]+\.swift)#\1#' | cut -c1-220 | head -n 30 | tee -a "$OUT/run.log"; }
  # a stage that ran no test at all proves nothing
  grep -q "^Test Case .*passed" "$L" || log "stage $1: NO test passed"
}
photos() { simctl privacy "$UDID" "$1" photos-add "$BUNDLE" >/dev/null 2>&1; simctl privacy "$UDID" "$1" photos "$BUNDLE" >/dev/null 2>&1; }
library() {
  python3 -I -c '
import sqlite3,sys
c=sqlite3.connect("file:"+sys.argv[1]+"?mode=ro",uri=True)
t,l=c.execute("select count(*), sum(case when ZKINDSUBTYPE=2 then 1 else 0 end) from ZASSET where ZTRASHEDSTATE=0").fetchone()
print(f"photos library: {t} assets, {l or 0} Live Photos")' "$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data/Media/PhotoData/Photos.sqlite" 2>&1 | tail -n 1 | tee -a "$OUT/run.log"
}

library
log "text size of this simulator: $(simctl ui "$UDID" content_size 2>/dev/null)"
if grep -q "class W_Shots" "$W"/*.swift; then  # pictures only, branch widget9-shots
  photos grant
  if [ "$T" = ui-duo ]; then
    ( while :; do for w in "$OUT"/*.want; do [ -e "$w" ] || continue; n="$(basename "$w" .want)"; $DUO shot --name "$n" --out "$OUT" >/dev/null 2>&1; rm -f "$w"; done
      for a in "$OUT"/*.ask; do [ -e "$a" ] || continue; c="$(cat "$a")"; r="?"
        case "$c" in "fold "*) log "$c"; $DUO fold "${c#fold }" >/dev/null 2>&1; r="$?";; esac
        rm -f "$a"; echo "$r" > "${a%.ask}.tmp"; mv "${a%.ask}.tmp" "${a%.ask}.answer"; done
      sleep 0.3; done ) & WATCH=$!
  fi
  stage W_Shots 3000
  bounded 180 xcrun simctl spawn "$UDID" log show --last 25m --style compact --predicate 'eventMessage CONTAINS[c] "too large" OR eventMessage CONTAINS[c] "archival failed"' 2>/dev/null | grep -i "widget\|image" | cut -c1-260 | tail -n 25 | while read -r l; do log "SYS $l"; done || true
elif [ "$T" = ui-lost ]; then
  # one test, many times: was the app lost by itself or did the simulator go down (2026-12-25, once at the largest text)?
  photos grant
  for i in 1 2 3 4 5 6 7 8 9 10; do
    [ $((i % 3)) != 1 ] || POSE=r$i stage D_Menu/test11_landscape 400
    POSE=r$i stage D_Menu/test12_largestText 400
    log "after $i: $(uptime | sed 's/.*load/load/'), $(memory_pressure -Q 2>/dev/null | tail -n 1), swap $(sysctl -n vm.swapusage 2>/dev/null | awk '{print $6}')"
  done
elif [ "$T" = ui-duo ]; then
  # pictures of the lit panel on request of the tests (they write NAME.want and wait until it is gone)
  ( while :; do for w in "$OUT"/*.want; do [ -e "$w" ] || continue; n="$(basename "$w" .want)"; $DUO shot --name "$n" --out "$OUT" >/dev/null 2>&1; rm -f "$w"; done
    # and what else a test asks for (NAME.ask -> NAME.answer): a fold, or the number of items in Photos
    for a in "$OUT"/*.ask; do [ -e "$a" ] || continue; c="$(cat "$a")"; r="?"
      case "$c" in "fold "*) log "$c"; $DUO fold "${c#fold }" >/dev/null 2>&1; r="$?";; photos) r="$(library | sed -nE 's/.*library: ([0-9]+) assets.*/\1/p')";; esac
      rm -f "$a"; echo "$r" > "${a%.ask}.tmp"; mv "${a%.ask}.tmp" "${a%.ask}.answer"; done
    sleep 0.3; done ) & WATCH=$!
  [ -n "$ONLY" ] || { POSE=""; stage A_FirstLaunch 300; }
  photos grant
  [ -n "$ONLY" ] || POSE=cover stage G_Duo 3600
  MOTION=""; [ -n "$ONLY" ] || ! grep -q "class I_DuoReduceMotion" "$W"/*.swift || MOTION=1
  [ -z "$MOTION" ] || POSE=motion-off stage I_DuoReduceMotion 400
  ! grep -q "class H_DuoFolds" "$W"/*.swift || { $DUO fold 0 2>&1 | tee -a "$OUT/run.log"; sleep 4; POSE="" stage H_DuoFolds 2600; }
  if [ -z "$ONLY" ]; then
    $DUO fold 180 2>&1 | tee -a "$OUT/run.log"; sleep 4; POSE=inner stage G_Duo 3600
    $DUO orient landscape-left 2>&1 | tee -a "$OUT/run.log"; $DUO fold 90 2>&1 | tee -a "$OUT/run.log"; sleep 4; POSE=desk stage G_Duo 1100
    if [ -n "$MOTION" ]; then
      $DUO orient portrait >/dev/null 2>&1; $DUO fold 0 2>&1 | tee -a "$OUT/run.log"
      simctl spawn "$UDID" defaults write com.apple.Accessibility ReduceMotionEnabled -bool true
      simctl shutdown "$UDID"; boot; log "rebooted, Reduce Motion on"
      $DUO orient portrait >/dev/null 2>&1; $DUO fold 0 2>&1 | tee -a "$OUT/run.log"; sleep 4
      POSE=motion-on stage I_DuoReduceMotion 500
    fi
  fi
else
  stage A_FirstLaunch 300
  if [ "$T" = ui-iphone ]; then
    photos reset; stage B_PhotosDenied 900
    photos reset; stage C_PhotosAllowed 600
  fi
  photos grant; library
  stage D_Menu 7200
  # the app was lost once at the largest text on a Pro Max (2026-12-25): once more on its own
  [ "$T" != ui-max ] || stage D_Menu/test12_largestText 400
  library
  if [ "$T" = ui-iphone ]; then
    # the widget's letters are measured in the picture at the largest ordinary text size (they once grew with it, 2026-12-28)
    SIZE0="$(simctl ui "$UDID" content_size 2>/dev/null)"; log "text size: $SIZE0"
    simctl ui "$UDID" content_size extra-extra-extra-large; log "text size now: $(simctl ui "$UDID" content_size 2>/dev/null)"
    stage F_Widget 1200
    simctl ui "$UDID" content_size "${SIZE0:-large}"
    G="$(bounded 60 xcrun simctl get_app_container "$UDID" "$BUNDLE" groups 2>/dev/null | awk '{print $2}' | head -n 1)"
    [ -n "$G" ] && log "App Group says: $(plutil -p "$G"/Library/Preferences/*.plist 2>/dev/null | grep widget)"
    simctl spawn "$UDID" defaults write com.apple.Accessibility ReduceMotionEnabled -bool true
    simctl shutdown "$UDID"; boot
    stage E_ReduceMotion 900
  fi
fi
library
[ -z "${WATCH:-}" ] || kill "$WATCH" 2>/dev/null
# crash reports: only the reason and the frames of the crashed thread (public artifact)
sleep 20
for c in "$HOME/Library/Logs/DiagnosticReports/$NAME"*.ips; do [ -e "$c" ] || continue
  python3 -I -c '
import json,sys
b=json.loads(open(sys.argv[1]).read().split("\n",1)[1]); im=[i.get("name","?") for i in b.get("usedImages",[])]
print("CRASH",b.get("captureTime"),json.dumps(b.get("exception")),json.dumps(b.get("termination"))[:300],json.dumps(b.get("asi"))[:600])
t=next((t for t in b["threads"] if t.get("triggered")),b["threads"][0]); fr=b.get("lastExceptionBacktrace",[])[:25]+t["frames"][:30]
for f in fr: print("  ",im[f["imageIndex"]],f.get("symbol","?")[:110])' "$c" 2>&1 | tee -a "$OUT/crashes-tree.txt"
done
# every report by name (a dead SpringBoard or backboardd takes the app with it), and how the system says our process ended
ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | sed 's/^/report: /' | tail -n 60 | tee -a "$OUT/run.log"
bounded 180 xcrun simctl spawn "$UDID" log show --last 100m --style compact --predicate "eventMessage CONTAINS '$BUNDLE' AND (eventMessage CONTAINS[c] 'exited' OR eventMessage CONTAINS[c] 'jetsam' OR eventMessage CONTAINS[c] 'termination reason' OR eventMessage CONTAINS[c] 'watchdog')" 2>/dev/null | cut -c1-300 | tail -n 200 > "$OUT/exits-tree.txt"
bounded 180 xcrun simctl spawn "$UDID" log show --last 100m --style compact --predicate "process == '$NAME' AND category == 'wall'" 2>/dev/null | cut -c1-300 | tail -n 300 > "$OUT/app-tree.txt"
cp "$W"/[A-Z]_*.log "$OUT/" 2>/dev/null
echo "---- results"; cat "$OUT/results.tsv" 2>/dev/null
P=$(grep -c "PASS" "$OUT/results.tsv" 2>/dev/null); F=$(grep -c "FAIL" "$OUT/results.tsv" 2>/dev/null)
log "checks: $P passed, $F failed; stages failed: $FAILED"
simctl shutdown "$UDID" || true
[ "${P:-0}" -gt 0 ] && [ "${F:-0}" = 0 ] && [ "$FAILED" = 0 ]
