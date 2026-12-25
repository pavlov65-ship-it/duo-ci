#!/bin/bash
# Build app/<Name> (the private app source, checked out at CI time) for the iOS 27.1 simulator with plain swiftc (no Xcode project needed).
# Usage: ci/build-sim.sh DuoProbe  -> build/DuoProbe.app
#
# App targets that share code: app/<Name>/target.conf (optional) names a shared app folder and how this
# target differs from it (Tunnel Book = TinyFlips code with -D TUNNEL_BOOK, minus the watch files):
#   shared TinyFlips                 compile app/TinyFlips's sources and resources too
#   define TUNNEL_BOOK               swiftc -D flags (app and widget extension)
#   exclude App.swift Watch*.swift   shared files left out (paths relative to the shared folder, globs)
#   exclude-resources b4_*           shared resources left out (file-name globs)
# A file in app/<Name> with the same relative path as a shared one replaces it.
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

BASE=""; DEFINES=(); EXCL=(); REXCL=()
if [ -f "$SRC/target.conf" ]; then
  while read -r -a w; do
    [ "${#w[@]}" -eq 0 ] && continue
    case "${w[0]}" in
      '#'*) ;;
      shared) case "${w[1]:-}" in *[!A-Za-z0-9_-]*|'') echo "target.conf: bad shared app" >&2; exit 1;; esac
              BASE="$ROOT/app/${w[1]}"; test -d "$BASE" ;;
      define) for d in "${w[@]:1}"; do DEFINES+=(-D "$d"); done ;;
      exclude) EXCL+=("${w[@]:1}") ;;
      exclude-resources) REXCL+=("${w[@]:1}") ;;
      *) echo "target.conf: unknown key ${w[0]}" >&2; exit 1 ;;
    esac
  done < "$SRC/target.conf"
  echo "target $NAME: shared ${BASE##*/}, ${#EXCL[@]} exclude patterns, flags ${DEFINES[*]:-none}"
fi
# EXTRA_DEFINES="FOLDFRAME_QA" (duo-sim mode qa): extra -D flags for this build only
for d in ${EXTRA_DEFINES:-}; do
  case "$d" in *[!A-Za-z0-9_]*) echo "bad EXTRA_DEFINES" >&2; exit 2;; esac
  DEFINES+=(-D "$d"); echo "extra flag $d"
done
excluded() { local p; for p in ${EXCL[@]+"${EXCL[@]}"}; do [[ "$1" == $p ]] && return 0; done; return 1; }
# pick SUB/ : the Swift files of SUB/ in this app plus the shared app's (not excluded, not replaced here)
pick() {
  local f rel
  if [ -n "$BASE" ]; then
    for f in "$BASE/$1"*.swift; do
      [ -f "$f" ] || continue; rel="${f#"$BASE"/}"
      excluded "$rel" && continue; [ -f "$SRC/$rel" ] && continue; echo "$f"
    done
  fi
  for f in "$SRC/$1"*.swift; do if [ -f "$f" ]; then echo "$f"; fi; done
}
# copy_res FROM TO [filter]: every file of FROM into TO; with "filter", the exclude-resources globs apply
copy_res() {
  local f n p
  [ -d "$1" ] || return 0
  for f in "$1"/*; do
    [ -e "$f" ] || continue; n="${f##*/}"
    if [ "${3:-}" = filter ]; then for p in ${REXCL[@]+"${REXCL[@]}"}; do [[ "$n" == $p ]] && continue 2; done; fi
    cp -R "$f" "$2/"
  done
}
# the target's own file if it has one, else the shared app's
own_or_base() { if [ -e "$SRC/$1" ]; then echo "$SRC/$1"; elif [ -n "$BASE" ] && [ -e "$BASE/$1" ]; then echo "$BASE/$1"; fi; }

rm -rf "$OUT"; mkdir -p "$OUT" "$ROOT/build"
compile_failed() { echo "compile failed (source lines hidden, public log):" >&2; grep -E '^[^ ]+:[0-9]+:[0-9]+: error:' "$ROOT/build/compile.log" | sed -E 's#^.*/##' | head -n 60 >&2; exit 1; }
# App sources: app/<Name>/*.swift plus Shared/*.swift (also compiled into the widget extension) and the
# app-only subsystems in their own folder (LivingScenes/ = real-footage scenes). Other subfolders such as
# Prototypes/ are never compiled.
# (no mapfile: macOS /bin/bash is 3.2)
SOURCES=(); while IFS= read -r f; do SOURCES+=("$f"); done < <(pick ""; pick "Shared/"; pick "LivingScenes/")
echo "${#SOURCES[@]} app sources"
# SANITIZE=address|thread (ci/stress.sh runs): the app binary only, its runtime bundled in Frameworks/
SAN=()
case "${SANITIZE:-}" in
  '') ;;
  address|thread) SAN=(-sanitize="$SANITIZE" -g -Xlinker -rpath -Xlinker @executable_path/Frameworks) ;;
  *) echo "SANITIZE must be address or thread" >&2; exit 1 ;;
esac
# The simulator reads entitlements (App Group) from sections of the binary, as Xcode links them; in the ad-hoc signature
# alone they count for nothing, and app and widget each saw a group of their own.
ENT=()
ents() {  # entitlements file -> ENT = linker flags
  ENT=(); [ -f "$1" ] || return 0
  ENT=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements -Xlinker "$1")
  local der="$ROOT/build/$(basename "$1").der"
  if xcrun derq query -f xml -i "$1" -o "$der" --raw 2>/dev/null; then ENT+=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __ents_der -Xlinker "$der"); fi
}
ents "$SRC/$NAME.entitlements"
xcrun -sdk iphonesimulator swiftc -parse-as-library -O ${DEFINES[@]+"${DEFINES[@]}"} ${SAN[@]+"${SAN[@]}"}  ${ENT[@]+"${ENT[@]}"} \
  -target "arm64-apple-ios$MIN-simulator" -sdk "$SDK" \
  "${SOURCES[@]}" -o "$OUT/$NAME" > "$ROOT/build/compile.log" 2>&1 \
  || compile_failed
