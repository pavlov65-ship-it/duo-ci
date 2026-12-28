#!/bin/bash
# app/<APP> -> TestFlight. Usage: APP=TinyFlips|TunnelBook ci/archive-upload.sh signing|archive|upload|cleanup
# Runs on a public repo: never add `set -x`, never print secrets, never upload anything from $WORK as an artifact.
# The app source (private repo) has no Xcode project: one is generated here with xcodegen from app/<APP>, laid out
# like ci/build-sim.sh does it (target.conf: shared app folder, -D flags, excludes; subfolders Shared/, LivingScenes/,
# Widgets/; Resources/ subfolders kept). Bundle ids come from the Info.plists, the App Group from <APP>.entitlements.
set -euo pipefail

APP="${APP:-TinyFlips}"
case "$APP" in *[!A-Za-z0-9_-]*|'') echo "bad APP" >&2; exit 2;; esac
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/app/$APP"
BUILD="$ROOT/build/tf"
WORK="${RUNNER_TEMP:?}/tf-signing"
KEYCHAIN="$WORK/tf.keychain-db"
PROFILES="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
PB=/usr/libexec/PlistBuddy
BUNDLE=""; WBUNDLE=""; PBUNDLE=""; GROUP=""
# REQUIRE_APP_GROUP=1 (testflight.yml sets it for TunnelBook): the build fails unless the app and the widget
# extension are both signed with the App Group (build 11 shipped without it after an ASC API timeout).
REQUIRE_APP_GROUP="${REQUIRE_APP_GROUP:-0}"
if [ -f "$SRC/Info.plist" ]; then
  BUNDLE="$($PB -c 'Print :CFBundleIdentifier' "$SRC/Info.plist")"
  # widget extension (app/<APP>/Widgets), optional
  if [ -f "$SRC/Widgets/Info.plist" ]; then WBUNDLE="$($PB -c 'Print :CFBundleIdentifier' "$SRC/Widgets/Info.plist")"; fi
  # asset pack downloader extension (app/<APP>/Downloader, an ExtensionKit extension), optional; needs the App Group
  if [ -f "$SRC/Downloader/Info.plist" ]; then PBUNDLE="$($PB -c 'Print :CFBundleIdentifier' "$SRC/Downloader/Info.plist")"; fi
  # App Group shared by app and widgets
  GROUP="$($PB -c 'Print :com.apple.security.application-groups:0' "$SRC/$APP.entitlements" 2>/dev/null || true)"
fi

