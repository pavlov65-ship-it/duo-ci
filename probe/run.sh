#!/bin/bash
set -uo pipefail
HSHA=af905a3a62c81a925dbee3aef971379cb1f7a720   # Hiwoniu/live-photos (MIT): Control = untouched camera pair, BasicCustom = identifier + still-image-time only
mkdir -p out media; OUT="$PWD/out"
T="$1"
UDID=$(xcrun simctl list -j devices available | T="$T" python3 -I -c '
import json,os,re,sys
d=json.load(sys.stdin)["devices"]; t=os.environ["T"]
v=lambda r:tuple(map(int,re.findall(r"\d+",r.split("iOS-")[-1])[:2])) if "iOS-" in r else (0,0)
c=[(v(r),x["name"],x["udid"]) for r,xs in d.items() for x in xs if ("Duo" in x["name"] if t=="duo" else re.fullmatch(r"iPhone \d+",x["name"]))]
b=max(c); print(b[1],b[0],file=sys.stderr); print(b[2])')
for f in Control.mov Control.HEIC BasicCustom.mov BasicCustom.jpg; do
  curl -sfL -o "media/$f" "https://raw.githubusercontent.com/Hiwoniu/live-photos/$HSHA/iOSSpike/LivePhotoSpike/Resources/$f" || echo "no $f"
done
shasum -a 256 media/*
xcrun simctl boot "$UDID"; xcrun simctl bootstatus "$UDID" -b >/dev/null
# our own pairs, made by the app itself (test page, -wall.livelab 1)
BUNDLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' build/TunnelBook.app/Info.plist)"
xcrun simctl install "$UDID" build/TunnelBook.app
xcrun simctl launch "$UDID" "$BUNDLE" -wall.livelab 1 >/dev/null
LAB="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)/Documents/livetest"
for _ in $(seq 60); do [ -f "$LAB/log.txt" ] && break; sleep 4; done
xcrun simctl io "$UDID" screenshot "$OUT/lab.png" >/dev/null 2>&1
cp -R "$LAB" "$OUT/lab"; cat "$OUT/lab/log.txt"; find "$OUT/lab" -name letter.jpg -delete
xcrun simctl terminate "$UDID" "$BUNDLE"
[ "${LAB_ONLY:-}" = 1 ] && exit 0   # the editor of the simulator gives no verdict (run 52084703775)
add() { xcrun simctl addmedia "$UDID" "$@" && sleep 3; }
mkdir -p media/lab; for v in A C E; do for f in "$OUT/lab/$v"/IMG_LIVE.*; do cp "$f" "media/lab/$v.${f##*.}"; done; done
add media/BasicCustom.jpg media/BasicCustom.mov
add media/lab/A.*; add media/lab/C.*; add media/lab/E.*
add media/Control.HEIC media/Control.mov
db() {
python3 -I - "$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data/Media/PhotoData/Photos.sqlite" <<'P' | tee "$OUT/db-$1.txt"
import re,sqlite3,sys
c=sqlite3.connect("file:"+sys.argv[1]+"?mode=ro",uri=True)
for (t,) in c.execute("select name from sqlite_master where type='table'").fetchall():
    cols=[r[1] for r in c.execute(f"pragma table_info({t})")]
    k=[x for x in cols if re.search(r"SETTL|VITAL|WALLPAPER|LIVEPHOTO|VIDEOCP|KINDSUBTYPE|ORIGINALFILENAME",x)]
    if k: print(t,k,c.execute(f"select {','.join(k)} from {t} order by Z_PK desc limit 4").fetchall() if "Z_PK" in cols else "")
P
}
db before
mkdir -p ui; cp probe/Probe.swift ui/
cat > ui/project.yml <<Y
name: P
targets:
  PUI:
    type: bundle.ui-testing
    platform: iOS
    deploymentTarget: "26.0"
    sources: [Probe.swift]
    settings: {base: {PRODUCT_BUNDLE_IDENTIFIER: dev.probe.ui, GENERATE_INFOPLIST_FILE: YES, SWIFT_VERSION: "5.0", CODE_SIGN_IDENTITY: "-", CODE_SIGN_STYLE: Manual}}
schemes:
  PUI: {build: {targets: {PUI: [test]}}, test: {targets: [PUI]}}
Y
(cd ui && xcodegen generate --quiet)
export TEST_RUNNER_SHOTS="$OUT"
xcodebuild -project ui/P.xcodeproj -scheme PUI -destination "id=$UDID" -derivedDataPath dd test > "$OUT/test.log" 2>&1
if [ "$T" = duo ]; then
  export ROOT="$PWD" DUO_UDID="$UDID"; DUO="python3 $ROOT/ci/duo-kit/duo.py"
  for deg in 0 180; do
    $DUO fold $deg; sleep 4
    TEST_RUNNER_POSE=$deg xcodebuild -project ui/P.xcodeproj -scheme PUI -destination "id=$UDID" -derivedDataPath dd test -only-testing:PUI/Probe/test4_coverSheet > "$OUT/test-$deg.log" 2>&1
    $DUO shot --panel both --out "$OUT" --name "pose-$deg"
  done
fi
grep -E "error:|Test Case .*(passed|failed)" "$OUT/test.log" | cut -c1-220 | head -30
db after
ls "$OUT"; exit 0