if [ -n "${SANITIZE:-}" ]; then
  short=asan; [ "$SANITIZE" = thread ] && short=tsan
  lib="$(find "$(dirname "$(xcrun -f swiftc)")/../lib" "$(xcrun clang -print-resource-dir)" -name "libclang_rt.${short}_iossim_dynamic.dylib" 2>/dev/null | head -n 1)"
  [ -n "$lib" ] || { echo "no ${short} runtime for the simulator" >&2; exit 1; }
  mkdir -p "$OUT/Frameworks"; cp "$lib" "$OUT/Frameworks/"; codesign -f -s - "$OUT/Frameworks/${lib##*/}"
  echo "sanitizer $SANITIZE: ${lib##*/} bundled"
fi
# warnings count (public log: no source lines)
echo "compile warnings: $(grep -c ': warning:' "$ROOT/build/compile.log" || true)"
cp "$SRC/Info.plist" "$OUT/Info.plist"
# App icon (only the target's own Assets.xcassets): compiled so the simulator home screen shows it (`-shot.home 1` rows);
# a failure only skips the icon.
if [ -d "$SRC/Assets.xcassets" ]; then
  if xcrun actool "$SRC/Assets.xcassets" --compile "$OUT" --platform iphonesimulator --minimum-deployment-target "$MIN" \
       --app-icon AppIcon --target-device iphone --output-partial-info-plist "$ROOT/build/icon-partial.plist" \
       --output-format human-readable-text --errors > "$ROOT/build/actool.log" 2>&1 \
     && /usr/libexec/PlistBuddy -c "Merge $ROOT/build/icon-partial.plist" "$OUT/Info.plist" >/dev/null; then
    echo "icon: $SRC/Assets.xcassets compiled"
  else
    echo "icon: actool failed, no icon"; tail -n 20 "$ROOT/build/actool.log"
  fi
fi
# Bundle resources (rendered art, sounds) sit flat in the app bundle root; the target's own win.
# Widget art also lives in the app (the in-app widget guide draws the same faces).
if [ -n "$BASE" ]; then copy_res "$BASE/Resources" "$OUT" filter; copy_res "$BASE/Widgets/Resources" "$OUT" filter; fi
copy_res "$SRC/Resources" "$OUT"
copy_res "$SRC/Widgets/Resources" "$OUT"
# Simulator only: the local StoreKit configuration, read by the paywall in -demo runs (never archived).
if [ -f "$SRC/StoreKit/$NAME.storekit" ]; then cp "$SRC/StoreKit/$NAME.storekit" "$OUT/"; fi
# Widget extension (app/<Name>/Widgets): its own executable in PlugIns/<Name>Widgets.appex.
if [ -f "$SRC/Widgets/Info.plist" ]; then
  WEXE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$SRC/Widgets/Info.plist")"
  APPEX="$OUT/PlugIns/$WEXE.appex"
  mkdir -p "$APPEX"
  WSOURCES=(); while IFS= read -r f; do WSOURCES+=("$f"); done < <(pick "Widgets/"; pick "Shared/")
  ents "$SRC/Widgets/widgets.entitlements"
  # entry point _NSExtensionMain, as Xcode links an app-extension target: it sets up the ExtensionKit context and then
  # runs the @main WidgetBundle. Entered at the Swift main the extension traps in _EXRunningExtension._shared.
  xcrun -sdk iphonesimulator swiftc -parse-as-library -O -application-extension ${DEFINES[@]+"${DEFINES[@]}"}  ${ENT[@]+"${ENT[@]}"} \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -target "arm64-apple-ios$MIN-simulator" -sdk "$SDK" \
    "${WSOURCES[@]}" -o "$APPEX/$WEXE" > "$ROOT/build/compile.log" 2>&1 \
    || compile_failed
  cp "$SRC/Widgets/Info.plist" "$APPEX/Info.plist"
  if [ -n "$BASE" ]; then copy_res "$BASE/Widgets/Resources" "$APPEX" filter; fi
  copy_res "$SRC/Widgets/Resources" "$APPEX"
  for f in $(/usr/libexec/PlistBuddy -c 'Print :UIAppFonts' "$SRC/Widgets/Info.plist" | grep -o '[A-Za-z0-9_-]*\.ttf'); do cp "$(own_or_base "Resources/$f")" "$APPEX/"; done
  WPRIV="$(own_or_base Widgets/PrivacyInfo.xcprivacy)"; if [ -n "$WPRIV" ]; then cp "$WPRIV" "$APPEX/"; fi
  if [ -f "$SRC/Widgets/widgets.entitlements" ]; then codesign -f -s - --entitlements "$SRC/Widgets/widgets.entitlements" "$APPEX"; else codesign -f -s - "$APPEX"; fi
  echo "widget extension $WEXE.appex built (${#WSOURCES[@]} sources)"
fi
if [ -f "$SRC/$NAME.entitlements" ]; then codesign -f -s - --entitlements "$SRC/$NAME.entitlements" "$OUT"; else codesign -f -s - "$OUT"; fi
echo "built $OUT ($(du -sh "$OUT" | cut -f1))"