# --- target layout (same rules as ci/build-sim.sh; keep the two in step) ---
BASE=""; DEFINES=(); EXCL=(); REXCL=()
load_target() {
  [ -f "$SRC/target.conf" ] || return 0
  local w
  while read -r -a w; do
    [ "${#w[@]}" -eq 0 ] && continue
    case "${w[0]}" in
      '#'*) ;;
      shared) case "${w[1]:-}" in *[!A-Za-z0-9_-]*|'') echo "target.conf: bad shared app" >&2; exit 1;; esac
              BASE="$ROOT/app/${w[1]}"; test -d "$BASE" ;;
      define) DEFINES+=("${w[@]:1}") ;;
      exclude) EXCL+=("${w[@]:1}") ;;
      exclude-resources) REXCL+=("${w[@]:1}") ;;
      *) echo "target.conf: unknown key ${w[0]}" >&2; exit 1 ;;
    esac
  done < "$SRC/target.conf"
  echo "target $APP: shared ${BASE##*/}, ${#EXCL[@]} exclude patterns, flags ${DEFINES[*]:-none}"
}
# EXTRA_DEFINES="FOLDFRAME_QA" (testflight.yml input qa): a QA build. It is never uploaded (upload() refuses) and is
# named "Foldframe QA" on the home screen; the IPA leaves the runner only encrypted (testflight.yml).
extra_defines() {
  local d
  for d in ${EXTRA_DEFINES:-}; do
    case "$d" in *[!A-Za-z0-9_]*) echo "bad EXTRA_DEFINES" >&2; exit 2;; esac
    DEFINES+=("$d"); echo "extra flag $d"
  done
}
is_qa() { case " ${EXTRA_DEFINES:-} " in *" FOLDFRAME_QA "*) return 0;; esac; return 1; }
excluded() { local p; for p in ${EXCL[@]+"${EXCL[@]}"}; do [[ "$1" == $p ]] && return 0; done; return 1; }
# pick SUB/ : the Swift files of SUB/ in this app plus the shared app's (not excluded, not replaced here), as relative paths
# prefixed with the root they come from ("S rel" = this app, "B rel" = shared app)
pick() {
  local f rel
  if [ -n "$BASE" ]; then
    for f in "$BASE/$1"*.swift; do
      [ -f "$f" ] || continue; rel="${f#"$BASE"/}"
      excluded "$rel" && continue; [ -f "$SRC/$rel" ] && continue; echo "B $rel"
    done
  fi
  for f in "$SRC/$1"*.swift; do if [ -f "$f" ]; then echo "S ${f#"$SRC"/}"; fi; done
}
# stage_swift DEST: copies the picked files (stdin) to DEST/<relative path>
stage_swift() {
  local root rel n=0
  while read -r root rel; do
    mkdir -p "$1/$(dirname "$rel")"
    if [ "$root" = B ]; then cp "$BASE/$rel" "$1/$rel"; else cp "$SRC/$rel" "$1/$rel"; fi
    n=$((n + 1))
  done
  echo "$n sources -> ${1##*/}"
}
# copy_res FROM TO [filter]: every file/folder of FROM into TO; with "filter", the exclude-resources globs apply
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

need() { for v in "$@"; do [ -n "${!v:-}" ] || { echo "missing secret $v" >&2; exit 1; }; done; }

signing() {
  umask 077
  need DIST_P12_BASE64 DIST_P12_PASSWORD
  mkdir -p "$WORK/profiles" "$PROFILES"
  printf '%s' "$DIST_P12_BASE64" | base64 -D > "$WORK/dist.p12"
  local kp; kp="$(openssl rand -hex 24)"
  security create-keychain -p "$kp" "$KEYCHAIN"
  security set-keychain-settings -lut 3600 "$KEYCHAIN"
  security unlock-keychain -p "$kp" "$KEYCHAIN"
  security import "$WORK/dist.p12" -k "$KEYCHAIN" -P "$DIST_P12_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$kp" "$KEYCHAIN" >/dev/null
  # shellcheck disable=SC2046
  security list-keychains -d user -s "$KEYCHAIN" $(security list-keychains -d user | tr -d '"')
  rm -f "$WORK/dist.p12"
  # Profiles for the app and the widget extension from the App Store Connect API (ci/asc-profiles.py);
  # without the API key, the stored app profile and no widget extension.
  if [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] && [ -n "${ASC_API_KEY_P8:-}" ] \
     && { [ "$REQUIRE_APP_GROUP" = 1 ] && export ASC_REQUIRE_GROUP="$GROUP"; python3 -I "$ROOT/ci/asc-profiles.py" "$WORK/profiles" "$BUNDLE" ${WBUNDLE:+"$WBUNDLE"} ${PBUNDLE:+"$PBUNDLE"}; }; then
    echo "profiles: App Store Connect API (app${WBUNDLE:+ + widgets}${PBUNDLE:+ + packs})"
  else
    need PROFILE_BASE64
    rm -f "$WORK/profiles/"*
    printf '%s' "$PROFILE_BASE64" | base64 -D > "$WORK/profiles/$BUNDLE.mobileprovision"
    if [ -n "$WBUNDLE" ] && [ -n "${WIDGET_PROFILE_BASE64:-}" ]; then
      printf '%s' "$WIDGET_PROFILE_BASE64" | base64 -D > "$WORK/profiles/$WBUNDLE.mobileprovision"
      echo "profiles: stored app + widgets profiles"
    else
      echo "profiles: stored app profile only (the build leaves the widget extension out)"
    fi
  fi
  local f uuid
  for f in "$WORK/profiles/"*.mobileprovision; do
    security cms -D -i "$f" > "${f%.mobileprovision}.plist" 2>/dev/null
    uuid="$($PB -c 'Print :UUID' "${f%.mobileprovision}.plist")"
    cp "$f" "$PROFILES/$uuid.mobileprovision"
  done
  if [ "$REQUIRE_APP_GROUP" = 1 ]; then
    local id n
    [ -n "$GROUP" ] || { echo "REQUIRE_APP_GROUP=1 but $APP.entitlements has no App Group" >&2; exit 1; }
    for id in "$BUNDLE" ${WBUNDLE:+"$WBUNDLE"} ${PBUNDLE:+"$PBUNDLE"}; do
      n="$($PB -c 'Print :Entitlements:com.apple.security.application-groups' "$WORK/profiles/$id.plist" 2>/dev/null | grep -c "$GROUP" || true)"
      echo "profile $id: app group $n"
      [ "$n" -ge 1 ] || { echo "profile for $id lacks the App Group $GROUP: refusing to build (widget would not follow the app)" >&2; exit 1; }
    done
  fi
  security find-identity -v -p codesigning "$KEYCHAIN" | grep -c "Apple Distribution" >/dev/null \
    || { echo "no valid Apple Distribution identity in the keychain" >&2; exit 1; }
  echo "signing material installed"
}

