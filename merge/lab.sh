#!/bin/bash
# lab.sh APP NAME SECONDS launch-args... : start the test page's lab and keep what it wrote in out/NAME
set -uo pipefail
APP="$1" N="$2" S="$3"; shift 3; mkdir -p out
B="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")"
U=$(xcrun simctl list -j devices available | python3 -I -c '
import json,re,sys
v=lambda r:tuple(map(int,re.findall(r"\d+",r.split("iOS-")[-1])[:2])) if "iOS-" in r else (0,0)
print(max((v(r),x["name"],x["udid"]) for r,xs in json.load(sys.stdin)["devices"].items() for x in xs if re.fullmatch(r"iPhone \d+",x["name"]))[2])')
xcrun simctl boot "$U" 2>/dev/null; xcrun simctl bootstatus "$U" -b >/dev/null
xcrun simctl terminate "$U" "$B" 2>/dev/null; xcrun simctl install "$U" "$APP" || exit 1
L="$(xcrun simctl get_app_container "$U" "$B" data)/Documents/livetest"; rm -rf "$L"
xcrun simctl launch "$U" "$B" "$@" >/dev/null || exit 1
for _ in $(seq $((S/5))); do [ -f "$L/log.txt" ] && break; sleep 5; done
echo "== $N: $*"; cat "$L/log.txt" || { ls "$L"; exit 1; }
mkdir -p "out/$N"; cp -R "$L/." "out/$N/"
