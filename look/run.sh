#!/bin/bash
# Xcode simulator build of the app (plain swiftc writes no Shortcuts metadata), shots of the new texts, the Shortcuts action
set -uo pipefail
T="$1"; export APP=TunnelBook RUNNER_TEMP="${RUNNER_TEMP:-/tmp}"
mkdir -p out; OUT="$PWD/out"
# the archive script's own target reading and source picking, without its last line (the command dispatch)
sed '/^case "\${1/,$d' ci/archive-upload.sh > ci/.lib.sh; . ci/.lib.sh; set +e
rm -rf "$BUILD"; mkdir -p "$BUILD/src" "$BUILD/res" "$BUILD/gen"
load_target
stage_swift "$BUILD/src" < <(pick ""; pick "Shared/"; pick "LivingScenes/")
copy_res "$BASE/Resources" "$BUILD/res" filter; copy_res "$BASE/Widgets/Resources" "$BUILD/res" filter
copy_res "$SRC/Resources" "$BUILD/res"; copy_res "$SRC/Widgets/Resources" "$BUILD/res"
cp "$SRC/Info.plist" "$BUILD/gen/Info.plist"
for k in CFBundleSupportedPlatforms DTPlatformName MinimumOSVersion; do $PB -c "Delete :$k" "$BUILD/gen/Info.plist" 2>/dev/null; done
cat > "$BUILD/project.yml" <<Y
name: L
targets:
  TunnelBook:
    type: application
    platform: iOS
    deploymentTarget: "26.4"
    sources: [src, {path: "$SRC/Assets.xcassets"}]
    postBuildScripts: [{name: Res, basedOnDependencyAnalysis: false, script: 'cp -R "$BUILD/res/." "\$TARGET_BUILD_DIR/\$UNLOCALIZED_RESOURCES_FOLDER_PATH/"'}]
    settings: {base: {PRODUCT_BUNDLE_IDENTIFIER: $BUNDLE, INFOPLIST_FILE: gen/Info.plist, GENERATE_INFOPLIST_FILE: NO, TARGETED_DEVICE_FAMILY: "1", SWIFT_VERSION: "5.0", SWIFT_ACTIVE_COMPILATION_CONDITIONS: "${DEFINES[*]:-}", ENABLE_USER_SCRIPT_SANDBOXING: NO, CODE_SIGN_IDENTITY: "-", CODE_SIGN_STYLE: Manual}}
  PUI:
    type: bundle.ui-testing
    platform: iOS
    deploymentTarget: "26.0"
    sources: [{path: "$ROOT/look/Look.swift"}]
    settings: {base: {PRODUCT_BUNDLE_IDENTIFIER: dev.probe.ui, GENERATE_INFOPLIST_FILE: YES, SWIFT_VERSION: "5.0", CODE_SIGN_IDENTITY: "-", CODE_SIGN_STYLE: Manual}}
schemes:
  TunnelBook: {build: {targets: {TunnelBook: all}}}
  PUI: {build: {targets: {PUI: [test]}}, test: {targets: [PUI]}}
Y
(cd "$BUILD" && xcodegen generate --quiet)
UDID=$(xcrun simctl list -j devices available | T="$T" python3 -I -c '
import json,os,re,sys
d=json.load(sys.stdin)["devices"]; t=os.environ["T"]
v=lambda r:tuple(map(int,re.findall(r"\d+",r.split("iOS-")[-1])[:2])) if "iOS-" in r else (0,0)
b=max((v(r),x["name"],x["udid"]) for r,xs in d.items() for x in xs if ("Duo" in x["name"] if t=="duo" else re.fullmatch(r"iPhone \d+",x["name"])))
print(b[1],b[0],file=sys.stderr); print(b[2])')
xcrun simctl boot "$UDID"; xcrun simctl bootstatus "$UDID" -b >/dev/null
xcodebuild -project "$BUILD/L.xcodeproj" -scheme TunnelBook -configuration Release -destination "id=$UDID" -derivedDataPath dd build > "$BUILD/b.log" 2>&1 \
  || { grep -E 'error:' "$BUILD/b.log" | sed 's|.*/||' | sort -u | cut -c1-200 | head -20; exit 1; }
A="dd/Build/Products/Release-iphonesimulator/TunnelBook.app"
python3 -I - "$A/Metadata.appintents/extract.actionsdata" <<'P' | tee "$OUT/intents.txt"
import json,sys
d=json.load(open(sys.argv[1]))
for k,a in d["actions"].items(): print("action",k,a.get("title",{}).get("key"),"params",[p.get("name") for p in a.get("parameters",[])],"out",json.dumps(a.get("outputType"))[:120])
for e in d.get("enums",[]): print("enum",e.get("identifier"),[c.get("identifier") for c in e.get("cases",[])])
P
xcrun simctl install "$UDID" "$A"
xcrun simctl privacy "$UDID" grant photos-add "$BUNDLE"
if [ "$T" = duo ]; then export ROOT="$PWD" DUO_UDID="$UDID"; DUO="python3 $PWD/ci/duo-kit/duo.py"; fi
shot() { # name, launch flags...
  local n="$1"; shift
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null; xcrun simctl launch "$UDID" "$BUNDLE" "$@" >/dev/null; sleep 12
  if [ "$T" = duo ]; then $DUO shot --panel both --out "$OUT" --name "$n"; else xcrun simctl io "$UDID" screenshot "$OUT/$n.png" >/dev/null 2>&1; fi
}
for deg in $([ "$T" = duo ] && echo 180 0 || echo x); do
  [ "$deg" = x ] || { $DUO fold "$deg"; sleep 4; }
  shot "preview-$deg" -wall.scene bloom -wall.livepreview 1
  shot "steps-$deg" -wall.scene bloom -wall.settings 6
done
[ "$T" = duo ] && { $DUO fold 180; sleep 4; }
export TEST_RUNNER_SHOTS="$OUT" TEST_RUNNER_APPID="$BUNDLE" TEST_RUNNER_DUO="$([ "$T" = duo ] && echo 1 || echo 0)"
xcodebuild -project "$BUILD/L.xcodeproj" -scheme PUI -destination "id=$UDID" -derivedDataPath dd test > "$OUT/test.log" 2>&1
grep -E "error:|Test Case .*(passed|failed)" "$OUT/test.log" | sed 's|.*/||' | cut -c1-220 | head -30
ls "$OUT"; exit 0