icon() { # $1 = asset catalog to create. The app's own icon wins; otherwise a placeholder cut from the watch lid render.
  if [ -d "$SRC/Assets.xcassets/AppIcon.appiconset" ]; then cp -R "$SRC/Assets.xcassets" "$1"; echo "icon: app asset catalog"; return; fi
  local set="$1/AppIcon.appiconset" from
  mkdir -p "$set"
  if [ -f "$SRC/AppIcon.png" ]; then
    sips -s format png -z 1024 1024 "$SRC/AppIcon.png" --out "$set/icon.png" >/dev/null; echo "icon: app AppIcon.png"
  else
    from="$SRC/Resources/b4_cover.jpg"
    [ -f "$from" ] || from="$(find "$SRC/Resources" -maxdepth 1 -name '*.jpg' | sort | head -n 1)"
    [ -f "$from" ] || { echo "no image for the app icon" >&2; exit 1; }
    sips -s format png -c 1160 1160 "$from" --out "$WORK/icon-crop.png" >/dev/null
    sips -z 1024 1024 "$WORK/icon-crop.png" --out "$set/icon.png" >/dev/null; echo "icon: placeholder"
  fi
  printf '{"info":{"author":"xcode","version":1}}\n' > "$1/Contents.json"
  printf '{"images":[{"filename":"icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}\n' > "$set/Contents.json"
}

