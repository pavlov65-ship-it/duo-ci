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
compile_failed() { echo "compile failed (source lines hidden, public log):" >&2; grep -E '^[^ ]+:[0-9]+:[0-9]+: error:' "$ROOT/build/compile.log" | sed -E 's#^.*/##' | head -n 60 >&2; exit 1; }
# App sources: app/<Name>/*.swift plus Shared/*.swift (also compiled into the widget extension).
# Subfolders such as Prototypes/ are never compiled (LivingScenes/ is, see below).
SOURCES=("$SRC"/*.swift)
if [ -d "$SRC/Shared" ]; then SOURCES+=("$SRC"/Shared/*.swift); fi
# App-only subsystems that live in their own folder (LivingScenes/ = real-footage scenes).
for sub in LivingScenes; do if [ -d "$SRC/$sub" ]; then SOURCES+=("$SRC/$sub"/*.swift); fi; done
xcrun -sdk iphonesimulator swiftc -parse-as-library -O \
  -target "arm64-apple-ios$MIN-simulator" -sdk "$SDK" \
  "${SOURCES[@]}" -o "$OUT/$NAME" > "$ROOT/build/compile.log" 2>&1 \
  || compile_failed
cp "$SRC/Info.plist" "$OUT/Info.plist"
# Bundle resources (rendered art, sounds) sit flat in the app bundle root.
if [ -d "$SRC/Resources" ]; then cp -R "$SRC/Resources/." "$OUT/"; fi
# Widget art also lives in the app (the in-app widget guide draws the same faces).
if [ -d "$SRC/Widgets/Resources" ]; then cp -R "$SRC/Widgets/Resources/." "$OUT/"; fi
# Simulator only: the local StoreKit configuration, read by the paywall in -demo runs (never archived).
if [ -f "$SRC/StoreKit/$NAME.storekit" ]; then cp "$SRC/StoreKit/$NAME.storekit" "$OUT/"; fi
# Widget extension (app/<Name>/Widgets): its own executable in PlugIns/<Name>Widgets.appex.
if [ -f "$SRC/Widgets/Info.plist" ]; then
  WEXE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$SRC/Widgets/Info.plist")"
  APPEX="$OUT/PlugIns/$WEXE.appex"
  mkdir -p "$APPEX"
  WSOURCES=("$SRC"/Widgets/*.swift)
  if [ -d "$SRC/Shared" ]; then WSOURCES+=("$SRC"/Shared/*.swift); fi
  xcrun -sdk iphonesimulator swiftc -parse-as-library -O -application-extension \
    -target "arm64-apple-ios$MIN-simulator" -sdk "$SDK" \
    "${WSOURCES[@]}" -o "$APPEX/$WEXE" > "$ROOT/build/compile.log" 2>&1 \
    || compile_failed
  cp "$SRC/Widgets/Info.plist" "$APPEX/Info.plist"
  cp -R "$SRC/Widgets/Resources/." "$APPEX/"
  for f in $(/usr/libexec/PlistBuddy -c 'Print :UIAppFonts' "$SRC/Widgets/Info.plist" | grep -o '[A-Za-z0-9_-]*\.ttf'); do cp "$SRC/Resources/$f" "$APPEX/"; done
  if [ -f "$SRC/Widgets/PrivacyInfo.xcprivacy" ]; then cp "$SRC/Widgets/PrivacyInfo.xcprivacy" "$APPEX/"; fi
  if [ -f "$SRC/Widgets/widgets.entitlements" ]; then codesign -f -s - --entitlements "$SRC/Widgets/widgets.entitlements" "$APPEX"; else codesign -f -s - "$APPEX"; fi
  echo "widget extension $WEXE.appex built"
fi
if [ -f "$SRC/$NAME.entitlements" ]; then codesign -f -s - --entitlements "$SRC/$NAME.entitlements" "$OUT"; else codesign -f -s - "$OUT"; fi
echo "built $OUT ($(du -sh "$OUT" | cut -f1))"
