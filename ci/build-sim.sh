#!/bin/bash
# Build app/<Name> (the private app source, checked out at CI time) for the iOS 27.1 simulator with plain swiftc (no Xcode project needed).
# Usage: ci/build-sim.sh DuoProbe  -> build/DuoProbe.app
set -euo pipefail
NAME="${1:-DuoProbe}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/app/$NAME"
OUT="$ROOT/build/$NAME.app"
SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"
echo "SDK: $SDK ($(xcrun --sdk iphonesimulator --show-sdk-version))"
# The fold APIs exist only in the 27.1+ SDK; fail early with a clear message otherwise.
grep -rlq --include='*.swiftinterface' onHingeChange "$SDK/System/Library/Frameworks/SwiftUICore.framework" "$SDK/System/Library/Frameworks/SwiftUI.framework" \
  || { echo "this SDK has no onHingeChange: need Xcode 27.1+" >&2; exit 1; }
MIN="$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$SRC/Info.plist" 2>/dev/null || echo 27.1)"
echo "deployment target iOS $MIN"
rm -rf "$OUT"; mkdir -p "$OUT" "$ROOT/build"
xcrun -sdk iphonesimulator swiftc -parse-as-library -O \
  -target "arm64-apple-ios$MIN-simulator" -sdk "$SDK" \
  "$SRC"/*.swift -o "$OUT/$NAME" > "$ROOT/build/compile.log" 2>&1 \
  || { echo "compile failed (source lines hidden, public log):" >&2; grep -E '^[^ ]+:[0-9]+:[0-9]+: error:' "$ROOT/build/compile.log" | sed -E 's#^.*/##' | head -n 60 >&2; exit 1; }
cp "$SRC/Info.plist" "$OUT/Info.plist"
# Bundle resources (rendered art, sounds) sit flat in the app bundle root.
if [ -d "$SRC/Resources" ]; then cp -R "$SRC/Resources/." "$OUT/"; fi
codesign -f -s - "$OUT"
echo "built $OUT ($(du -sh "$OUT" | cut -f1))"