archive() {
  need BUILD_NUMBER
  rm -rf "$BUILD"; mkdir -p "$BUILD/src" "$BUILD/gen" "$BUILD/res" "$WORK"
  load_target
  extra_defines
  # App sources: app/<APP>/*.swift + Shared/ + LivingScenes/ (other subfolders such as Prototypes/ are never compiled)
  stage_swift "$BUILD/src" < <(pick ""; pick "Shared/"; pick "LivingScenes/")
  # Bundle resources sit flat in the app bundle root (subfolders kept); the target's own win. Widget art also lives in
  # the app (the in-app widget guide draws the same faces). The StoreKit test configuration is never archived.
  if [ -n "$BASE" ]; then copy_res "$BASE/Resources" "$BUILD/res" filter; copy_res "$BASE/Widgets/Resources" "$BUILD/res" filter; fi
  copy_res "$SRC/Resources" "$BUILD/res"
  copy_res "$SRC/Widgets/Resources" "$BUILD/res"
  echo "app resources: $(find "$BUILD/res" -type f | wc -l | tr -d ' ') files, $(du -sh "$BUILD/res" | cut -f1)"
  # Info.plist: drop the simulator-only keys, set build number and export compliance (no non-exempt encryption).
  local plist="$BUILD/gen/Info.plist"
  cp "$SRC/Info.plist" "$plist"
  for k in CFBundleSupportedPlatforms DTPlatformName ITSAppUsesNonExemptEncryption; do $PB -c "Delete :$k" "$plist" 2>/dev/null || true; done
  $PB -c "Set :CFBundleVersion $BUILD_NUMBER" "$plist"
  $PB -c "Add :ITSAppUsesNonExemptEncryption bool false" "$plist"
  if is_qa; then
    $PB -c "Set :CFBundleDisplayName Foldframe QA" "$plist" 2>/dev/null || $PB -c "Add :CFBundleDisplayName string Foldframe QA" "$plist"
    echo "QA build: display name Foldframe QA"
  fi
  local min; min="$($PB -c 'Print :MinimumOSVersion' "$plist" 2>/dev/null || echo 18.0)"
  $PB -c "Delete :MinimumOSVersion" "$plist" 2>/dev/null || true
  icon "$BUILD/gen/Assets.xcassets"
  # Privacy manifest (required-reason APIs: UserDefaults, system uptime) unless the app ships its own.
  if [ ! -f "$BUILD/res/PrivacyInfo.xcprivacy" ]; then
    echo "privacy manifest: generated"
    cat > "$BUILD/res/PrivacyInfo.xcprivacy" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>NSPrivacyTracking</key><false/>
<key>NSPrivacyTrackingDomains</key><array/>
<key>NSPrivacyCollectedDataTypes</key><array/>
<key>NSPrivacyAccessedAPITypes</key><array>
<dict><key>NSPrivacyAccessedAPIType</key><string>NSPrivacyAccessedAPICategoryUserDefaults</string>
<key>NSPrivacyAccessedAPITypeReasons</key><array><string>CA92.1</string></array></dict>
<dict><key>NSPrivacyAccessedAPIType</key><string>NSPrivacyAccessedAPICategorySystemBootTime</string>
<key>NSPrivacyAccessedAPITypeReasons</key><array><string>35F9.1</string></array></dict>
</array>
</dict></plist>
XML
  fi
  local aplist="$WORK/profiles/$BUNDLE.plist" wplist="$WORK/profiles/$WBUNDLE.plist"
  local team pname wname="" widgets=0 group=0
  team="$($PB -c 'Print :TeamIdentifier:0' "$aplist")"
  pname="$($PB -c 'Print :Name' "$aplist")"
  if [ -n "$WBUNDLE" ] && [ -f "$wplist" ]; then widgets=1; wname="$($PB -c 'Print :Name' "$wplist")"; fi
  # the App Group entitlement only if both profiles carry the group (assigning it is a portal step)
  if [ "$widgets" = 1 ] && [ -n "$GROUP" ] && $PB -c 'Print :Entitlements:com.apple.security.application-groups' "$aplist" 2>/dev/null | grep -q "$GROUP" \
     && $PB -c 'Print :Entitlements:com.apple.security.application-groups' "$wplist" 2>/dev/null | grep -q "$GROUP"; then group=1; fi
  echo "widgets: $widgets, app group: $group"
  if [ "$REQUIRE_APP_GROUP" = 1 ] && { [ "$group" != 1 ] || { [ -n "$WBUNDLE" ] && [ "$widgets" != 1 ]; }; }; then
    echo "REQUIRE_APP_GROUP: widgets $widgets, app group $group -> failing the build" >&2; exit 1
  fi
  local appent="" wext="" wdep="" wprof="" conds="${DEFINES[*]:-}" went wexe=""
  [ "$group" = 1 ] && appent="        CODE_SIGN_ENTITLEMENTS: $SRC/$APP.entitlements"
  if [ "$widgets" = 1 ]; then
    mkdir -p "$BUILD/wsrc" "$BUILD/wres"
    stage_swift "$BUILD/wsrc" < <(pick "Widgets/"; pick "Shared/")
    if [ -n "$BASE" ]; then copy_res "$BASE/Widgets/Resources" "$BUILD/wres" filter; fi
    copy_res "$SRC/Widgets/Resources" "$BUILD/wres"
    local f
    for f in $($PB -c 'Print :UIAppFonts' "$SRC/Widgets/Info.plist" 2>/dev/null | grep -o '[A-Za-z0-9_-]*\.ttf'); do cp "$(own_or_base "Resources/$f")" "$BUILD/wres/"; done
    f="$(own_or_base Widgets/PrivacyInfo.xcprivacy)"; if [ -n "$f" ]; then cp "$f" "$BUILD/wres/"; fi
    went="$(own_or_base Widgets/widgets.entitlements)"
    wexe="$($PB -c 'Print :CFBundleExecutable' "$SRC/Widgets/Info.plist")"
    local wplistgen="$BUILD/gen/Widgets-Info.plist" ver
    cp "$SRC/Widgets/Info.plist" "$wplistgen"
    for k in CFBundleSupportedPlatforms DTPlatformName MinimumOSVersion; do $PB -c "Delete :$k" "$wplistgen" 2>/dev/null || true; done
    ver="$($PB -c 'Print :CFBundleShortVersionString' "$plist")"
    $PB -c "Set :CFBundleVersion $BUILD_NUMBER" "$wplistgen"
    $PB -c "Set :CFBundleShortVersionString $ver" "$wplistgen"
    wdep="    dependencies:
      - target: $wexe"
    wprof="<key>$WBUNDLE</key><string>$wname</string>"
    wext="  $wexe:
    type: app-extension
    platform: iOS
    deploymentTarget: \"$min\"
    sources:
      - path: wsrc
    postBuildScripts:
      - name: Widget art
        basedOnDependencyAnalysis: false
        script: |
          cp -R \"$BUILD/wres/.\" \"\$TARGET_BUILD_DIR/\$UNLOCALIZED_RESOURCES_FOLDER_PATH/\"
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: $WBUNDLE
        INFOPLIST_FILE: gen/Widgets-Info.plist
        GENERATE_INFOPLIST_FILE: NO
        TARGETED_DEVICE_FAMILY: \"1\"
        SWIFT_VERSION: \"5.0\"
        SWIFT_ACTIVE_COMPILATION_CONDITIONS: \"$conds\"
        SKIP_INSTALL: YES
        APPLICATION_EXTENSION_API_ONLY: YES
        ENABLE_USER_SCRIPT_SANDBOXING: NO
        CODE_SIGN_STYLE: Manual
        CODE_SIGN_IDENTITY: \"Apple Distribution\"
        DEVELOPMENT_TEAM: $team
        PROVISIONING_PROFILE_SPECIFIER: \"$wname\"
        OTHER_CODE_SIGN_FLAGS: \"--keychain $KEYCHAIN\""
    if [ "$group" = 1 ] && [ -n "$went" ]; then wext="$wext
        CODE_SIGN_ENTITLEMENTS: $went"; fi
  fi
  # the downloader goes into the app's Extensions/ folder (type extensionkit-extension), not PlugIns/
  local pext="" pprof="" pexe ppname pplist="$WORK/profiles/$PBUNDLE.plist"
  if [ -n "$PBUNDLE" ]; then
    { [ "$group" = 1 ] && [ -f "$pplist" ]; } || { echo "asset pack downloader without profile or App Group -> failing the build" >&2; exit 1; }
    ppname="$($PB -c 'Print :Name' "$pplist")"
    pexe="$($PB -c 'Print :CFBundleExecutable' "$SRC/Downloader/Info.plist")"
    mkdir -p "$BUILD/psrc"; cp "$SRC/Downloader/"*.swift "$BUILD/psrc/"
    cp "$SRC/Downloader/Info.plist" "$BUILD/gen/Packs-Info.plist"
    $PB -c "Set :CFBundleVersion $BUILD_NUMBER" "$BUILD/gen/Packs-Info.plist"
    $PB -c "Set :CFBundleShortVersionString $($PB -c 'Print :CFBundleShortVersionString' "$plist")" "$BUILD/gen/Packs-Info.plist"
    [ -n "$wdep" ] || wdep="    dependencies:"
    wdep="$wdep
      - target: $pexe"
    pprof="<key>$PBUNDLE</key><string>$ppname</string>"
    pext="  $pexe:
    type: extensionkit-extension
    platform: iOS
    deploymentTarget: \"$min\"
    sources:
      - path: psrc
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: $PBUNDLE
        INFOPLIST_FILE: gen/Packs-Info.plist
        GENERATE_INFOPLIST_FILE: NO
        TARGETED_DEVICE_FAMILY: \"1\"
        SWIFT_VERSION: \"5.0\"
        SKIP_INSTALL: YES
        APPLICATION_EXTENSION_API_ONLY: YES
        CODE_SIGN_STYLE: Manual
        CODE_SIGN_IDENTITY: \"Apple Distribution\"
        DEVELOPMENT_TEAM: $team
        PROVISIONING_PROFILE_SPECIFIER: \"$ppname\"
        OTHER_CODE_SIGN_FLAGS: \"--keychain $KEYCHAIN\"
        CODE_SIGN_ENTITLEMENTS: $SRC/Downloader/packs.entitlements"
  fi
  cat > "$BUILD/project.yml" <<YML
name: $APP
targets:
  $APP:
    type: application
    platform: iOS
    deploymentTarget: "$min"
    sources:
      - path: src
      - path: gen/Assets.xcassets
$wdep
    postBuildScripts:
      # Same layout as ci/build-sim.sh: everything in Resources/ goes to the bundle root, untouched.
      - name: Flat resources
        basedOnDependencyAnalysis: false
        script: |
          cp -R "$BUILD/res/." "\$TARGET_BUILD_DIR/\$UNLOCALIZED_RESOURCES_FOLDER_PATH/"
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: $BUNDLE
        INFOPLIST_FILE: gen/Info.plist
        GENERATE_INFOPLIST_FILE: NO
        ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon
        TARGETED_DEVICE_FAMILY: "1"
        SWIFT_VERSION: "5.0"
        SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$conds"
        ENABLE_USER_SCRIPT_SANDBOXING: NO
        CODE_SIGN_STYLE: Manual
        CODE_SIGN_IDENTITY: "Apple Distribution"
        DEVELOPMENT_TEAM: $team
        PROVISIONING_PROFILE_SPECIFIER: "$pname"
        OTHER_CODE_SIGN_FLAGS: "--keychain $KEYCHAIN"
$appent
$wext
$pext
YML
  (cd "$BUILD" && xcodegen generate --quiet)
  xcodebuild -project "$BUILD/$APP.xcodeproj" -scheme "$APP" -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$BUILD/dd" -archivePath "$BUILD/$APP.xcarchive" \
    archive > "$BUILD/archive.log" 2>&1 || fail "archive" "$BUILD/archive.log"
  ents_check "archive" "$BUILD/$APP.xcarchive/Products/Applications"
  cat > "$BUILD/ExportOptions.plist" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>export</string>
<key>teamID</key><string>$team</string>
<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>Apple Distribution</string>
<key>provisioningProfiles</key><dict><key>$BUNDLE</key><string>$pname</string>$wprof$pprof</dict>
<key>uploadSymbols</key><true/>
<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
XML
  xcodebuild -exportArchive -archivePath "$BUILD/$APP.xcarchive" -exportPath "$BUILD/export" \
    -exportOptionsPlist "$BUILD/ExportOptions.plist" > "$BUILD/export.log" 2>&1 || fail "export" "$BUILD/export.log"
  ls "$BUILD/export/"*.ipa >/dev/null
  rm -rf "$BUILD/ipa" && mkdir -p "$BUILD/ipa" && (cd "$BUILD/ipa" && unzip -q "$BUILD/export/"*.ipa)
  ents_check "exported ipa" "$BUILD/ipa/Payload"
  rm -rf "$BUILD/ipa"
  echo "archived and exported build $BUILD_NUMBER ($(du -sh "$BUILD/export/"*.ipa | cut -f1))"
}

ents_check() { # $1 label, $2 folder with the .app: App Group count in the signed app and each extension
  local b n bad=0
  for b in "$2"/*.app "$2"/*.app/PlugIns/*.appex "$2"/*.app/Extensions/*.appex; do
    [ -e "$b" ] || continue
    n="$(codesign -d --entitlements :- "$b" 2>/dev/null | grep -c "${GROUP:-no-group}" || true)"
    echo "$1: ${b##*/} entitlements app group ${GROUP:-none}: $n"
    [ "$REQUIRE_APP_GROUP" = 1 ] && [ "$n" -lt 1 ] && bad=1
  done
  if [ -n "$PBUNDLE" ] && ! ls -d "$2"/*.app/Extensions/*.appex >/dev/null 2>&1; then echo "$1: asset pack downloader missing in Extensions/" >&2; exit 1; fi
  [ "$bad" = 0 ] || { echo "$1: signed without the App Group -> failing the build" >&2; exit 1; }
}

fail() { # public log: error lines only, paths stripped, no source lines
  echo "$1 failed (full log hidden, public repo):" >&2
  grep -E '(^|: )(error|fatal error):|^error |error:' "$2" | sed -E 's#(/[^ /:]+)+/##g' | sort -u | head -n 40 >&2 || true
  exit 1
}

upload() {
  if is_qa; then echo "QA build (FOLDFRAME_QA): never uploaded to App Store Connect" >&2; exit 1; fi
  umask 077
  need ASC_KEY_ID ASC_ISSUER_ID ASC_API_KEY_P8
  mkdir -p "$WORK/private_keys"
  printf '%s\n' "$ASC_API_KEY_P8" > "$WORK/private_keys/AuthKey_$ASC_KEY_ID.p8"
  local log="$WORK/upload.log" rc=0
  API_PRIVATE_KEYS_DIR="$WORK/private_keys" xcrun altool --upload-app -t ios -f "$BUILD/export/"*.ipa \
    --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID" > "$log" 2>&1 || rc=$?
  rm -rf "$WORK/private_keys"
  if [ "$rc" -ne 0 ] || grep -qE 'UPLOAD FAILED|ERROR ITMS|\*\*\* Error|Failed to upload' "$log"; then
    echo "upload failed (exit $rc):" >&2
    grep -iE 'error|ITMS|failed|reason' "$log" | grep -viE 'bearer|token|authorization|private' | sed -E 's#(/[^ /:]+)+/##g' | cut -c1-400 | head -n 30 >&2 || true
    exit 1
  fi
  grep -E 'UPLOAD SUCCEEDED|No errors|Delivery UUID|WARNING ITMS' "$log" | cut -c1-300 | head -n 15 || true
  echo "uploaded"
}

cleanup() {
  security delete-keychain "$KEYCHAIN" 2>/dev/null || true
  local f
  for f in "$WORK/profiles/"*.plist; do
    [ -f "$f" ] && rm -f "$PROFILES/$($PB -c 'Print :UUID' "$f").mobileprovision"
  done
  rm -rf "$WORK" "$BUILD"
  echo "signing material removed"
}

case "${1:-}" in signing|archive|upload|cleanup) "$1";; *) echo "usage: $0 signing|archive|upload|cleanup" >&2; exit 2;; esac
